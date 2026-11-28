#!/usr/bin/env bash
# Build the network for NETWORK_MODE=vnet: a VNet, an Azure Firewall with an
# FQDN allow-list, and a route table that forces the Container Apps subnet's
# outbound traffic through that firewall. Everything not on the allow-list is
# denied (Azure Firewall is deny-by-default).
#
# COST: Azure Firewall Standard bills hourly while it exists (roughly a few USD
# for an afternoon). Run ./infra/network-down.sh as soon as you are done.
#
# Run order:  network-up.sh  ->  NETWORK_MODE=vnet deploy.sh  ->  egress-test.sh
# Safe to re-run: existing resources are skipped.

source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require_az
require_providers

# Firewall-policy subcommands live in this extension.
az extension show --name azure-firewall --output none 2>/dev/null \
  || az extension add --name azure-firewall --only-show-errors --output none

RG=(--resource-group "${RESOURCE_GROUP}")

echo "==> resource group: ${RESOURCE_GROUP}"
az group create --name "${RESOURCE_GROUP}" --location "${LOCATION}" --output none

echo "==> vnet ${VNET_NAME} (${VNET_CIDR}) + subnet ${ACA_SUBNET_NAME} (${ACA_SUBNET_CIDR})"
if ! az network vnet show "${RG[@]}" --name "${VNET_NAME}" --output none 2>/dev/null; then
  az network vnet create "${RG[@]}" --location "${LOCATION}" \
    --name "${VNET_NAME}" --address-prefixes "${VNET_CIDR}" \
    --subnet-name "${ACA_SUBNET_NAME}" --subnet-prefixes "${ACA_SUBNET_CIDR}" \
    --output none
fi
# Workload-profiles environments require the subnet to be delegated to Container Apps.
az network vnet subnet update "${RG[@]}" --vnet-name "${VNET_NAME}" \
  --name "${ACA_SUBNET_NAME}" --delegations Microsoft.App/environments --output none

if ! az network vnet subnet show "${RG[@]}" --vnet-name "${VNET_NAME}" --name AzureFirewallSubnet --output none 2>/dev/null; then
  az network vnet subnet create "${RG[@]}" --vnet-name "${VNET_NAME}" \
    --name AzureFirewallSubnet --address-prefixes "${FW_SUBNET_CIDR}" --output none
fi

echo "==> firewall policy ${FW_POLICY_NAME} (the allow-list)"
if ! az network firewall policy show "${RG[@]}" --name "${FW_POLICY_NAME}" --output none 2>/dev/null; then
  az network firewall policy create "${RG[@]}" --location "${LOCATION}" \
    --name "${FW_POLICY_NAME}" --sku Standard --output none

  az network firewall policy rule-collection-group create "${RG[@]}" \
    --policy-name "${FW_POLICY_NAME}" --name rcg-egress --priority 200 --output none

  # --- FQDN rules: what the agent itself needs ---------------------------------
  # Only HTTPS/443. The first rule creates the collection; the rest are added to it.
  az network firewall policy rule-collection-group collection add-filter-collection "${RG[@]}" \
    --policy-name "${FW_POLICY_NAME}" --rcg-name rcg-egress \
    --name allow-app-fqdn --collection-priority 100 --action Allow \
    --rule-name claude-api --rule-type ApplicationRule \
    --source-addresses "${ACA_SUBNET_CIDR}" --protocols Https=443 \
    --target-fqdns api.anthropic.com --output none

  add_fqdn_rule() {  # name, fqdn...
    local name="$1"; shift
    az network firewall policy rule-collection-group collection rule add "${RG[@]}" \
      --policy-name "${FW_POLICY_NAME}" --rcg-name rcg-egress \
      --collection-name allow-app-fqdn --name "${name}" --rule-type ApplicationRule \
      --source-addresses "${ACA_SUBNET_CIDR}" --protocols Https=443 \
      --target-fqdns "$@" --output none
  }
  # The repository the job clones (git over HTTPS). Add your own host here.
  add_fqdn_rule target-repo github.com
  # Where the job writes its report.
  add_fqdn_rule report-storage "${STORAGE_ACCOUNT_NAME}.blob.core.windows.net"
  # ACR serves image layers from Azure-managed Storage (e.g. jpemanaged135.blob.
  # core.windows.net), not from the registry or data-endpoint hostnames, and the
  # host varies by region/registry — so it needs a wildcard. TRADE-OFF: this also
  # permits *any* blob account, e.g. an attacker's. Closing it needs ACR Premium
  # (dedicated data endpoints / Private Link), which is costlier.
  add_fqdn_rule acr-layer-storage "*.blob.core.windows.net"
  # Image pull: registry endpoint + its regional data endpoint, plus MCR which
  # the Container Apps platform itself pulls from.
  add_fqdn_rule image-pull \
    "${ACR_NAME}.azurecr.io" "${ACR_NAME}.${LOCATION}.data.azurecr.io" \
    mcr.microsoft.com "*.data.mcr.microsoft.com"

  # --- Service-tag rules: platform plumbing ------------------------------------
  # Container Apps needs these when egress is routed through a firewall.
  # Verify against the current "Securing a custom VNet" doc if the environment
  # fails to provision. https://learn.microsoft.com/azure/container-apps/networking
  az network firewall policy rule-collection-group collection add-filter-collection "${RG[@]}" \
    --policy-name "${FW_POLICY_NAME}" --rcg-name rcg-egress \
    --name allow-platform-tags --collection-priority 110 --action Allow \
    --rule-name aca-platform --rule-type NetworkRule \
    --source-addresses "${ACA_SUBNET_CIDR}" --ip-protocols TCP --destination-ports 443 \
    --destination-addresses MicrosoftContainerRegistry AzureFrontDoor.FirstParty \
      AzureActiveDirectory AzureMonitor AzureContainerRegistry \
    --output none
