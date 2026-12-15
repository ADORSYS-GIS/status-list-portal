#!/usr/bin/env bash
# Proves that verify-image.sh refuses what it should and accepts a real release, with gh and
# cosign stubbed, so no network or registry. CI runs it, so that an edit that loosens a check
# fails there.
#
#   bash scripts/verify-image-selftest.sh
set -euo pipefail

readonly VERIFIER=scripts/verify-image.sh
readonly REPOSITORY=ADORSYS-GIS/status-list-portal
readonly TAG=v0.2.0
readonly DIGEST_HEX=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
readonly OTHER_HEX=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
readonly COMMIT=1111111111111111111111111111111111111111
readonly OTHER_COMMIT=2222222222222222222222222222222222222222
readonly IMAGE="ghcr.io/adorsys-gis/status-list-portal@sha256:${DIGEST_HEX}"
readonly IDENTITY="https://github.com/${REPOSITORY}/.github/workflows/release.yml@refs/tags/${TAG}"

stubs=$(mktemp -d)
trap 'rm -rf "$stubs"' EXIT
calls="${stubs}/calls"

# Each stub logs its arguments, then answers from the STUB_* variables. gh's answers are
# what verify-image.sh's --jq filters would print.
cat > "${stubs}/gh" << 'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$STUB_CALLS"
case "$1 $2" in
    "api repos/"*/commits/*) [ -z "$STUB_TAG_COMMIT" ] || echo "$STUB_TAG_COMMIT" ;;
    "attestation verify")
        [ -z "$STUB_ATTESTED" ] || echo "$STUB_ATTESTED"
        exit "$STUB_ATTESTATION_STATUS"
        ;;
    "api repos/"*/compare/*) echo "$STUB_COMPARE" ;;
    *) exit 1 ;;
esac
STUB
cat > "${stubs}/cosign" << 'STUB'
#!/usr/bin/env bash
echo "cosign $*" >> "$STUB_CALLS"
case "$1" in
    version) echo "GitVersion:    ${STUB_COSIGN_VERSION}" ;;
    verify) exit "$STUB_SIGNATURE_STATUS" ;;
    *) exit 1 ;;
esac
STUB
chmod +x "${stubs}/gh" "${stubs}/cosign"

export STUB_CALLS="$calls" STUB_TAG_COMMIT STUB_ATTESTED STUB_ATTESTATION_STATUS STUB_COMPARE \
    STUB_COSIGN_VERSION STUB_SIGNATURE_STATUS

# A real release: every later case changes one thing.
reset() {
    : > "$calls"
    STUB_TAG_COMMIT=$COMMIT
    STUB_ATTESTED="${DIGEST_HEX} ${COMMIT}"
    STUB_ATTESTATION_STATUS=0
    STUB_COMPARE=ahead
    STUB_COSIGN_VERSION=v3.1.5
    STUB_SIGNATURE_STATUS=0
}

verify() {
    PATH="${stubs}:${PATH}" GITHUB_REPOSITORY=$REPOSITORY bash "$VERIFIER" "$@" 2>&1
}

refused() {
    local description=$1
    shift
    if output=$(verify "$@"); then
        echo "::error::verify-image.sh accepted ${description}."
        echo "$output"
        exit 1
    fi
    echo "refuses ${description}"
}

called_with() {
    if ! grep -qF -- "$1" "$calls"; then
        echo "::error::verify-image.sh did not pass: $1"
        cat "$calls"
        exit 1
    fi
}

reset
if ! output=$(verify "$IMAGE" "$TAG"); then
    echo "::error::verify-image.sh refused a real release, so no release can pass it."
    echo "$output"
    exit 1
fi
echo "accepts a real release"
called_with "gh api repos/${REPOSITORY}/commits/refs/tags/${TAG} "
called_with "cosign verify --certificate-identity ${IDENTITY} --certificate-oidc-issuer https://token.actions.githubusercontent.com --certificate-github-workflow-sha ${COMMIT} ${IMAGE}"
called_with "gh attestation verify oci://${IMAGE} --repo ${REPOSITORY} --cert-identity ${IDENTITY} --cert-oidc-issuer https://token.actions.githubusercontent.com --source-ref refs/tags/${TAG} --predicate-type https://slsa.dev/provenance/v1 --deny-self-hosted-runners"
called_with "gh api repos/${REPOSITORY}/compare/${COMMIT}...main "
echo "pins the identity, commit, ref, predicate and runners"

reset
refused "an image named by tag" "ghcr.io/adorsys-gis/status-list-portal:0.2.0" "$TAG"
refused "a ref that is not a release tag" "$IMAGE" main

reset
STUB_COSIGN_VERSION=v2.5.0
refused "cosign 2" "$IMAGE" "$TAG"

reset
STUB_TAG_COMMIT=""
refused "a tag whose commit cannot be found" "$IMAGE" "$TAG"

reset
STUB_SIGNATURE_STATUS=1
refused "an image without a valid signature" "$IMAGE" "$TAG"

reset
STUB_ATTESTATION_STATUS=1
refused "an image without a valid attestation" "$IMAGE" "$TAG"

reset
STUB_ATTESTED=""
refused "gh exiting 0 without any attestation" "$IMAGE" "$TAG"

reset
STUB_ATTESTED="${OTHER_HEX} ${COMMIT}"
refused "provenance for another digest" "$IMAGE" "$TAG"

reset
STUB_ATTESTED="${DIGEST_HEX} ${OTHER_COMMIT}"
refused "provenance for another commit than the tag's" "$IMAGE" "$TAG"

for status in behind diverged; do
    reset
    STUB_COMPARE=$status
    refused "a commit not on main (compared: ${status})" "$IMAGE" "$TAG"
done
