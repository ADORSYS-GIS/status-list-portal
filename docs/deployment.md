# Deploying the portal

The portal is one container: the server, which also serves the frontend. It needs:

- a Postgres database of its own;
- the Status List Server's admin API, on a private network;
- a GitHub OAuth app;
- a public HTTPS address, usually behind a reverse proxy or a Kubernetes ingress.

## The image

Each release publishes the image as `ghcr.io/adorsys-gis/status-list-portal`, for `linux/amd64` and `linux/arm64`, tagged `X.Y.Z` and `X.Y`. Deploy the digest from the release's notes rather than a tag, which can move, and verify it first, as [Releasing the portal](releasing.md#verifying-an-image) shows. In Kubernetes, `scripts/deploy.sh` does both, as [below](#running-in-kubernetes).

To build it yourself:

```sh
docker build --tag status-list-portal .
```

The image runs `portal server` on port 8080 as a user without privileges. It sets `APP_ENV=production`, `APP_LOG_FORMAT=json` and the frontend's location. The server is one static binary, so the image holds no C library and no shell, only the CA certificates for the HTTPS calls the server makes.

Operators' commands run from the same image, in place of `server`:

```sh
docker run --rm --env-file migrate.env status-list-portal migrate
docker run --rm --env-file portal.env status-list-portal list-registrations
kubectl exec deploy/status-list-portal -- portal approve-registration 42
```

## The GitHub OAuth app

Create an [OAuth app](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app) under the organization that runs the portal:

- Homepage URL: the portal's address, such as `https://portal.example.com`.
- Authorization callback URL: that address followed by `/api/v1/session/github/callback`.

The portal asks for the `user:email` scope only. Its client ID goes in `APP_GITHUB__CLIENT_ID`, and its client secret is a secret.

## The admin API key

The portal signs its calls to the admin API with a key of its own. Make one, and keep the private half secret:

```sh
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out admin-key.pem
node -e 'console.log(JSON.stringify(require("node:crypto").createPublicKey(require("node:fs").readFileSync("admin-key.pem")).export({ format: "jwk" })))'
```

The second command prints the public half as a JWK. List the portal in the Status List Server's registry file, as its deployment runbook describes:

```yaml
admins:
  - id: portal
    scopes: [issuers:read, issuers:write]
    keys:
      - kid: portal-1
        alg: ES256
        jwk: {"kty": "EC", "crv": "P-256", "x": "...", "y": "..."}
```

Then `APP_ADMIN_API__PRINCIPAL` is `portal`, `APP_ADMIN_API__KEY_ID` is `portal-1`, and `APP_ADMIN_API__SIGNING_KEY_FILE` points to the mounted `admin-key.pem`.

## Settings and secrets

[`.env.template`](../.env.template) lists every setting with its default. These have none:

| Setting | Example |
| --- | --- |
| `APP_SERVER__ORIGIN` | `https://portal.example.com` |
| `APP_DATABASE__URL_FILE` | a file holding `postgres://portal:password@db:5432/portal` |
| `APP_SESSION__KEY_FILE` | a file holding the output of `openssl rand -hex 64` |
| `APP_GITHUB__CLIENT_ID` | from the OAuth app |
| `APP_GITHUB__CLIENT_SECRET_FILE` | a file holding the OAuth app's client secret |
| `APP_ADMIN_API__URL`, `__PRINCIPAL`, `__AUDIENCE`, `__KEY_ID`, `__SIGNING_KEY_FILE` | `http://status-list-server-admin:8002`, ... |
| `APP_MANAGEMENT_API__URL`, `__AUDIENCE` | the management API's public URL and audience |
| `APP_TERMS__VERSION`, `APP_TERMS__URL` | `2026-10-22`, `https://example.com/portal-terms` |

Keep the secrets out of the environment: the database URL, the session key and the GitHub client secret can each come from a file, named by the variable with `_FILE` appended, instead of from `APP_DATABASE__URL` and the like. The manifests in [`deploy/`](../deploy) mount each workload's Secret at `/run/secrets/portal` and point these variables at its files, as [The Secrets](#the-secrets) lists.

