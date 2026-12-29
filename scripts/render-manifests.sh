#!/usr/bin/env bash
# Render k8s/*.yaml.tmpl into k8s/rendered/ using the Terraform outputs
# from examples/complete, then copy the plain manifests alongside.
#
#   cd examples/complete && terraform apply
#   ../../scripts/render-manifests.sh
#   kubectl apply -f ../../k8s/rendered/
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
example_dir="${repo_root}/examples/complete"
out_dir="${repo_root}/k8s/rendered"

command -v envsubst >/dev/null || {
  echo "envsubst not found (install gettext)" >&2
  exit 1
}

CLUSTER_NAME="$(terraform -chdir="${example_dir}" output -raw discovery_tag_value)"
NODE_ROLE_NAME="$(terraform -chdir="${example_dir}" output -raw node_role_name)"
export CLUSTER_NAME NODE_ROLE_NAME

mkdir -p "${out_dir}"
# Only substitute our two variables; leave any other $... in YAML alone.
envsubst '${CLUSTER_NAME} ${NODE_ROLE_NAME}' \
  < "${repo_root}/k8s/ec2nodeclass.yaml.tmpl" \
  > "${out_dir}/ec2nodeclass.yaml"
cp "${repo_root}/k8s/nodepools.yaml" "${out_dir}/nodepools.yaml"

echo "Rendered manifests for cluster '${CLUSTER_NAME}' into ${out_dir}/"
echo "Apply with: kubectl apply -f ${out_dir}/"
