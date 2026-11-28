#!/usr/bin/env bash
# Delete only the billable firewall pieces (firewall, policy, public IP) so the
# hourly charge stops, keeping the VNet, subnet and environments. Re-running
# ./infra/network-up.sh recreates them.
#
# While the firewall is gone, jobs in the VNet environment have NO outbound
# connectivity (the route table still points at the deleted firewall).

source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require_az
RG=(--resource-group "${RESOURCE_GROUP}")

az extension show --name azure-firewall --output none 2>/dev/null \
  || az extension add --name azure-firewall --only-show-errors --output none

echo "==> deleting firewall ${FW_NAME}"
az network firewall delete "${RG[@]}" --name "${FW_NAME}" 2>/dev/null || echo "    (not found)"
echo "==> deleting firewall policy ${FW_POLICY_NAME}"
az network firewall policy delete "${RG[@]}" --name "${FW_POLICY_NAME}" 2>/dev/null || echo "    (not found)"
echo "==> deleting public IP ${FW_PIP_NAME}"
az network public-ip delete "${RG[@]}" --name "${FW_PIP_NAME}" 2>/dev/null || echo "    (not found)"
echo "Done. ./infra/cleanup.sh removes the rest (VNet, environments, registry...)."
