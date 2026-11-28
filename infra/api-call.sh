#!/usr/bin/env bash
# Call the API like a client would, and print the HTTP status.
#
#   ./infra/api-call.sh https://github.com/<owner>/<repo> [base_ref] [head_ref]
#
# Expected: from an allowed IP -> 202 {"execution": ...}; from any other IP
# the request is rejected by the platform with 403 before it reaches the code.
# Bad input (e.g. a non-GitHub URL) -> 400.

source "$(dirname "${BASH_SOURCE[0]}")/env.sh"
require_az

REPO_URL="${1:?usage: api-call.sh <repo_url> [base_ref] [head_ref]}"
BASE="${2:-HEAD~1}"
HEAD="${3:-HEAD}"

HOST="$(function_host)"
# Reading the key goes through the management plane (ARM), which is not subject
# to the Function App's IP rules — so this works even from a blocked IP, which
# is what lets you test the 403.
KEY="$(az functionapp keys list --resource-group "${RESOURCE_GROUP}" --name "${FUNCTION_APP_NAME}" \
  --query functionKeys.default -o tsv)"

BODY="$(python3 -c 'import json,sys; print(json.dumps(dict(zip(("repo_url","base_ref","head_ref"), sys.argv[1:]))))' \
  "${REPO_URL}" "${BASE}" "${HEAD}")"

curl -sS -w '\nHTTP %{http_code}\n' -X POST "https://${HOST}/api/explain" \
  -H "x-functions-key: ${KEY}" -H 'Content-Type: application/json' -d "${BODY}"
