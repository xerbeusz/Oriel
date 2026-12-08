import json
import os
from pathlib import Path
import subprocess
import sys

kind = sys.argv[1]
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
selected = [p for p in files if p.suffix in suffixes[kind] and p != Path("scripts/format-preview.py")]
if kind == "qml":
    selected = selected[int(sys.argv[2])::3]
changed = 0
for path in selected:
    original = path.read_bytes()
    if kind == "cpp":
        formatted = subprocess.check_output(["clang-format-18", "--style={BasedOnStyle: LLVM, IndentWidth: 4, ColumnLimit: 100, SortIncludes: Never}", path])
    elif kind == "python":
        formatted = subprocess.check_output([os.environ["RUNNER_TEMP"] + "/ruff-x86_64-unknown-linux-gnu/ruff", "format", "--target-version", "py310", "--line-length", "100", "--stdin-filename", path, "-"], input=original)
    elif kind == "shell":
        formatted = subprocess.check_output([os.environ["RUNNER_TEMP"] + "/shfmt", "-i", "4", "-ci", "-bn", path])
    elif kind == "qml":
        root = Path(os.environ["QT_ROOT_DIR"])
        tool = next(p for p in [root / "bin/qmlformat", root / "libexec/qmlformat"] if p.is_file())
        formatted = subprocess.check_output([tool, "--ignore-settings", "--column-width", "100", "--semicolon-rule", "essential", path])
    else:
        text = original.decode("utf-8")
        if path.parent == Path("qml") and any(line.startswith("var source = ") for line in text.splitlines()):
            print(f"ORIEL_DEFERRED {path}", flush=True)
            continue
        pragma = ".pragma library\n"
        prefix = pragma if text.startswith(pragma) else ""
        formatted = prefix.encode() + subprocess.check_output(
            ["prettier", "--parser", "babel", "--tab-width", "4", "--print-width", "100", "--single-quote", "--trailing-comma", "none"],
            input=text[len(prefix):].encode(),
        )
    if formatted == original:
        continue
    path.write_bytes(formatted)
    changed += 1
    content = formatted.decode("utf-8")
    chunks = [content[i:i+4000] for i in range(0, len(content), 4000)]
    for i, chunk in enumerate(chunks):
        print("ORIEL_FORMAT " + json.dumps({"path": path.as_posix(), "part": i, "total": len(chunks), "text": chunk}), flush=True)
print(f"ORIEL_FORMAT_SUMMARY {kind} {changed}/{len(selected)}", flush=True)
