#!/usr/bin/env bash
# Installs the kubectl that renders and applies the manifests, for Linux on amd64 as GitHub's
# runners are, and adds it to the job's PATH. CI and the deploy workflow both use it, so that
# the kustomize CI checks is the one that renders what the cluster runs, and a runner update
# changes neither. kubectl supports one minor version of skew from the cluster's.
#
#   bash scripts/install-kubectl.sh
set -euo pipefail

# Follows the cluster's Kubernetes version, as kubernetesVersion in .kube-linter.yaml does:
# upgrade them together.
readonly KUBECTL_VERSION=v1.37.3
readonly KUBECTL_SHA256=9a1b55af2795b25dd288dbef62387db9b5530087ab918d28c6ad067f2e3cb07c

dir="${RUNNER_TEMP:?run this in GitHub Actions}/kubectl"
mkdir -p "$dir"
curl --silent --show-error --fail --location \
    --retry 5 --retry-delay 5 --retry-connrefused \
    --output "${dir}/kubectl" \
    "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl"
echo "${KUBECTL_SHA256}  ${dir}/kubectl" | sha256sum --check --strict
chmod +x "${dir}/kubectl"
echo "$dir" >> "${GITHUB_PATH:?run this in GitHub Actions}"
"${dir}/kubectl" version --client