fi

echo "==> public IP + firewall ${FW_NAME} (takes several minutes)"
if ! az network public-ip show "${RG[@]}" --name "${FW_PIP_NAME}" --output none 2>/dev/null; then
  az network public-ip create "${RG[@]}" --location "${LOCATION}" \
    --name "${FW_PIP_NAME}" --sku Standard --allocation-method Static --output none
fi
if ! az network firewall show "${RG[@]}" --name "${FW_NAME}" --output none 2>/dev/null; then
  POLICY_ID="$(az network firewall policy show "${RG[@]}" --name "${FW_POLICY_NAME}" --query id -o tsv)"
  az network firewall create "${RG[@]}" --location "${LOCATION}" \
    --name "${FW_NAME}" --sku AZFW_VNet --tier Standard \
    --firewall-policy "${POLICY_ID}" --output none
  az network firewall ip-config create "${RG[@]}" --firewall-name "${FW_NAME}" \
    --name fw-ipconfig --public-ip-address "${FW_PIP_NAME}" --vnet-name "${VNET_NAME}" \
    --output none
fi
FW_PRIVATE_IP="$(az network firewall show "${RG[@]}" --name "${FW_NAME}" \
  --query 'ipConfigurations[0].privateIPAddress' -o tsv)"
echo "    firewall private IP: ${FW_PRIVATE_IP}"

echo "==> route table: 0.0.0.0/0 -> firewall, attached to ${ACA_SUBNET_NAME}"
if ! az network route-table show "${RG[@]}" --name "${ROUTE_TABLE_NAME}" --output none 2>/dev/null; then
  az network route-table create "${RG[@]}" --location "${LOCATION}" \
    --name "${ROUTE_TABLE_NAME}" --output none
fi
az network route-table route create "${RG[@]}" --route-table-name "${ROUTE_TABLE_NAME}" \
  --name default-via-firewall --address-prefix 0.0.0.0/0 \
  --next-hop-type VirtualAppliance --next-hop-ip-address "${FW_PRIVATE_IP}" --output none
az network vnet subnet update "${RG[@]}" --vnet-name "${VNET_NAME}" \
  --name "${ACA_SUBNET_NAME}" --route-table "${ROUTE_TABLE_NAME}" --output none

echo "==> firewall logs -> Log Analytics (${FW_LOG_WORKSPACE})"
if ! az monitor log-analytics workspace show "${RG[@]}" --workspace-name "${FW_LOG_WORKSPACE}" --output none 2>/dev/null; then
  az monitor log-analytics workspace create "${RG[@]}" --location "${LOCATION}" \
    --workspace-name "${FW_LOG_WORKSPACE}" --output none
fi
WS_ID="$(az monitor log-analytics workspace show "${RG[@]}" --workspace-name "${FW_LOG_WORKSPACE}" --query id -o tsv)"
FW_ID="$(az network firewall show "${RG[@]}" --name "${FW_NAME}" --query id -o tsv)"
az monitor diagnostic-settings create --name fw-to-law --resource "${FW_ID}" \
  --workspace "${WS_ID}" --export-to-resource-specific true \
  --logs '[{"category":"AZFWApplicationRule","enabled":true},{"category":"AZFWNetworkRule","enabled":true}]' \
  --output none

cat <<EOM

Network ready. Next:

  NETWORK_MODE=vnet ./infra/deploy.sh        # environment + job inside the VNet
  ./infra/egress-test.sh                     # allowed vs. blocked destinations
  ./infra/net-logs.sh                        # firewall allow/deny log (lags ~5-10 min)

When finished:  ./infra/network-down.sh      # stop the hourly firewall charge
EOM
