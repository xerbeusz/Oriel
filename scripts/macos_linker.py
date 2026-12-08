#!/usr/bin/env python3
"""Keep the first explicit Qt SDK rpath; forward everything else to Apple clang."""

import os
import sys


def deduplicate_qt_rpath(args, qt_lib):
    """Deduplicate only complete, explicit rpath options for this exact directory."""
    result = []
    seen = False
    i = 0
    patterns = (
        ("-Wl,-rpath," + qt_lib,),
        ("-Wl,-rpath", "-Wl," + qt_lib),
        ("-Xlinker", "-rpath", "-Xlinker", qt_lib),
        ("-rpath", qt_lib),
    )
    while i < len(args):
        match = next((p for p in patterns if tuple(args[i : i + len(p)]) == p), None)
        if match is None:
            result.append(args[i])
            i += 1
            continue
        if not seen:
            result.extend(match)
            seen = True
        i += len(match)
    return result


def main():
    clang = os.environ.get("ORIEL_REAL_CLANG", "")
    qt_lib = os.environ.get("ORIEL_QT_RPATH", "")
    if not os.path.isabs(clang) or not os.path.isabs(qt_lib):
        raise SystemExit("Oriel linker: expected absolute clang and Qt library paths")
    os.execv(clang, [clang, *deduplicate_qt_rpath(sys.argv[1:], qt_lib)])


if __name__ == "__main__":
    main()
