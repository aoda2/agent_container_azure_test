#!/usr/bin/env bash
# Create the HTTP API in front of the job, and deploy its code.
#
#   Client --HTTPS--> Function App --(managed identity)--> Container Apps Job start
#             ^ IP allow-list (api-ip.sh) + function key
#
# Prerequisite: the job exists (./infra/deploy.sh, or NETWORK_MODE=vnet for the
# firewalled one — which also needs ./infra/network-up.sh first). The function
# targets whichever job NETWORK_MODE selects. Safe to re-run.
#
#   ./infra/api-deploy.sh 203.0.113.7 [more IPs/CIDRs...]   # who may call the API
#   ALLOWED_IPS=203.0.113.7 ./infra/api-deploy.sh           # same, via env

source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require_az
require_providers

# Fail before creating anything if we don't know who to allow.
if [[ $# -gt 0 ]]; then ALLOWED_IPS="$(IFS=,; echo "$*")"; fi
[[ -n "${ALLOWED_IPS}" ]] || {
  echo "error: pass the IP(s) allowed to call the API: ./infra/api-deploy.sh <ip> [<ip>...]" >&2
  exit 1
}

RG=(--resource-group "${RESOURCE_GROUP}")

JOB_ID="$(az containerapp job show "${RG[@]}" --name "${JOB_NAME}" --query id -o tsv 2>/dev/null)" || {
  echo "error: job ${JOB_NAME} not found. Run ./infra/deploy.sh first" >&2
  echo "  (NETWORK_MODE=${NETWORK_MODE}; use NETWORK_MODE=vnet for the VNet job)." >&2
  exit 1
}

echo "==> function app: ${FUNCTION_APP_NAME} (Flex Consumption, Python 3.12)"
if ! az functionapp show "${RG[@]}" --name "${FUNCTION_APP_NAME}" --output none 2>/dev/null; then
  az functionapp create "${RG[@]}" --name "${FUNCTION_APP_NAME}" \
    --flexconsumption-location "${LOCATION}" \
    --runtime python --runtime-version 3.12 \
    --storage-account "${STORAGE_ACCOUNT_NAME}" --output none
fi

echo "==> managed identity + least-privilege role on the job only"
PRINCIPAL_ID="$(az functionapp identity assign "${RG[@]}" --name "${FUNCTION_APP_NAME}" \
  --query principalId -o tsv)"
# "Container Apps Jobs Operator" can read and start jobs; it cannot change the
# job's definition. Scoped to this one job, not the resource group.
if [[ -z "$(az role assignment list --assignee "${PRINCIPAL_ID}" --scope "${JOB_ID}" \
    --role "Container Apps Jobs Operator" --query '[0].id' -o tsv)" ]]; then
  az role assignment create --assignee-object-id "${PRINCIPAL_ID}" \
    --assignee-principal-type ServicePrincipal \
    --role "Container Apps Jobs Operator" --scope "${JOB_ID}" --output none
fi

echo "==> app settings"
az functionapp config appsettings set "${RG[@]}" --name "${FUNCTION_APP_NAME}" --output none --settings \
  "SUBSCRIPTION_ID=$(az account show --query id -o tsv)" \
  "RESOURCE_GROUP=${RESOURCE_GROUP}" \
  "JOB_NAME=${JOB_NAME}" \
  "JOB_IMAGE=${IMAGE}" \
  "JOB_CPU=${JOB_CPU}" \
  "JOB_MEMORY=${JOB_MEMORY}" \
  "BLOB_CONTAINER=${BLOB_CONTAINER}"

echo "==> packaging code (dependencies are vendored; no remote build needed)"
BUILD_DIR="${REPO_ROOT}/out/api-build"
ZIP="${REPO_ROOT}/out/api.zip"
rm -rf "${BUILD_DIR}" "${ZIP}"
mkdir -p "${BUILD_DIR}"
cp "${REPO_ROOT}/api/function_app.py" "${REPO_ROOT}/api/host.json" "${BUILD_DIR}/"
python3 -m pip install --quiet --target "${BUILD_DIR}/.python_packages/lib/site-packages" \
  --requirement "${REPO_ROOT}/api/requirements.txt"
(cd "${BUILD_DIR}" && zip -qr "${ZIP}" .)

echo "==> deploying"
az functionapp deployment source config-zip "${RG[@]}" --name "${FUNCTION_APP_NAME}" --src "${ZIP}" --output none

echo "==> IP allow-list"
ALLOWED_IPS="${ALLOWED_IPS}" "$(dirname "${BASH_SOURCE[0]}")/api-ip.sh"

HOST="$(function_host)"
cat <<EOM

Deployed.  POST https://${HOST}/api/explain   (job: ${JOB_NAME})

Call it:        ./infra/api-call.sh https://github.com/<owner>/<repo>
Change the IPs: ./infra/api-ip.sh <cidr> ...
Tear down:      ./infra/cleanup.sh
EOM
