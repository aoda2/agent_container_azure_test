#!/usr/bin/env bash
# Show what the firewall allowed and denied (last hour), newest first.
# Log ingestion lags several minutes; an empty result usually means "too early".

source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require_az

WS_GUID="$(az monitor log-analytics workspace show --resource-group "${RESOURCE_GROUP}" \
  --workspace-name "${FW_LOG_WORKSPACE}" --query customerId -o tsv)"

az monitor log-analytics query --workspace "${WS_GUID}" --output table --analytics-query '
AZFWApplicationRule
| where TimeGenerated > ago(1h)
| project TimeGenerated, SourceIp, Fqdn, Action, Rule
| union (AZFWNetworkRule
    | where TimeGenerated > ago(1h)
    | project TimeGenerated, SourceIp, Fqdn = DestinationIp, Action, Rule)
| order by TimeGenerated desc
| take 100'
