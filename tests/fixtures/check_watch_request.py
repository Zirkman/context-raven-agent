"""Snapshot the desktop request at opener entry and check its wire format."""

import json
import os
from pathlib import Path
import stat
import sys
import time
from urllib.parse import parse_qs, quote, urlsplit
from uuid import UUID


def capture(url):
    observed = {"url": url}
    request, = parse_qs(urlsplit(url).query).get("request", [""])
    if request:
        mirror = os.environ.get("CONTEXT_RAVEN_MIRROR") or (
            Path.home() / "Library/Application Support/com.contextraven.desktop/watched-folders.json"
        )
        path = Path(mirror).parent / "watch-requests" / f"{request}.json"
        try:
            observed["mode"] = stat.S_IMODE(path.stat().st_mode)
            observed["body"] = path.read_text(encoding="utf-8")
        except (OSError, UnicodeError):
            pass
        observed["openedAt"] = time.time_ns() // 1_000_000
    with open(os.environ["WATCH_OPEN_LOG"], "a", encoding="utf-8") as log:
        print(json.dumps(observed), file=log)


def check(label, expected_path, started_at, reveal=""):
    log = Path(os.environ["WATCH_OPEN_LOG"])
    observed = json.loads(log.read_text(encoding="utf-8").splitlines()[-1])
    url = observed["url"]
    query = parse_qs(urlsplit(url).query)
    request = query.get("request", [""])[0]
    try:
        assert str(UUID(request, version=4)) == request
    except (ValueError, AssertionError):
        sys.exit(f"FAIL {label}-id: opener did not get a lowercase UUIDv4")
    expected_url = f"contextraven://watch?path={quote(expected_path, safe='')}&request={request}"
    if reveal == "reveal":
        expected_url += "&reveal=1"
    if url != expected_url:
        sys.exit(f"FAIL {label}-url: opener got a different path or query")
    if "body" not in observed:
        sys.exit(f"FAIL {label}-before-open: matching request file missing at opener entry")
    try:
        payload = json.loads(observed["body"])
        assert payload["path"] == expected_path
    except (ValueError, KeyError, TypeError, AssertionError):
        sys.exit(f"FAIL {label}-json: JSON path did not round-trip")
    created_at = payload.get("createdAt")
    if type(created_at) is not int or not int(started_at) * 1000 <= created_at <= observed["openedAt"]:
        sys.exit(f"FAIL {label}-timestamp: expected Unix milliseconds within the handoff window")
    if observed["mode"] != 0o600:
        sys.exit(f"FAIL {label}-mode: expected 0600, got {observed['mode']:04o}")


if sys.argv[1] == "capture":
    capture(sys.argv[2])
else:
    check(*sys.argv[2:])
