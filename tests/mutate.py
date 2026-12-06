"""Run a clean control and named regressions in disposable repository copies."""

import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


SCRIPT_DIR = "plugins/context-raven/skills/context-raven/scripts"
MUTATIONS = {
    # Mutations change one decision at a time and must reach the named assertion.
    "encode-spaces": ("watch.sh", 'if (char ~ /^[A-Za-z0-9._~-]$/)', 'if (byte != 32)', "watch-url"),
    "status-no-separator": ("status.sh", 'prefix = root "/"', "prefix = root", "status-sibling"),
    "status-no-unescape": (
        "status.sh", 'if (c == "u") {', r'if (c == "\"") { result = result "\\" c; continue } if (c == "u") {',
        "status-escaped-quote",
    ),
    "status-logical-path": (
        "status.sh", "cd -P --", "cd -L --", "status-canonical",
    ),
    "status-missing-is-empty": (
        "status.sh", "'status=unknown root=' 'Start Context Raven", "'status=not-watched root=' 'Start Context Raven",
        "status-unknown",
    ),
    "watch-allow-root": ("status.sh", '/|"$home"|/net', '"$home"|/net', "watch-refuse root"),
    "watch-allow-home": ("status.sh", '/|"$home"|/net', "/|/net", "watch-refuse home"),
    "watch-always-open": ("watch.sh", 'if ! "$reveal"; then', "if false; then", "watch-suppressed"),
    "open-wrong-app": ("open.sh", 'open -a "$raven_app" "$file"', 'open "$file"', "open-file-args"),
    "feedback-no-consent": ("feedback.sh", 'if ! "$confirmed"; then', "if false; then", "feedback-before-consent-requests"),
    "feedback-file-message": ("feedback.sh", '--form-string "message=$message"', '--form "message=$message"', "feedback-message"),
    "feedback-wrong-success-exit": ("feedback.sh", '200) "$server_success" ;;', "200) false ;;", "feedback-success-exit"),
    "feedback-retry": ("feedback.sh", "--retry 0", "--retry 1 --retry-delay 1", "feedback-429-request-count"),
    "feedback-no-limits": ("feedback.sh", '[ "$total_bytes" -le 10485760 ]', "true", "feedback-image-size"),
    "auto-no-flag": ("auto-watch.sh", '[ -f "$config/auto-watch" ] || exit 0', ":", "auto-no-flag-existing-config"),
    "auto-subdir": ("auto-watch.sh", '[ "$root" = "$dir" ] || exit 0', ":", "auto-subdir"),
    "auto-no-asked": ("auto-watch.sh", 'if [ -e "$asked" ]; then', "if false; then", "auto-second"),
    "hook-force-bash": (
        "plugins/context-raven/hooks/hooks.json", '"type": "command",',
        '"type": "command", "shell": "bash",', "hook-default-shell",
    ),
    "manifest-version": (
        "plugins/context-raven/.codex-plugin/plugin.json", '"version": "0.1.0"',
        '"version": "99.99.99"', "manifest-versions",
    ),
}


def checkout(source, target, catalog):
    for name in (".claude-plugin", "plugins", "tests"):
        shutil.copytree(source / name, target / name)
    (target / ".agents/plugins").mkdir(parents=True)
    shutil.copyfile(catalog, target / ".agents/plugins/marketplace.json")


def run(tree):
    return subprocess.run(
        ["sh", "tests/run.sh"], cwd=tree, text=True, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, timeout=180, check=False,
    )


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("cases", nargs="*", default=["all"])
parser.add_argument("--catalog", type=Path, help="override the source marketplace for a copied tree")
args = parser.parse_args()
source = Path(__file__).resolve().parents[1]
catalog = (args.catalog or source / ".agents/plugins/marketplace.json").resolve(strict=True)
cases = MUTATIONS if args.cases == ["all"] else args.cases
with tempfile.TemporaryDirectory(prefix="context-raven-mutations-") as directory:
    parent = Path(directory)
    pristine = parent / "control"
    checkout(source, pristine, catalog)
    result = run(pristine)
    print(result.stdout, end="", flush=True)
    if result.returncode:
        raise SystemExit("FAIL mutation control did not pass")

    for name in cases:
        file, old, new, assertion = MUTATIONS[name]
        tree = parent / name
        shutil.copytree(pristine, tree)
        path = tree / (file if "/" in file else f"{SCRIPT_DIR}/{file}")
        original = path.read_text(encoding="utf-8")
        if original.count(old) != 1:
            raise SystemExit(f"FAIL {name}: mutation anchor must occur once")
        mutated = original.replace(old, new)
        if name == "status-logical-path":
            mutated = mutated.replace("pwd -P &&", "pwd -L &&")
        path.write_text(mutated, encoding="utf-8")
        result = run(tree)
        match = re.search(fr"FAIL {re.escape(assertion)}[^\r\n]*", result.stdout)
        if result.returncode != 1 or not match:
            print(result.stdout, end="", flush=True)
            raise SystemExit(f"FAIL {name}: expected failing assertion {assertion!r}")
        line = result.stdout.count("\n", 0, match.start()) + 1
        print(f"{name} -> exit {result.returncode}, output line {line}: {match.group()}", flush=True)
