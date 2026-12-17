#!/usr/bin/env bash
# Builds every kustomization under deploy/ and lints what they render with kube-linter, as CI
# does. Every container must run the portal's image, which scripts/deploy.sh replaces with
# the release's digest: it refuses any other. .kube-linter.yaml adds a check of every object
# against its kind's schema, which downloads the schemas. The alert rules of a kustomization's
# PrometheusRules are checked with promtool, and must pass the tests in its alerts.test.yaml.
# Needs kubectl, kube-linter, yq and promtool.
#
#   bash scripts/check-manifests.sh
set -euo pipefail

readonly DEPLOY_DIR=deploy
readonly IMAGE_NAME=ghcr.io/adorsys-gis/status-list-portal
# Where a kustomization's tests find its rules.
readonly RULES_FILE=alerts.rules.yaml
readonly RULE_TESTS=alerts.test.yaml

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT
# Only what kube-linter lints.
rendered_dir="${work_dir}/rendered"
mkdir "$rendered_dir"

# Checks the rules of the PrometheusRules in $2, rendered from kustomization $1, and runs the
# tests beside the kustomization on them.
check_alerts() {
    local rules
    rules=$(yq eval-all \
        '[select(.kind == "PrometheusRule") | .spec.groups[]] | select(length > 0) | {"groups": .}' \
        "$2")
    if [ -z "$rules" ]; then
        return 0
    fi
    if [ ! -f "$1/${RULE_TESTS}" ]; then
        echo "$1 has alert rules but no ${RULE_TESTS}."
        return 1
    fi
    local rules_dir
    rules_dir="${work_dir}/rules/$(tr / - <<< "$1")"
    mkdir -p "$rules_dir"
    echo "$rules" > "${rules_dir}/${RULES_FILE}"
    cp "$1/${RULE_TESTS}" "$rules_dir"
    promtool check rules "${rules_dir}/${RULES_FILE}"
    promtool test rules "${rules_dir}/${RULE_TESTS}"
}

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
    check_alerts "$dir" "$rendered"
done < <(find "$DEPLOY_DIR" -name kustomization.yaml | sort)

# What an overlay's setup/ applies once, outside the kustomizations, is linted too.
kube-linter lint --config .kube-linter.yaml "$rendered_dir" "$DEPLOY_DIR"/overlays/*/setup
exit "$other_images"
