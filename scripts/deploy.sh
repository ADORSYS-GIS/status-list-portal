#!/usr/bin/env bash
# Deploys a release of the portal with kubectl: verifies the image the release published, has
# the cluster check the server's manifests, runs the migration job with the image and waits
# for it, then applies the server and waits for its
# rollout. Removes the portal's NetworkPolicies that the manifests no longer have. Stops at
# the first failure, with the job's log. The overlay holds the server's
# kustomization, and the migration job's in its migrate/ directory. The deploy workflow runs
# this for each release; docs/deployment.md describes the steps one by one. Needs kubectl,
# and cosign and gh as scripts/verify-image.sh does.
#
#   bash scripts/deploy.sh deploy/overlays/adorsys v0.2.0
set -euo pipefail

readonly JOB=status-list-portal-migrate
readonly DEPLOYMENT=status-list-portal
# The name the manifests give the image, which this replaces with the release's digest.
readonly IMAGE_NAME=ghcr.io/adorsys-gis/status-list-portal
# The Job gives up after activeDeadlineSeconds (600); this only guards against a stuck check.
readonly JOB_TIMEOUT_SECONDS=660
readonly ROLLOUT_TIMEOUT=5m

usage="usage: deploy.sh <overlay> <release tag>"
server=${1:?$usage}
tag=${2:?$usage}
migrate="${server%/}/migrate"
if [ ! -f "${migrate}/kustomization.yaml" ]; then
    echo "${server} has no migrate/kustomization.yaml for the migration job."
    exit 1
fi
# Set in GitHub Actions, so that a fork deploys its own releases.
repository=${GITHUB_REPOSITORY:-ADORSYS-GIS/status-list-portal}

# The release names its image by digest, on a line of its own, and the verification below
# refuses any digest the release workflow did not sign for this tag.
images=$(gh release view "$tag" --repo "$repository" --json body --jq .body \
    | grep -xE '[^[:space:]@]+@sha256:[0-9a-f]{64}' | sort -u) || true
if [ "$(grep -c . <<< "$images")" -ne 1 ]; then
    echo "The notes of release ${tag} must name exactly one image by digest; they name: ${images:-none}"
    exit 1
fi
image=$images
bash "$(dirname "$0")/verify-image.sh" "$image" "$tag"

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

# The kustomization's objects, running the release's image and no other, so that what is
# applied is what was verified.
render() {
    local rendered="${work_dir}/$2.yaml"
    kubectl kustomize "$1" \
        | sed -E "s#^([[:space:]]*(- )?image: )${IMAGE_NAME}([:@][^[:space:]]*)?\$#\\1${image}#" \
        > "$rendered" || return 1
    if ! grep -qE "image: ${image}\$" "$rendered"; then
        echo "$1 runs no image named ${IMAGE_NAME}." >&2
        return 1
    fi
    local others
    others=$(grep -E '^[[:space:]]*(- )?image: ' "$rendered" | grep -vE "image: ${image}\$" || true)
    if [ -n "$others" ]; then
        echo "$1 runs other images than the release's:" >&2
        echo "$others" >&2
        return 1
    fi
    echo "$rendered"
}

# The one namespace the manifests put their objects in, or an empty line when they set none
# and kubectl's own applies.
namespace_of() {
    local namespaces
    # errexit does not reach into command substitutions, so a failure returns explicitly,
    # such as for a kind the cluster does not know.
    namespaces=$(kubectl create --dry-run=client --filename "$1" \
        --output 'jsonpath={.metadata.namespace}{"\n"}' | sort -u) || return 1
    if [ "$(wc -l <<< "$namespaces")" -ne 1 ]; then
        echo "$1 puts objects in more than one namespace: $(tr '\n' ' ' <<< "$namespaces")" >&2
        return 1
    fi
    echo "$namespaces"
}

migrate_manifests=$(render "$migrate" migrate)
server_manifests=$(render "$server" server)
migrate_namespace=$(namespace_of "$migrate_manifests")
server_namespace=$(namespace_of "$server_manifests")
if [ "$migrate_namespace" != "$server_namespace" ]; then
    echo "The migration job goes to '${migrate_namespace}', the server to '${server_namespace}'."
    exit 1
fi
kubectl=(kubectl)
if [ -n "$server_namespace" ]; then
    kubectl+=(--namespace "$server_namespace")
fi

# The cluster checks the server's objects as it would apply them, their kinds and this
# identity's permissions included, so that one it would refuse stops the deploy before the
# migrations run. The migration job is left out: the last run's would refuse the new one.
echo "Checking the manifests of ${tag} with the cluster"
"${kubectl[@]}" apply --dry-run=server --filename "$server_manifests" > /dev/null

# A Job's pod template cannot change, so the last run makes way for this one. A run in
# progress is stopped, and its pods are gone before the next starts.
echo "Running the migrations of ${tag}"
"${kubectl[@]}" delete job "$JOB" --ignore-not-found --cascade=foreground --wait=true
"${kubectl[@]}" apply --filename "$migrate_manifests"

deadline=$((SECONDS + JOB_TIMEOUT_SECONDS))
while true; do
    conditions=$("${kubectl[@]}" get job "$JOB" \
        --output 'jsonpath={.status.conditions[?(@.status=="True")].type}')
    case " ${conditions} " in
        *" Complete "*) break ;;
        *" Failed "*)
            echo "The migration job failed; the server was left as it was. Its log:"
            "${kubectl[@]}" logs "job/${JOB}" --tail=50 || true
            exit 1
            ;;
    esac
    if [ "$SECONDS" -ge "$deadline" ]; then
        echo "The migration job did not finish in ${JOB_TIMEOUT_SECONDS} s."
        "${kubectl[@]}" describe job "$JOB" || true
        exit 1
    fi
    sleep 2
done

echo "Rolling out ${tag}"
"${kubectl[@]}" apply --filename "$server_manifests"

# kubectl apply never deletes, so a NetworkPolicy that leaves the manifests would go on allowing
# what it allowed. Other kinds stay, such as the ConfigMaps of earlier settings, which a
# rollback finds. A short list of wanted policies would delete policies still in use, so a
# kubectl that fails stops the script here, and manifests that list none delete none.
rendered=$(kubectl create --dry-run=client --output name \
    --filename "$migrate_manifests" --filename "$server_manifests")
live=$("${kubectl[@]}" get networkpolicy --selector app.kubernetes.io/name=status-list-portal \
    --output name)
wanted=$(grep '^networkpolicy\.' <<< "$rendered" || true)
if [ -z "$wanted" ]; then
    echo "The manifests have no NetworkPolicy, so none is removed."
else
    stale=$(grep -vxF -f <(printf '%s\n' "$wanted") <<< "$live" || true)
    while IFS= read -r policy; do
        if [ -n "$policy" ]; then
            "${kubectl[@]}" delete "$policy"
        fi
    done <<< "$stale"
fi

"${kubectl[@]}" rollout status "deployment/${DEPLOYMENT}" --timeout "$ROLLOUT_TIMEOUT"
