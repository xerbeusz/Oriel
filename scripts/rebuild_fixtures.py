"""Materialize the four immutable public inputs for Oriel's native build test."""
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import sys
import tarfile
import tempfile
import time
import urllib.request
from typing import NamedTuple

from pdf_render_fixture import PDFJS_HASHES
from performance_smoke import ROOT, digest


class Pin(NamedTuple):
    name: str
    url: str
    size: int
    sha: str


PDF = Pin("pdfjs-dist-5.4.624", "https://registry.npmjs.org/pdfjs-dist/-/pdfjs-dist-5.4.624.tgz",
          9968929, "5c387457cd03cc2e7b9c9b1ed642e8148d1ba44c3b8e5b5b771526feb24b61b9")


def default_cache():
    parent = (Path.home() / "Library/Caches" if sys.platform == "darwin" else
              Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache"))
    return parent / "OrielBuild" / "fixtures"


def model_pins():
    entries = json.loads((ROOT / "assets/translation/translation-models.json").read_text())["enpl"]
    for role in ("model", "lex", "vocab"):
        entry = entries[role]
        pin = Pin(role, entry["name"], entry["size"], entry["expectedSha256Hash"])
        if (not re.fullmatch(r"[0-9a-f]{64}", pin.sha) or not 0 < pin.size <= 32 * 1024**2
                or not pin.url.startswith("https://storage.googleapis.com/bergamot-models-sandbox/")):
            raise ValueError(f"invalid registry pin for {role}")
        yield pin


def ensure_object(cache, pin, deadline):
    target = cache / (pin.sha + ".bin")
    if target.exists() or target.is_symlink():
        info = target.lstat()
        if stat.S_ISREG(info.st_mode) and info.st_size == pin.size and digest(target) == pin.sha:
            return target
        print(f"Refetching corrupt cached {pin.name}", flush=True)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=cache, delete=False) as out:
            temporary = Path(out.name)
            h = hashlib.sha256()
            size = 0
            with urllib.request.urlopen(pin.url, timeout=15) as source:
                while size <= pin.size:
                    if time.monotonic() >= deadline:
                        raise TimeoutError("acquisition deadline")
                    block = source.read1(min(65536, pin.size + 1 - size))
                    if not block:
                        break
                    size += len(block)
                    h.update(block)
                    out.write(block)
            if size != pin.size or h.hexdigest() != pin.sha:
                raise ValueError("size or SHA-256 mismatch")
        os.replace(temporary, target)
        return target
    except (OSError, ValueError, EOFError, http.client.HTTPException) as error:
        raise RuntimeError(f"{pin.name}: preseed {target.name} ({pin.size} bytes, SHA-256 {pin.sha}) "
                           f"from {pin.url}: {error}") from error
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def unpack_pdf(archive, directory):
    directory.mkdir(mode=0o700)
    required = {"package.json", *PDFJS_HASHES}
    resource_dirs = {"cmaps", "standard_fonts", "wasm"}
    seen = set()
    total = 0
    with tarfile.open(archive, "r|gz") as package:
        for entry in package:
            parts = entry.name.split("/")
            relative = "/".join(parts[1:])
            if parts[0] != "package":
                continue
            if relative not in required:
                if len(parts) < 2 or parts[1] not in resource_dirs:
                    continue
                if len(parts) == 2 and entry.isdir():
                    continue
                if len(parts) != 3 or not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_.-]*", parts[2]):
                    raise ValueError(f"unsafe PDF.js resource: {entry.name}")
            total += entry.size
            if (relative in seen or not entry.isfile() or entry.issparse()
                    or not 0 <= entry.size <= 8 * 1024**2 or total > 32 * 1024**2 or len(seen) >= 1024):
                raise ValueError(f"invalid or duplicate PDF.js file: {entry.name}")
            seen.add(relative)
            destination = directory / relative
            destination.parent.mkdir(mode=0o700, exist_ok=True)
            with package.extractfile(entry) as source, destination.open("xb") as out:
                shutil.copyfileobj(source, out, 65536)
    if required - seen or any(not any(p.startswith(d + "/") for p in seen) for d in resource_dirs):
        raise ValueError("missing PDF.js files")


def prepare(cache, package):
    cache = cache.expanduser().absolute()
    if cache.resolve().is_relative_to(ROOT) or cache.is_symlink():
        raise ValueError("fixture cache must be a private directory outside the source")
    cache.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = cache.stat()
    if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
        raise ValueError("fixture cache must be owned by the current user and private (0700)")
    deadline = time.monotonic() + 180
    for pin in (PDF, *model_pins()):
        ensure_object(cache, pin, deadline)
    unpack_pdf(cache / (PDF.sha + ".bin"), package)


if __name__ == "__main__":
    os.umask(0o077)

    def interrupt(signum, frame):
        # Unwind the active fetch so its private temporary file is removed.
        raise InterruptedError(f"fixture acquisition interrupted by {signal.Signals(signum).name}")

    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, interrupt)
    try:
        prepare(Path(sys.argv[1]), Path(sys.argv[2]))
    except (OSError, RuntimeError, ValueError, tarfile.TarError) as error:
        sys.exit(str(error))