A setting given both ways, or a file that is missing or empty, stops the server at startup. Changing the session key signs everyone out.

## Running in Kubernetes

[`deploy/`](../deploy) holds the manifests, as kustomizations, which `scripts/deploy.sh` applies with a release's image:

- [`deploy/base`](../deploy/base): the server's Deployment, Service and PodDisruptionBudget, its settings and its NetworkPolicies. Any cluster can use it through an overlay.
- [`deploy/migrate`](../deploy/migrate): the migration Job alone. A Job cannot be changed once created, and Kustomize has no hooks, so it is applied and awaited before each rollout.
- [`deploy/overlays/adorsys`](../deploy/overlays/adorsys) and its `migrate/`: the adorsys cluster, beside the `statuslist` release of the Status List Server. Its `setup/` holds what is applied once, by hand: the namespace and the secret store.

An overlay sets the namespace, the settings, the Secrets and the route from the edge, and keeps its overlay of `deploy/migrate` in its `migrate/` directory, where `scripts/deploy.sh` looks for it. No overlay names the image: `scripts/deploy.sh` takes a release's tag, reads the digest from the release's notes, verifies it with [`scripts/verify-image.sh`](releasing.md#verifying-an-image), and applies the manifests with that digest in place of the image. It refuses manifests that run any other image. Its `settings.env` replaces the base's examples, and [`.env.template`](../.env.template) describes each setting. A change to the settings gives their ConfigMap a new name, which rolls the server's pods.

The pods run as the image's unprivileged user, with no service account token, no capabilities and a read-only file system, so their namespace can enforce the restricted Pod Security Standard. The server runs one replica: a rollout starts the new pod before it stops the old one, but a node drain takes the portal down until its pod starts elsewhere. Every object is labelled `app.kubernetes.io/name: status-list-portal`, and each workload's `app.kubernetes.io/component` is `server` or `migrate`. The Status List Server's NetworkPolicy selects the server by these labels to let it reach its admin port.

### The Secrets

Each workload mounts a Secret of its own at `/run/secrets/portal`, with only the keys it reads:

| Secret | Keys | Mounted by |
| --- | --- | --- |
| `status-list-portal` | `database-url`, `session-key`, `github-client-secret`, `admin-key.pem` | the server |
| `status-list-portal-migrator` | `database-url` | the migration job |

The server connects with the server's role, the migration job with the migration role. With `APP_DATABASE__TLS_CA_FILE=/run/secrets/portal/database-ca.pem`, as the adorsys overlay sets it, each Secret also holds the database's CA as `database-ca.pem`.

The adorsys overlay makes the Secrets with the External Secrets Operator, from AWS Secrets Manager in `eu-central-1`. Each value is a secret of its own there, in plain text, named `status-list-portal/` followed by `database-url`, `migrator-database-url`, `database-ca`, `session-key`, `github-client-secret` or `admin-key`. The operator reads them through the secret store in `setup/`, with an IAM role of the portal's own that may read these secrets and no others. Deployments do not apply the store, and may not create one, since a store without credentials of its own reads with the operator's AWS identity, which reads other releases' secrets too.

### The network

The NetworkPolicies allow only this:

- The edge reaches the server's port, and nothing reaches the migration job. The base admits the controller of an upstream ingress-nginx install: namespace `ingress-nginx`, pods labelled `app.kubernetes.io/name: ingress-nginx` and `app.kubernetes.io/component: controller`. An overlay whose edge differs patches the `status-list-portal-server` policy.
- Every pod reaches DNS in `kube-system`, and Postgres on port 5432 wherever it runs.
- The server reaches the admin API on port 8002: in any namespace in the base, and only on the pods of `statuslist` in the adorsys overlay.
- Outside the cluster, the server reaches GitHub on port 443. Private and link-local addresses are left out, the cloud's metadata service with them.
- The server sends telemetry over OTLP/HTTP only to the cluster's shared OpenTelemetry Collector in `monitoring`, on port 4318. It sends none unless its settings name an endpoint, as [telemetry.md](telemetry.md) describes.

The cluster must enforce them: `APP_SERVER__TRUSTED_PROXIES` trusts the edge's pod addresses, which is safe only while nothing else can reach the server.

### Prerequisites

- `kubectl` 1.27 or later, and Kubernetes 1.30 or later, for the server's `preStop` sleep. To verify the image, `scripts/deploy.sh` also needs cosign 3 or later, and [gh](https://cli.github.com) signed in to GitHub.
- Postgres with TLS, and the two roles and their grants, as [Database roles and migrations](#database-roles-and-migrations) describes.
- The GitHub OAuth app, and the admin key, with the portal listed in the Status List Server's registry. If the Status List Server's NetworkPolicy is on, it must admit the portal's server to the admin port.
- The values of the Secrets. For the adorsys overlay, they go in AWS Secrets Manager, where the External Secrets Operator may read them.
- An edge that terminates HTTPS for the portal's hostname, with its pod addresses in `APP_SERVER__TRUSTED_PROXIES`, on a cluster that enforces NetworkPolicy.
- For the adorsys overlay's telemetry and alerts, the cluster's monitoring stack: its shared OpenTelemetry Collector, which forwards traces to Tempo, logs to Loki and metrics to Prometheus, with Prometheus's OTLP receiver on. Without it, the overlay's PrometheusRule cannot be applied, and the server's exports fail without stopping it.

### First install

On the adorsys cluster, apply `setup/` once and name the secrets' IAM role on its ServiceAccount, set up the [automatic deployments](#automatic-deployments), and deploy the latest release, such as `v0.1.0`, by running the **Deploy** workflow with its tag, or from a checkout:

```sh
kubectl apply -f deploy/overlays/adorsys/setup/
kubectl -n status-list-portal annotate serviceaccount status-list-portal-secrets \
  eks.amazonaws.com/role-arn=<the secrets role's ARN>
bash scripts/deploy.sh deploy/overlays/adorsys v0.1.0
```

The namespace stays out of the kustomizations, so that deleting one of them never deletes it.

On another cluster, write two kustomizations of your own, as the adorsys overlay does: one of `deploy/base`, with the namespace, the settings and the route, and one of `deploy/migrate` in its `migrate/` directory:

```yaml
# portal/kustomization.yaml
namespace: portal
resources:
  - ../status-list-portal/deploy/base
  - ingress.yaml
configMapGenerator:
  - name: status-list-portal
    behavior: replace
    envs: [settings.env]
```

```yaml
# portal/migrate/kustomization.yaml
namespace: portal
resources:
  - ../../status-list-portal/deploy/migrate
```

Then create the namespace and plain Secrets, from files named after their keys, and deploy:

```sh
kubectl create namespace portal
kubectl label namespace portal pod-security.kubernetes.io/enforce=restricted
kubectl -n portal create secret generic status-list-portal-migrator \
  --from-file=database-url=migrator-database-url
kubectl -n portal create secret generic status-list-portal --from-file=database-url \
  --from-file=session-key --from-file=github-client-secret --from-file=admin-key.pem
bash status-list-portal/scripts/deploy.sh portal v0.1.0
```

If the database's certificate needs a CA of its own, add `--from-file=database-ca.pem` to each Secret and set `APP_DATABASE__TLS_CA_FILE` for every workload, as the adorsys overlay does: in `settings.env`, and with a patch of the migration job.

`scripts/deploy.sh` takes these steps, which can also be run by hand:

1. It takes the image's digest from the release's notes, `gh release view v0.1.0`, and verifies it with `scripts/verify-image.sh`. Then `kubectl kustomize portal`, with the digest in place of the image, goes to `kubectl apply --dry-run=server -f -`: a kind the cluster lacks, or an object the deploy may not manage, stops the deploy before the migrations run.
2. `kubectl -n portal delete job status-list-portal-migrate --ignore-not-found --cascade=foreground` removes the last migration job, whose pod template cannot change, and its pods.
3. `kubectl kustomize portal/migrate`, with the digest in place of the image, goes to `kubectl apply -f -`, which starts the new one.
4. `kubectl -n portal wait --for=condition=complete job/status-list-portal-migrate --timeout=11m` waits for it to complete. The job tries three times and gives up after 10 minutes; if it fails, `kubectl -n portal logs job/status-list-portal-migrate` shows why, and the server must stay as it is. The script stops as soon as the job fails, where `wait` waits for its timeout.
5. `kubectl kustomize portal`, with the digest in place of the image, goes to `kubectl apply -f -`, which applies the server and its settings.
6. It deletes the portal's NetworkPolicies that neither kustomization has any more: `kubectl apply` never deletes, and such a policy would go on allowing what it allowed. Other objects that leave the manifests need deleting by hand.
7. `kubectl -n portal rollout status deployment/status-list-portal` waits for the new pod to be ready.

On a local cluster, such as kind, an image of your own build takes the place of a release's. Add it to both kustomizations, and load it into the cluster:

```yaml
images:
  - name: ghcr.io/adorsys-gis/status-list-portal
    newName: status-list-portal
    newTag: dev
```

```sh
docker build -t status-list-portal:dev .
kind load docker-image status-list-portal:dev
```

Then take steps 2 to 7 by hand, with `kubectl apply -k portal/migrate` and `kubectl apply -k portal` in steps 3 and 5.

### Automatic deployments

The release workflow ends with the [deploy workflow](../.github/workflows/deploy.yml), which deploys each release to the adorsys cluster: it runs `scripts/deploy.sh` on the manifests of the release's tag, then checks `/health/ready` through the edge. It does so while the repository variable `DEPLOY_ADORSYS` is `true`, which says the cluster can run the portal, and never for a prerelease: a candidate's migrations would reach the live database, where a later fix to them could not follow. Run the **Deploy** workflow from the Actions tab to deploy a release again, or a prerelease: on `main`, with `main`'s manifests, or on that release's tag, with its own. It refuses any other branch, and another release's tag.

It needs, once:

- An IAM role that trusts GitHub's OIDC provider for the subject `repo:ADORSYS-GIS/status-list-portal:environment:adorsys` alone, so that only the deploy job may assume it, and that may call `eks:DescribeCluster` on the cluster.
- An EKS access entry for the role, bound in the `status-list-portal` namespace, and nowhere else, to a role that may manage what the overlay applies: Deployments, Jobs, Services, ConfigMaps, ServiceAccounts, PodDisruptionBudgets, NetworkPolicies, Ingresses, ExternalSecrets and PrometheusRules, and read pods, their logs and events. Not SecretStores: see [The Secrets](#the-secrets).
- An IAM role for the secret store that may read the `status-list-portal/*` secrets alone, and that trusts the cluster's OIDC provider for the ServiceAccount `status-list-portal-secrets` in `status-list-portal` alone.
- `setup/` applied, and the secrets role named on its ServiceAccount, as [First install](#first-install) shows.
- A GitHub environment named `adorsys`, with the deploy role's ARN as its secret `AWS_DEPLOY_ROLE_ARN`, and deployments allowed from `main` and `v*` tags only. Required reviewers on the environment make each deployment wait for one of them to approve it.
- The repository variable `DEPLOY_ADORSYS` set to `true`, once the cluster holds what the server needs to start.

A failed deployment leaves the release published, and the running release in place, unless only the edge check failed: the new pod is then ready, and the edge is what to look at. Run the **Deploy** workflow again with the release's tag once the cause is fixed.

### Verification

1. `kubectl -n status-list-portal get job,deployment` shows the migration job `Complete` and the deployment ready.
2. `curl https://<portal host>/health/ready` answers 200 with `{"status":"ok"}` through the edge.
3. `kubectl -n status-list-portal logs deployment/status-list-portal` shows that the server is listening, with no warning about `APP_SERVER__TRUSTED_PROXIES`.
4. The server reaches the admin API: from a container added to its pod, under the pod's own NetworkPolicies, this prints an HTTP status, such as `401`, and not `000`. The container stays in the pod's status until the pod is replaced.

   ```sh
   pod=$(kubectl -n status-list-portal get pod -l app.kubernetes.io/component=server \
     -o jsonpath='{.items[0].metadata.name}')
   kubectl -n status-list-portal debug "$pod" --profile=restricted --image=curlimages/curl:8.17.0 \
     -i --quiet -- curl --silent --max-time 5 --output /dev/null --write-out '%{http_code}\n' \
     http://statuslist-status-list-server-internal-service.statuslist.svc:8002/
   ```

5. From another namespace, the server's pod cannot be reached, so this `wget` fails:

   ```sh
   ip=$(kubectl -n status-list-portal get pod -l app.kubernetes.io/component=server \
     -o jsonpath='{.items[0].status.podIP}')
   kubectl -n default run netcheck --rm -i --restart=Never --image=busybox:1.37 -- \
     wget -T 5 -qO- "http://${ip}:8080/health/live"
   ```

6. Prometheus receives the portal's metrics, and loads its alerts: once the server has run for a minute, this prints the number of server pods that sent metrics in the last 5 minutes, at least `1`, and then `5`.

   ```sh
   kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090 &
   sleep 2
   curl -s localhost:9090/api/v1/query --data-urlencode 'query=count(target_info{job="status-list/status-list-portal"})' \
     | jq -r '.data.result[0].value[1]'
   curl -s localhost:9090/api/v1/rules | jq '[.data.groups[] | select(.name == "status-list-portal") | .rules[]] | length'
   kill %1
   ```

### Upgrades

Each release but a prerelease deploys itself, as [above](#automatic-deployments). By hand, `bash scripts/deploy.sh deploy/overlays/adorsys v0.2.0` does the same.

The migrations run before the new pod starts, and leave the running release working, as [the rules below](#database-roles-and-migrations) require. A change to the settings or the manifests alone takes effect once merged and deployed: run the **Deploy** workflow on `main` with the running release's tag, which rolls the pods. Kustomize leaves the ConfigMaps of earlier settings in place, which lets a rollback find them.

### Rollback

Deploy the previous release: run the **Deploy** workflow on `main` with its tag, or `bash scripts/deploy.sh deploy/overlays/adorsys v0.1.0`. If `main`'s settings have changed since in a way that release does not accept, run the workflow on the release's tag instead, with the manifests it shipped with.

The database stays as it is: the previous release's migration job finds nothing to apply, since it knows only older migrations, and the release becomes ready on a database with migrations newer than itself, since it waits only for those it knows. Each release's migrations keep the previous release working, and only that one: a release further back runs on migrations it was never checked against, so read the migrations in between before deploying it. Never undo a released migration by hand.

In a hurry, `kubectl -n status-list-portal rollout undo deployment/status-list-portal` brings back the server's previous pod template, settings included. The next deployment replaces it.

### Rotating secrets

Kubernetes updates the files of a mounted Secret, but the server reads them once, when it starts; the migration job reads them at each run. After changing a value in Secrets Manager:

1. Let the External Secrets Operator copy it, which it does within the hour, or have it copy it now: `kubectl -n status-list-portal annotate externalsecret status-list-portal force-sync="$(date +%s)" --overwrite`, and the same for `status-list-portal-migrator` when it holds the value.
2. Restart the server: `kubectl -n status-list-portal rollout restart deployment/status-list-portal`.

Some values need more:

- The session key: changing it signs everyone out.
- The GitHub client secret: an OAuth app can have more than one. Generate a new one, deploy it, then delete the old one on GitHub.
- The admin key: list the new key in the Status List Server's registry beside the old one, under a new `kid`. Then change the key in Secrets Manager and `APP_ADMIN_API__KEY_ID` in `settings.env`, merge the change, copy the key and deploy `main` with the running release's tag, which rolls the pods. Remove the old key from the registry once the new pod is ready.
- A database password: change it on the role and in Secrets Manager together, then copy it and restart. Until the restart, the server keeps the connections it holds but cannot open new ones.

### Operator commands

The operators' commands run in the server's pod, with its settings and Secret, and log to stderr. `kubectl exec` runs `portal` itself, so the image needs no shell:

```sh
kubectl -n status-list-portal exec deployment/status-list-portal -- portal list-registrations
kubectl -n status-list-portal exec deployment/status-list-portal -- portal approve-registration 42
kubectl -n status-list-portal exec deployment/status-list-portal -- \
  portal reject-registration 42 --reason "The key belongs to another organization."
```

## Behind a proxy

The proxy terminates HTTPS: the session cookies need it, and `APP_SERVER__ORIGIN` must be the address browsers use. List the proxy's addresses in `APP_SERVER__TRUSTED_PROXIES`, as narrowly as you can, such as the addresses the ingress controller's pods get. The server then reads the client's address from `X-Forwarded-For`, not `Forwarded`, but only from those proxies; anything else that sends the header is ignored. Every listed address can name any client, so list no other workload, and never `0.0.0.0/0`, which the server refuses.

Without the list, every request seems to come from the proxy, and all clients share one sign-in rate limit. A production server whose list is empty says so in its log when it starts.

The proxy itself must see the client's address. In Kubernetes, a load balancer in front of the ingress controller replaces it unless the controller's Service sets `externalTrafficPolicy: Local`, or the load balancer passes it on with the PROXY protocol.

The proxy must also time out slow clients: the server has no limit on how long request headers take to arrive, and its 30-second request timeout starts only once they have. Set a header read timeout and an idle connection timeout, such as NGINX's `client_header_timeout 10s` and `keepalive_timeout`.

## Health checks

- `GET /health/live` answers while the process runs: use it as the startup and liveness probe.
- `GET /health/ready` answers while the database does: use it as the readiness probe.

The server listens at once, since the migration job runs before the rollout, as [below](#database-roles-and-migrations). The startup probe in [`deploy/base/deployment.yaml`](../deploy/base/deployment.yaml) gives it a minute before the liveness probe takes over.

The readiness probe does not wait on the database. In the background, a pool of one connection checks the database and its migration history every five seconds, and gives each check two seconds. The server starts unready, stays unready while a migration it knows of is pending, and becomes unready after two failed checks in a row, or when no check has finished for 15 seconds. Allow the database one more connection per replica for it.

## Database roles and migrations

Use separate database roles so a compromised server cannot change the schema or
Diesel's migration history. The migration role owns portal tables; the server role
has DML access only. Never mount the migration credential in the server Pod.

Run `portal migrate` before rolling out `portal server`: [`deploy/migrate`](../deploy/migrate)
holds the Job, and [the runbook](#first-install) runs it. The job needs
`APP_DATABASE__URL` or `APP_DATABASE__URL_FILE` and, optionally, `APP_ENV` (production by default),
`APP_LOG_FORMAT`, and `APP_DATABASE__TLS_CA_FILE`. It has its own environment rather than the
server's: it reads no other secret, so its Secret holds the migrator's database URL alone.
Always use the same migration role named in the default-privilege grants below. An advisory
lock lets overlapping jobs apply each pending migration once.

For a new database, provision both roles and run this SQL as the administrator
before the first migration (substitute your database, role, and schema names):

```sql
GRANT CONNECT ON DATABASE portal TO portal_migrator, portal_app;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT USAGE, CREATE ON SCHEMA public TO portal_migrator;
GRANT USAGE ON SCHEMA public TO portal_app;
ALTER DEFAULT PRIVILEGES FOR ROLE portal_migrator IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO portal_app;
ALTER DEFAULT PRIVILEGES FOR ROLE portal_migrator IN SCHEMA public
    GRANT USAGE, SELECT ON SEQUENCES TO portal_app;
```

After the first migration, remove the app role's write access to Diesel's
migration history while retaining `SELECT` for readiness:

```sql
REVOKE INSERT, UPDATE, DELETE ON __diesel_schema_migrations FROM portal_app;
```

For an existing installation, use administrator credentials in the portal
database and follow this order:

1. Create `portal_app` and grant it access to existing objects, including
   `SELECT` on the migration history for readiness:

   ```sql
   GRANT CONNECT ON DATABASE portal TO portal_app;
   GRANT USAGE ON SCHEMA public TO portal_app;
   GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO portal_app;
   GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO portal_app;
   REVOKE INSERT, UPDATE, DELETE ON __diesel_schema_migrations FROM portal_app;
   ```

2. Roll out `portal server` with the new app credential. Confirm readiness and
   normal requests.

3. Inspect everything owned by `portal_old`: `REASSIGN OWNED` affects all its
   objects in this database, including the database itself if it owns it. Then
   transfer ownership to the migration role before the next migration:

   ```sql
   REASSIGN OWNED BY portal_old TO portal_migrator;
   ```

4. Apply the full new-database grant block above for `portal_migrator`, including
   `GRANT USAGE, CREATE ON SCHEMA public`. It must be able to create new tables
   and grant the app role access to them. Keep `CREATE` on the schema and database
   ownership away from the server role.

During a rolling update, the old release runs against the new schema, so each release's migrations must leave the previous release working:

- Add before you use: a new column is nullable or has a default, and a new table is used only by code released with it or after.
- Remove after you stop using: drop a column or a table one release after the code that used it.
- Rename in steps: add the new name, use both, then drop the old one.
- Never change a migration once a tag holds it, a prerelease's included; add another. Diesel records only which migrations ran, so a database that ran one never sees a change to it.

Back the database up. It holds the developers' accounts, which version of the terms each accepted, and when, and the registrations that wait for approval.

## Database TLS

- Production requires TLS with CA and hostname verification. Use
  `sslmode=require` for verified TLS; this connector does not accept libpq's
  `verify-full`. `prefer` is upgraded to `require` in production.
- Set `APP_DATABASE__TLS_CA_FILE` in both workloads to trust only the PEM CAs
  in that file. Without it, the system CAs are trusted.
- An explicit `sslmode=disable` in production is allowed only when every host
  and host address is loopback or a Unix socket, for a local proxy that encrypts
  the onward connection. Remote plaintext connections are refused.

## Rate limits

Registering, renewing and deleting issuers, and adding and revoking keys, are limited per developer in separate database buckets, so the limits hold across replicas. A registration or renewal counts once the developer may make it, whether the sandbox then has room or not. A malformed public key does not count as an add. The database keeps up to five rows per developer for these actions, deleted with the account.

Finishing a sign-in is limited per client network: an IPv4 address, or an IPv6 /64. Only sign-ins that started on the portal count. Each replica counts on its own, so with three replicas a network may sign in up to three times as often. A replica counts up to 10,000 networks at once; to count another, it forgets the one it counted longest ago, which only gives that network its full allowance back. No limit counts all networks together: anyone could use it up and lock everyone out. A client with many networks shows up as many `sign_in` refusals in `portal.rate_limited`: alert on those.

`.env.template` lists the defaults and their settings. The limits slow down one developer or one network. Someone with many GitHub accounts could still take the sandbox's places one account at a time; if that happens, `APP_SANDBOX__MANUAL_APPROVAL` puts every registration in front of an operator.

## Telemetry

[telemetry.md](telemetry.md) describes the logs, traces and metrics, where to send them, and the alerts on them.

## Backtraces

`RUST_BACKTRACE=1` adds a stack trace to a panic's message on stderr. Release builds keep function names but no line numbers.

## Stopping

On `SIGTERM`, the server stops taking connections and finishes the requests it is answering, which takes up to 30 seconds. It then sends the telemetry it still holds, for up to the longest export timeout: 10 seconds, unless `OTEL_EXPORTER_OTLP_TIMEOUT` says otherwise. Kubernetes kills a pod 30 seconds after it starts stopping it, by default. The server's pod in [`deploy/base`](../deploy/base/deployment.yaml) first waits 5 seconds in its `preStop` hook, while the edge stops sending it requests, and only then gets `SIGTERM`; its 45-second grace period covers the wait, the requests and the telemetry.
