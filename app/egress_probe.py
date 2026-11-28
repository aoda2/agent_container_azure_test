"""Egress probe: try HTTPS requests to a few hosts and report which get through.

Run by infra/egress-test.sh inside the Container Apps job to show what the
firewall allows. It needs no API key and makes no model calls.
"""

import socket
import sys
import urllib.request

# (label, url, expected) — "expected" is what a correctly configured
# firewall should do, so the output reads as pass/fail rather than raw data.
PROBES = [
    ("Claude API", "https://api.anthropic.com/", "allow"),
    ("GitHub", "https://github.com/", "allow"),
    ("example.com", "https://example.com/", "block"),
    ("httpbin.org", "https://httpbin.org/get", "block"),
]
TIMEOUT_SECONDS = 10


def reachable(url: str) -> tuple[bool, str]:
    """True if we got any HTTP response, even an error status (e.g. 404)."""
    try:
        urllib.request.urlopen(url, timeout=TIMEOUT_SECONDS)
        return True, "HTTP 200"
    except urllib.error.HTTPError as exc:
        return True, f"HTTP {exc.code}"
    except (urllib.error.URLError, socket.timeout, OSError) as exc:
        return False, type(getattr(exc, "reason", exc)).__name__


def main() -> int:
    unexpected = 0
    print(f"{'target':<14} {'result':<9} {'detail':<22} verdict")
    for label, url, expected in PROBES:
        ok, detail = reachable(url)
        result = "reachable" if ok else "blocked"
        good = ok == (expected == "allow")
        unexpected += not good
        print(f"{label:<14} {result:<9} {detail:<22} {'OK' if good else 'UNEXPECTED'}")
    return 1 if unexpected else 0


if __name__ == "__main__":
    sys.exit(main())
