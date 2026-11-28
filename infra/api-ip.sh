#!/usr/bin/env bash
# Set the API's IP allow-list (the Function App's "access restrictions").
#
#   ./infra/api-ip.sh 203.0.113.7 198.51.100.0/24
#   ALLOWED_IPS=203.0.113.7 ./infra/api-ip.sh
#   ./infra/api-ip.sh 192.0.2.1          # an IP that is not yours: you now get 403
#
# Once any Allow rule exists, Azure denies everything that matches no rule.
# The Kudu/deploy site (scm) is given the same list, so deployments must also
# come from an allowed IP.

source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require_az

if [[ $# -gt 0 ]]; then
  ALLOWED_IPS="$(IFS=,; echo "$*")"
fi
if [[ -z "${ALLOWED_IPS}" ]]; then
  echo "error: no IP given. Pass it as an argument or set ALLOWED_IPS (comma-separated)." >&2
  exit 1
fi

RG=(--resource-group "${RESOURCE_GROUP}" --name "${FUNCTION_APP_NAME}")

echo "==> clearing previous allow-* rules"
for rule in $(az functionapp config access-restriction show "${RG[@]}" \
    --query "ipSecurityRestrictions[?starts_with(name,'allow-')].name" -o tsv); do
  az functionapp config access-restriction remove "${RG[@]}" --rule-name "${rule}" --output none
done

priority=100
IFS=',' read -ra CIDRS <<< "${ALLOWED_IPS}"
for cidr in "${CIDRS[@]}"; do
  cidr="${cidr// /}"
  [[ "${cidr}" == */* ]] || cidr="${cidr}/32"
  echo "==> allow ${cidr}"
  az functionapp config access-restriction add "${RG[@]}" \
    --rule-name "allow-${priority}" --action Allow --ip-address "${cidr}" \
    --priority "${priority}" --output none
  priority=$((priority + 1))
done

az functionapp config access-restriction set "${RG[@]}" --use-same-restrictions-for-scm-site true --output none

echo
az functionapp config access-restriction show "${RG[@]}" \
  --query "ipSecurityRestrictions[].{name:name, action:action, ip:ip_address, priority:priority}" -o table
