#!/usr/bin/env bash
# Builds every kustomization under deploy/ and lints what they render with kube-linter, as CI
# does. Every container must run the portal's image, which scripts/deploy.sh replaces with
# the release's digest: it refuses any other. .kube-linter.yaml adds a check of every object
# against its kind's schema, which downloads the schemas. Needs kubectl and kube-linter.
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

# What an overlay's setup/ applies once, outside the kustomizations, is linted too.
kube-linter lint --config .kube-linter.yaml "$rendered_dir" "$DEPLOY_DIR"/overlays/*/setup
exit "$other_images"
