"""Produce a candidate from the pre-formatting source and verify exact Git blobs."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys

kind = sys.argv[1]
baseline = sys.argv[2]
suffixes = {
    "cpp": {".cpp", ".mm", ".h"},
    "python": {".py"},
    "shell": {".sh"},
    "js": {".js", ".mjs"},
    "qml": {".qml"},
}
files = [
    Path(os.fsdecode(name))
    for name in subprocess.check_output(["git", "ls-files", "-z"]).split(b"\0")
    if name and not name.startswith((b"legal/", b"assets/translation/vendor/"))
]
selected = [p for p in files if p.suffix in suffixes[kind]]
if kind == "qml":
    selected = selected[int(sys.argv[3])::3]
changed = 0

def blob_id(data):
    return hashlib.sha1(f"blob {len(data)}\0".encode() + data).hexdigest()

for path in selected:
    current = path.read_bytes()
    if path == Path("scripts/check-source.py"):
        original = current
    else:
        original = subprocess.check_output(["git", "show", f"{baseline}:{path.as_posix()}"])
    path.write_bytes(original)
    if kind == "cpp":
        formatted = subprocess.check_output(["clang-format-18", "--style={BasedOnStyle: LLVM, IndentWidth: 4, ColumnLimit: 100, SortIncludes: Never}", path])
    elif kind == "python":
        formatted = subprocess.check_output([os.environ["RUNNER_TEMP"] + "/ruff-x86_64-unknown-linux-gnu/ruff", "format", "--target-version", "py310", "--line-length", "100", "--stdin-filename", path, "-"], input=original)
    elif kind == "shell":
        formatted = subprocess.check_output([os.environ["RUNNER_TEMP"] + "/shfmt", "-i", "4", "-ci", "-bn", path])
    elif kind == "qml":
        root = Path(os.environ["QT_ROOT_DIR"])
        tool = next(p for p in [root / "bin/qmlformat", root / "libexec/qmlformat"] if p.is_file())
        formatted = subprocess.check_output([tool, "--ignore-settings", "--semicolon-rule", "essential", path])
    else:
        source = original.decode("utf-8")
        if path.parent == Path("qml") and any(line.startswith("var source = ") for line in source.splitlines()):
            path.write_bytes(current)
            print(f"ORIEL_DEFERRED {path}", flush=True)
            continue
        pragma = ".pragma library\n"
        prefix = pragma if source.startswith(pragma) else ""
        formatted = prefix.encode() + subprocess.check_output(
            ["prettier", "--parser", "babel", "--tab-width", "4", "--print-width", "100", "--single-quote", "--trailing-comma", "none"],
            input=source[len(prefix):].encode(),
        )
        replacements = {
            "scripts/test_login_offer.js": (
                rb"const handler = src.match(/Timer \{ id: scanTimeout;[^\n]*onTriggered: ([^\n]+) \}/);",
                rb"const handler = src.match(/Timer\s*\{\s*id:\s*scanTimeout\b[^{}]*?onTriggered:[ \t]*([^\r\n;}]+)\s*;?\s*\}/);",
            ),
            "scripts/test_webauth_dialog.js": (
                rb"const handler = source.match(/^    onContextViewChanged:\s*(.+)$/m);",
                rb"const handler = source.match(/^    onContextViewChanged:[ \t]*([^\r\n]*(?:\r?\n[ \t]{8,}[^\r\n]*)*)/m);",
            ),
        }
        if path.as_posix() in replacements:
            old, new = replacements[path.as_posix()]
            if formatted.count(old) != 1:
                raise RuntimeError(f"Unexpected test format: {path}")
            formatted = formatted.replace(old, new)
    path.write_bytes(formatted)
    record = {"path": path.as_posix(), "expected": blob_id(formatted), "current": blob_id(current),
              "before_lines": len(original.splitlines()), "after_lines": len(formatted.splitlines())}
    print("ORIEL_BLOB " + json.dumps(record), flush=True)
    if formatted == current:
        continue
    changed += 1
    content = formatted.decode("utf-8")
    chunks = [content[i:i+4000] for i in range(0, len(content), 4000)]
    for i, chunk in enumerate(chunks):
        print("ORIEL_FORMAT " + json.dumps({"path": path.as_posix(), "part": i, "total": len(chunks), "text": chunk}), flush=True)
print(f"ORIEL_FORMAT_SUMMARY {kind} {changed}/{len(selected)}", flush=True)
