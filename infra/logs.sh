#!/usr/bin/env bash
# Print the console output of a job execution — which includes the Markdown
# review report, since run_agent.py writes the report to stdout and progress
# lines to stderr.
#
# Usage: ./infra/logs.sh [execution-name]   (defaults to the latest execution)

source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require_az

EXECUTION="${1:-}"
if [[ -z "${EXECUTION}" ]]; then
  EXECUTION="$(az containerapp job execution list \
    --name "${JOB_NAME}" \
    --resource-group "${RESOURCE_GROUP}" \
    --query 'sort_by([], &properties.startTime)[-1].name' \
    --output tsv)"
  echo "==> latest execution: ${EXECUTION}" >&2
fi

# `az containerapp job logs show` only works while a replica exists ("No
# replicas found for execution" once the run has finished), so read the console
# logs straight from the environment's Log Analytics workspace instead.
# Ingestion lags the execution by roughly 30-60 seconds; an empty result
# usually just means "too early", not "no output".
WORKSPACE_ID="$(az containerapp env show \
  --name "${ENVIRONMENT_NAME}" \
  --resource-group "${RESOURCE_GROUP}" \
  --query properties.appLogsConfiguration.logAnalyticsConfiguration.customerId \
  --output tsv)"

# Log_s is one console line per row. Lines written in the same instant share a
# timestamp, so their order within it is not guaranteed — the full report is
# also in Blob Storage (see the "[output] uploaded to blob" line).
az monitor log-analytics query \
  --workspace "${WORKSPACE_ID}" \
  --output tsv \
  --analytics-query "ContainerAppConsoleLogs_CL
    | where ContainerJobName_s == '${JOB_NAME}' and ContainerGroupName_s startswith '${EXECUTION}-'
    | order by TimeGenerated asc
    | project Log_s" \
  | cut -f1 | grep -v '^$' || {
  echo "no log lines yet for ${EXECUTION} (wait ~60s and retry), or the query failed." >&2
  exit 1
}
