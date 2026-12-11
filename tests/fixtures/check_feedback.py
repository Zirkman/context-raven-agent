"""Compare the loopback request with the approved payload."""

from pathlib import Path
import json
import sys

log, platform, image, message, version, path, plugin = sys.argv[1:]
requests = [json.loads(line) for line in Path(log).read_text().splitlines()]
request, = [item for item in requests if item["path"] == path]
fields = request["fields"]
names = [part["name"] for part in fields]
if names != ["message", "email", "version", "platform", "plugin", "images"]:
    raise SystemExit(f"FAIL feedback-fields {path}: unexpected multipart field names {names!r}")

expected = {
    "message": message,
    "email": "tester@example.invalid",
    "version": version,
    "platform": platform,
    "plugin": plugin,
}
for name, part in zip(names, fields):
    data = bytes.fromhex(part["bytes"])
    if name in expected:
        if data != expected[name].encode() or part["filename"] is not None:
            raise SystemExit(f"FAIL feedback-{name} {path}: expected literal text with no upload filename")
    else:
        file = Path(image)
        assert data == file.read_bytes(), "FAIL feedback-image expected exact image bytes"
        assert part["type"] == "image/png", "FAIL feedback-image expected image/png"
        # curl percent-encodes quotes in Content-Disposition on some versions.
        assert part["filename"].replace("%22", '"') == file.name, "FAIL feedback-image expected only the basename"
print("PASS feedback multipart fields, image metadata and bytes")
