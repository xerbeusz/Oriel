#!/usr/bin/env python3
"""Check first-party sources from a checkout or unchanged source archive."""

import argparse
from pathlib import Path
import subprocess
import tokenize

from source_inventory import SourceInventoryError, source_files as inventory_files

ROOT = Path(__file__).resolve().parents[1]
CPP_SUFFIXES = {".cpp", ".h", ".mm"}


def source_files():
    return [
        ROOT / name
        for name in inventory_files(ROOT)
        if not name.startswith(("assets/translation/vendor/", "legal/"))
    ]


def relative(path):
    return path.relative_to(ROOT).as_posix()


def check_syntax(files):
    checked = 0
    for path in files:
        if path.suffix == ".py":
            with tokenize.open(path) as source:
                compile(source.read(), relative(path), "exec")
        elif path.suffix == ".sh":
            subprocess.run(["bash", "-n", path], check=True)
        elif path.suffix in {".js", ".mjs"}:
            if path.is_relative_to(ROOT / "qml"):
                # Qt's library directive is not part of standard JavaScript.
                source = path.read_text(encoding="utf-8")
                source = "\n".join(
                    "" if line.startswith(".pragma ") else line for line in source.splitlines()
                )
                subprocess.run(["node", "--check"], input=source, text=True, check=True)
            else:
                subprocess.run(["node", "--check", path], check=True)
        else:
            continue
        checked += 1
    print(f"PASS: syntax checked in {checked} Python, Bash and JavaScript files", flush=True)


def report_format(tool, options, files):
    different = []
    for path in files:
        formatted = subprocess.check_output([tool, *options, path])
        if formatted != path.read_bytes():
            different.append(relative(path))
    print(f"FORMAT BASELINE: {Path(tool).name}: {len(different)}/{len(files)} differ")
    for path in different:
        print(f"  {path}")


def report_native_style(files):
    cpp = [path for path in files if path.suffix in CPP_SUFFIXES]
    report_format(
        "clang-format-18",
        ["--style={BasedOnStyle: LLVM, IndentWidth: 4, ColumnLimit: 100, SortIncludes: Never}"],
        cpp,
    )
    scripts = [path for path in files if path.suffix == ".sh"]
    result = subprocess.run(["shellcheck", "--format=gcc", *scripts])
    if result.returncode not in (0, 1):
        raise SystemExit(result.returncode)
    if result.returncode:
        print("ADVISORY: ShellCheck findings require review")
    else:
        print("PASS: ShellCheck")


def qt_tool(root, name):
    for directory in ("bin", "libexec"):
        candidate = root / directory / name
        if candidate.is_file():
            return candidate
    raise FileNotFoundError(f"Qt SDK does not contain {name}")


def report_qml(root, files):
    qml = [path for path in files if path.suffix == ".qml"]
    report_format(
        qt_tool(root, "qmlformat"),
        ["--ignore-settings", "--semicolon-rule", "essential"],
        qml,
    )
    result = subprocess.run(
        [
            qt_tool(root, "qmllint"),
            "-I",
            ROOT / "qml",
            "-I",
            ROOT / "qml/styles",
            *qml,
        ]
    )
    if result.returncode:
        # Some Oriel types are registered by the native executable. Keep the
        # diagnostics visible; compilation and the relocated smoke test are required.
        print(
            f"ADVISORY: qmllint exited {result.returncode}; review native type resolution and warnings"
        )
    else:
        print("PASS: qmllint")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--style-report", action="store_true")
    parser.add_argument("--qt-root", type=Path)
    args = parser.parse_args()
    files = source_files()
    check_syntax(files)
    if args.style_report:
        report_native_style(files)
    if args.qt_root:
        report_qml(args.qt_root, files)


if __name__ == "__main__":
    try:
        main()
    except SourceInventoryError as error:
        raise SystemExit(str(error)) from None
