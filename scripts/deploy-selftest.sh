#!/usr/bin/env bash
# Proves that deploy.sh removes only the NetworkPolicies the manifests no longer have, and none
# when it cannot list them all, and that it changes nothing when the cluster refuses the
# manifests, with kubectl, gh and verify-image.sh stubbed, so no cluster or network. CI runs it, so that an edit that could delete a policy still in use fails there.
#
#   bash scripts/deploy-selftest.sh
set -euo pipefail

readonly TAG=v0.2.0
readonly IMAGE=ghcr.io/adorsys-gis/status-list-portal@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
readonly POLICY=networkpolicy.networking.k8s.io/status-list-portal

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
calls="${work}/calls"

# deploy.sh runs the verify-image.sh beside it, which verify-image-selftest.sh covers.
cp scripts/deploy.sh "${work}/deploy.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "${work}/verify-image.sh"
mkdir -p "${work}/overlay/migrate"
touch "${work}/overlay/migrate/kustomization.yaml"

mkdir "${work}/bin"
cat > "${work}/bin/gh" << STUB
#!/usr/bin/env bash
[ "\$1 \$2" = "release view" ] && echo "${IMAGE}"
STUB
# kubectl answers as a cluster would, from the STUB_* variables for the policy lists.
cat > "${work}/bin/kubectl" << 'STUB'
#!/usr/bin/env bash
echo "kubectl $*" >> "$STUB_CALLS"
case " $* " in
    *" kustomize "*)
        printf '%s\n' 'kind: Pod' 'metadata:' '  namespace: portal' 'spec:' '  containers:' \
            '    - image: ghcr.io/adorsys-gis/status-list-portal:set-by-deploy'
        ;;
    *" create "*" --output name "*)
        [ -z "$STUB_RENDERED" ] || echo "$STUB_RENDERED"
        exit "$STUB_RENDERED_STATUS"
        ;;
    *" create "*) echo portal ;;
    *" get job "*) echo Complete ;;
    *" get networkpolicy "*)
        [ -z "$STUB_LIVE" ] || echo "$STUB_LIVE"
        exit "$STUB_LIVE_STATUS"
        ;;
    *" apply --dry-run=server "*) exit "$STUB_DRY_RUN_STATUS" ;;
    *" delete "* | *" apply "* | *" rollout status "*) ;;
    *) exit 1 ;;
esac
STUB
chmod +x "${work}/bin/gh" "${work}/bin/kubectl"

export STUB_CALLS="$calls" STUB_RENDERED STUB_RENDERED_STATUS STUB_LIVE STUB_LIVE_STATUS \
    STUB_DRY_RUN_STATUS

# Two policies in the manifests, and a third on the cluster that they no longer have: every
# later case changes one thing.
reset() {
    : > "$calls"
    STUB_RENDERED=$(printf '%s\n' job.batch/status-list-portal-migrate \
        "${POLICY}-migrate" deployment.apps/status-list-portal "${POLICY}-server")
    STUB_RENDERED_STATUS=0
    STUB_LIVE=$(printf '%s\n' "${POLICY}-migrate" "${POLICY}-server" "${POLICY}-smtp")
    STUB_LIVE_STATUS=0
    STUB_DRY_RUN_STATUS=0
}

deploy() {
    PATH="${work}/bin:${PATH}" bash "${work}/deploy.sh" "${work}/overlay" "$TAG" 2>&1
}

deleted_policies() {
    grep -E ' delete networkpolicy\.' "$calls" | sed 's/.* delete //' || true
}

reset
if ! output=$(deploy); then
    echo "::error::deploy.sh failed on a deployment that should pass."
    echo "$output"
    exit 1
fi
if [ "$(deleted_policies)" != "${POLICY}-smtp" ]; then
    echo "::error::deploy.sh should delete only ${POLICY}-smtp; it deleted: $(deleted_policies)"
    exit 1
fi
echo "deletes only the policy the manifests no longer have"

# Each listing fails after printing part of what it would.
for listing in rendered live; do
    reset
    if [ "$listing" = rendered ]; then
        STUB_RENDERED="${POLICY}-migrate"
        STUB_RENDERED_STATUS=1
    else
        STUB_LIVE="${POLICY}-smtp"
        STUB_LIVE_STATUS=1
    fi
    if output=$(deploy); then
        echo "::error::deploy.sh succeeded although listing the ${listing} policies failed."
        echo "$output"
        exit 1
    fi
    if [ -n "$(deleted_policies)" ]; then
        echo "::error::deploy.sh deleted policies although listing the ${listing} ones failed: $(deleted_policies)"
        exit 1
    fi
    echo "stops, and deletes nothing, when listing the ${listing} policies fails"
done

reset
STUB_RENDERED=deployment.apps/status-list-portal
if ! output=$(deploy); then
    echo "::error::deploy.sh failed on manifests without NetworkPolicies."
    echo "$output"
    exit 1
fi
if [ -n "$(deleted_policies)" ]; then
    echo "::error::deploy.sh deleted policies although the manifests list none: $(deleted_policies)"
    exit 1
fi
echo "deletes nothing when the manifests list no policy"

# The cluster refuses an object, such as one of a kind it lacks or that the deploy may not manage.
reset
STUB_DRY_RUN_STATUS=1
if output=$(deploy); then
    echo "::error::deploy.sh succeeded although the cluster refused the manifests."
    echo "$output"
    exit 1
fi
if grep -E ' delete | apply ' "$calls" | grep -qv -- '--dry-run=server'; then
    echo "::error::deploy.sh changed the cluster although it refused the manifests:"
    grep -E ' delete | apply ' "$calls" | grep -v -- '--dry-run=server'
    exit 1
fi
echo "changes nothing when the cluster refuses the manifests"
