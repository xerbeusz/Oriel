"""Validate complete embedded UI catalogs and stage matching native Qt catalogs."""

from __future__ import annotations

from collections import Counter
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

LOCALE = re.compile(r"[a-z]{2,3}(?:-[A-Z][a-z]{3})?(?:-(?:[A-Z]{2}|[0-9]{3}))?\Z")
PLACEHOLDER = re.compile(r"%[1-9][0-9]*")
STATIC_KEY = re.compile(r'qsTranslate\("OrielUI",\s*("(?:\\.|[^"\\])*")\)')
DYNAMIC_KEY = re.compile(r'\[new RegExp\("(?:\\.|[^"\\])*"\),\s*("(?:\\.|[^"\\])*")\]')
MODULES = ("qtbase", "qtdeclarative", "qtwebengine")


def unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"Duplicate catalog key: {key!r}")
        result[key] = value
    return result


def load_catalog(path):
    data = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_pairs)
    if not isinstance(data, dict) or not data:
        raise ValueError(f"Empty or invalid catalog: {path}")
    for key, value in data.items():
        if not isinstance(value, str) or not value.strip() or not key.strip():
            raise ValueError(f"Invalid entry in {path.name}: {key!r}")
        if Counter(PLACEHOLDER.findall(key)) != Counter(PLACEHOLDER.findall(value)):
            raise ValueError(f"Placeholder mismatch in {path.name}: {key!r}")
    return data


def validate(root):
    folder = root / "qml/i18n"
    catalogs = {}
    for path in sorted(folder.glob("*.json")):
        lang = path.stem
        if not LOCALE.fullmatch(lang) or lang.split("-")[0] in {"he", "iw"}:
            raise ValueError(f"Unsupported catalog filename: {path.name}")
        catalogs[lang] = load_catalog(path)
    if not {"en", "pl"} <= catalogs.keys():
        raise ValueError("English and Polish base catalogs are required")
    keys = set(catalogs["en"])
    for lang, catalog in catalogs.items():
        if set(catalog) != keys:
            raise ValueError(
                f"Incomplete catalog {lang}: {len(keys - set(catalog))} missing, {len(set(catalog) - keys)} extra"
            )
    if any(key != text for key, text in catalogs["pl"].items()):
        raise ValueError("Polish base catalog must preserve the original source strings")
    required = set()
    for path in (root / "qml").glob("*"):
        if path.suffix not in {".qml", ".js"}:
            continue
        source = path.read_text(encoding="utf-8")
        for pattern in (STATIC_KEY, DYNAMIC_KEY):
            required.update(json.loads(m.group(1)) for m in pattern.finditer(source))
    missing = required - keys
    if missing:
        raise ValueError(f"Unregistered UI source strings: {sorted(missing)!r}")
    return sorted(catalogs)


def configure_info(info, languages):
    info["CFBundleDevelopmentRegion"] = "en"
    info["CFBundleLocalizations"] = list(languages)


def stage_missing_qt_buttons(qt_root, destination, base):
    language = "nb" if base == "no" else base
    source = Path(__file__).parent / "qtbase_fallback" / (language + ".ts")
    if not source.is_file():
        return False
    compiler = next(
        (p for p in (qt_root / "bin/lrelease", qt_root / "libexec/lrelease") if p.is_file()), None
    )
    if compiler is None:
        print(
            f"NOTE: Qt lrelease unavailable; supplementary standard-button catalog for {base} not built.",
            flush=True,
        )
        return False
    target = destination / ("qtbase_" + base + ".qm")
    with tempfile.TemporaryDirectory(prefix="oriel-qtbuttons-", dir=destination) as folder:
        temporary = Path(folder) / target.name
        subprocess.run([str(compiler), str(source), "-qm", str(temporary)], check=True)
        if not temporary.is_file() or temporary.stat().st_size == 0:
            raise RuntimeError(f"Qt lrelease did not produce {target.name}")
        temporary.replace(target)
    print(f"Qt {base}: supplemental standard-button catalog (partial Qt coverage).", flush=True)
    return True


def stage_qt_catalogs(qt_root, resources, languages):
    source = qt_root / "translations"
    destination = resources / "OrielQtTranslations"
    destination.mkdir(exist_ok=True)
    seen_bases = set()
    for lang in languages:
        if lang == "en":
            continue
        # All aliases of a base use the same set of trusted SDK files.
        base = lang.split("-")[0]
        if base in seen_bases:
            continue
        seen_bases.add(base)
        for module in MODULES:
            files = sorted(source.glob(f"{module}_{base}*.qm"))
            for path in files:
                stem = path.stem.removeprefix(module + "_")
                if stem != base and not stem.startswith(base + "_"):
                    continue
                if path.is_file() and path.resolve().is_relative_to(qt_root.resolve()):
                    shutil.copy2(path, destination / path.name)
        matching = [
            p
            for p in destination.glob(f"qtbase_{base}*.qm")
            if p.stem == "qtbase_" + base or p.stem.startswith("qtbase_" + base + "_")
        ]
        if not matching and not stage_missing_qt_buttons(qt_root, destination, base):
            print(
                f"NOTE: Qt SDK has no qtbase catalog for {lang}; some native controls may remain English.",
                flush=True,
            )


if __name__ == "__main__":
    root = Path(__file__).resolve().parent.parent
    languages = validate(root)
    print("UI catalogs verified: " + ", ".join(languages))
