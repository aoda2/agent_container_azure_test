#!/usr/bin/env bash
# Run the egress probe (app/egress_probe.py) inside the VNet environment and
# print which destinations are reachable. Expected: Claude API and GitHub
# reachable, example.com and httpbin.org blocked.
#
# Needs: network-up.sh, then NETWORK_MODE=vnet deploy.sh (which also builds the
# image that contains the probe). No API key is used and no model is called.

export NETWORK_MODE=vnet
source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require_az

PROBE_JOB="job-egress-probe"

if ! az containerapp job show --name "${PROBE_JOB}" --resource-group "${RESOURCE_GROUP}" --output none 2>/dev/null; then
  echo "==> creating ${PROBE_JOB} in ${ENVIRONMENT_NAME}"
  ACR_USERNAME="$(az acr credential show --name "${ACR_NAME}" --query username --output tsv)"
  ACR_PASSWORD="$(az acr credential show --name "${ACR_NAME}" --query 'passwords[0].value' --output tsv)"
  az containerapp job create \
    --name "${PROBE_JOB}" --resource-group "${RESOURCE_GROUP}" \
    --environment "${ENVIRONMENT_NAME}" --trigger-type Manual \
    --replica-timeout 300 --replica-retry-limit 0 \
    --parallelism 1 --replica-completion-count 1 \
    --image "${IMAGE}" --cpu 0.5 --memory 1.0Gi \
    --registry-server "${ACR_NAME}.azurecr.io" \
    --registry-username "${ACR_USERNAME}" --registry-password "${ACR_PASSWORD}" \
    --command python --args /app/app/egress_probe.py \
    --output none
fi

echo "==> starting ${PROBE_JOB}"
EXECUTION="$(az containerapp job start --name "${PROBE_JOB}" --resource-group "${RESOURCE_GROUP}" --query name -o tsv)"
while true; do
  STATUS="$(az containerapp job execution show --name "${PROBE_JOB}" --resource-group "${RESOURCE_GROUP}" \
    --job-execution-name "${EXECUTION}" --query properties.status -o tsv 2>/dev/null || echo Unknown)"
  case "${STATUS}" in
    Succeeded|Failed|Stopped|Degraded) echo "    status: ${STATUS}"; break ;;
    *) echo "    status: ${STATUS:-Pending} ..."; sleep 10 ;;
  esac
done

echo
echo "Probe output (logs lag ~30-60s; retry if empty):"
echo "  az containerapp job logs show --name ${PROBE_JOB} --resource-group ${RESOURCE_GROUP} \\"
echo "    --container ${PROBE_JOB} --execution ${EXECUTION} --format text"
echo "A 'Failed' status with UNEXPECTED rows means the firewall rules differ from intent."
