"""HTTP front door for the explain-code job (the "API Gateway + Lambda" part).

POST /api/explain  {"repo_url": "...", "base_ref": "...", "head_ref": "..."}
  -> starts one execution of the Container Apps Job, returns 202 + execution name.

Who may call this is decided *outside* this code: the Function App's access
restrictions (IP allow-list) reject other callers before any code runs, and the
function key is a second factor. What the caller may make the job do is decided
*here*: the task is fixed, and every value that reaches the job is validated.

Uses only the standard library plus azure-functions: the managed identity token
comes from the App Service identity endpoint, so no azure-identity is needed.
"""

import json
import logging
import os
import re
import urllib.error
import urllib.request

import azure.functions as func

app = func.FunctionApp(http_auth_level=func.AuthLevel.FUNCTION)

ARM = "https://management.azure.com"
START_API_VERSION = "2024-03-01"

# repo_url is passed to `git clone` inside the job, so accept only plain
# https GitHub URLs: no other hosts (the job's firewall allow-list wouldn't
# allow them anyway), no credentials, no query strings.
REPO_URL_RE = re.compile(r"^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
# Refs/ranges like HEAD~5, main, v1.2.3, abc1234. Must not start with "-" so a
# value can never be read as a git option.
REF_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_./~^-]{0,99}$")


def _bad_request(message: str) -> func.HttpResponse:
    return func.HttpResponse(json.dumps({"error": message}), status_code=400,
                             mimetype="application/json")


def _managed_identity_token() -> str:
    """Access token for ARM, from the Function App's managed identity."""
    request = urllib.request.Request(
        f"{os.environ['IDENTITY_ENDPOINT']}?resource={ARM}/&api-version=2019-08-01",
        headers={"X-IDENTITY-HEADER": os.environ["IDENTITY_HEADER"]},
    )
    with urllib.request.urlopen(request, timeout=10) as response:
        return json.load(response)["access_token"]


def _start_job(repo_url: str, base_ref: str, head_ref: str) -> dict:
    job = os.environ["JOB_NAME"]
    url = (
        f"{ARM}/subscriptions/{os.environ['SUBSCRIPTION_ID']}"
        f"/resourceGroups/{os.environ['RESOURCE_GROUP']}"
        f"/providers/Microsoft.App/jobs/{job}/start?api-version={START_API_VERSION}"
    )
    # An execution's env list replaces the job's stored one (see
    # infra/run-job.sh), so the secret refs must be repeated here.
    env = [
        {"name": "ANTHROPIC_API_KEY", "secretRef": "anthropic-api-key"},
        {"name": "STORAGE_CONNECTION_STRING", "secretRef": "storage-connection-string"},
        {"name": "BLOB_CONTAINER", "value": os.environ["BLOB_CONTAINER"]},
        {"name": "TASK", "value": "explain-code"},  # fixed: callers cannot pick the task
        {"name": "TARGET_REPO_URL", "value": repo_url},
        {"name": "BASE_REF", "value": base_ref},
        {"name": "HEAD_REF", "value": head_ref},
    ]
    # The start API takes the container list directly (a StartJobExecutionTemplate),
    # not wrapped in "template" like the job's create/update body.
    body = {"containers": [{
        "name": job,
        "image": os.environ["JOB_IMAGE"],
        "env": env,
        "resources": {"cpu": float(os.environ["JOB_CPU"]), "memory": os.environ["JOB_MEMORY"]},
    }]}
    request = urllib.request.Request(
        url, data=json.dumps(body).encode(), method="POST",
        headers={"Authorization": f"Bearer {_managed_identity_token()}",
                 "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.loads(response.read() or b"{}")


@app.route(route="explain", methods=["POST"])
def explain(req: func.HttpRequest) -> func.HttpResponse:
    try:
        payload = req.get_json()
    except ValueError:
        return _bad_request("body must be JSON")
    if not isinstance(payload, dict):
        return _bad_request("body must be a JSON object")

    repo_url = str(payload.get("repo_url", ""))
    base_ref = str(payload.get("base_ref", "HEAD~1"))
    head_ref = str(payload.get("head_ref", "HEAD"))
    if not REPO_URL_RE.fullmatch(repo_url):
        return _bad_request("repo_url must look like https://github.com/<owner>/<repo>")
    for name, value in (("base_ref", base_ref), ("head_ref", head_ref)):
        if not REF_RE.fullmatch(value):
            return _bad_request(f"{name} contains characters that are not allowed")

    try:
        started = _start_job(repo_url, base_ref, head_ref)
    except urllib.error.HTTPError as exc:
        # Log ARM's reason server-side; do not hand internals back to the caller.
        logging.error("job start failed: %s %s", exc.code, exc.read()[:500])
        return func.HttpResponse(json.dumps({"error": "could not start the job"}),
                                 status_code=502, mimetype="application/json")

    return func.HttpResponse(
        json.dumps({"execution": started.get("name"), "task": "explain-code"}),
        status_code=202, mimetype="application/json")
