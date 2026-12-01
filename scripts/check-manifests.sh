#!/usr/bin/env bash
# Builds every kustomization under deploy/ and lints what they render with kube-linter, as CI
# does. Every container must run the portal's image, which scripts/deploy.sh replaces with
# the release's digest: it refuses any other. Needs kubectl and kube-linter.
#
#   bash scripts/check-manifests.sh
set -euo pipefail

readonly DEPLOY_DIR=deploy
readonly IMAGE_NAME=ghcr.io/adorsys-gis/status-list-portal

rendered_dir=$(mktemp -d)
trap 'rm -rf "$rendered_dir"' EXIT

other_images=0
while IFS= read -r kustomization; do
    dir=$(dirname "$kustomization")
    # A component builds only as part of the kustomizations that use it.
    if grep -q '^kind: Component$' "$kustomization"; then
        continue
    fi
    rendered="${rendered_dir}/$(tr / - <<< "$dir").yaml"
    echo "Building ${dir}"
    kubectl kustomize "$dir" > "$rendered"
    others=$(grep -E '^[[:space:]]*(- )?image: ' "$rendered" \
        | grep -vE "image: ${IMAGE_NAME}([:@][^[:space:]]*)?\$" || true)
    if [ -n "$others" ]; then
        echo "${dir} runs other images than the portal's:"
        echo "$others"
        other_images=1
    fi
done < <(find "$DEPLOY_DIR" -name kustomization.yaml | sort)

# The namespaces are applied on their own, outside the kustomizations.
kube-linter lint "$rendered_dir" "$DEPLOY_DIR"/overlays/*/namespace.yaml
exit "$other_images"
