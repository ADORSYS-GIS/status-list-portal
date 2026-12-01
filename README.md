# Status List Portal

[![ci](https://github.com/ADORSYS-GIS/status-list-portal/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/ADORSYS-GIS/status-list-portal/actions/workflows/ci.yml?query=branch%3Amain)
[![deploy](https://github.com/ADORSYS-GIS/status-list-portal/actions/workflows/deploy.yml/badge.svg?branch=main)](https://github.com/ADORSYS-GIS/status-list-portal/actions/workflows/deploy.yml?query=branch%3Amain)
[![dependencies](https://deps.rs/repo/github/ADORSYS-GIS/status-list-portal/status.svg)](https://deps.rs/repo/github/ADORSYS-GIS/status-list-portal)
[![License: MIT / Apache 2.0](https://img.shields.io/badge/License-MIT%20%2F%20Apache--2.0-blue.svg)](#license)

Developer portal for the [Status List Server](https://github.com/adorsys/status-list-server): developers sign in with GitHub and register sandbox issuers.

## Run locally

Requires [Rust](https://rustup.rs) 1.99 or later (`rustup update`) and [Docker](https://docs.docker.com/get-started/get-docker/). Runs on Linux, macOS and Windows.

```sh
cp .env.template .env   # every setting, documented
docker compose up -d    # Postgres
cargo run -- migrate    # apply pending migrations
cargo run -- server     # http://localhost:8080
```

Signing in needs a [GitHub OAuth app](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app) with the callback URL `http://localhost:8080/api/v1/session/github/callback`. Put its client ID and secret in `.env`, next to a session key.

`cargo run -- help` lists the operators' commands, such as approving registrations when `APP_SANDBOX__MANUAL_APPROVAL` is on.

### Frontend

The frontend lives in `frontend/` and needs [Bun](https://bun.com). Its commands run from the repository's root. With the backend running, `bun install && bun run dev` serves it at <http://localhost:5173>, passing API calls to the backend. Set `APP_SERVER__ORIGIN=http://localhost:5173` so that signing in returns there. For the backend to serve it instead, run `bun run build` and set `APP_SERVER__FRONTEND_DIR=frontend/build`.

## Deploy

Releases publish a signed image as `ghcr.io/adorsys-gis/status-list-portal`; [docs/releasing.md](docs/releasing.md) shows how to cut a release and verify its image. `docker build --tag status-list-portal .` builds it locally, with the frontend. The [deployment guide](docs/deployment.md) covers the GitHub OAuth app, the admin API key, secrets, database roles, migrations and TLS, proxies, health checks and backtraces, and it is the runbook for the Kubernetes manifests in [deploy/](deploy).

## Telemetry

The server's log lines go to stdout. Set `OTEL_EXPORTER_OTLP_ENDPOINT` to also send traces, metrics and logs to an OpenTelemetry Collector, or any backend that takes OTLP over HTTP. [docs/telemetry.md](docs/telemetry.md) lists the settings and what the portal records, and shows how to try it with `docker compose --profile observability up -d`.

## Test

```sh
cargo test
```

Tests use the Postgres from `docker compose`, with a fresh database per test. `bun run test` runs the frontend's tests, some of them in Chromium (`bun run playwright install chromium`). `bun test` would run Bun's own test runner instead.

To run the TLS integration test locally, start its Docker fixture, export the
printed variables, then run the test. Remove the container afterward:

```sh
export $(bash test_data/start_tls_postgres.sh)
cargo test production_verifies_tls_ca_and_hostname
docker rm -f "$TEST_TLS_CONTAINER"
```

### End-to-end tests

`bun run test:e2e` builds the frontend and the server, and drives them in Chromium: signing in, then registering, renewing and deleting an issuer. Stand-ins take the place of GitHub and the admin API, and the server runs on a database of its own, `portal_e2e`, emptied first.

To sign in through GitHub itself, create a GitHub OAuth app for development, with the callback URL `http://localhost:18100/api/v1/session/github/callback`, and keep its client secret in a file. Then, with the file's path absolute or relative to the repository's root:

```sh
E2E_REAL_GITHUB=1 E2E_GITHUB_CLIENT_ID=<client id> E2E_GITHUB_CLIENT_SECRET_FILE=<path> bun run test:e2e
```

A browser opens: sign in on github.com and approve the app. The GitHub session is kept in `frontend/e2e/.auth/`, which git ignores, so later runs go straight through.

## Contributing

The [contributor guide](CONTRIBUTING.md) covers snapshot updates and database migrations.

## License

[MIT](LICENSE-MIT) or [Apache-2.0](LICENSE-APACHE), at your option.
