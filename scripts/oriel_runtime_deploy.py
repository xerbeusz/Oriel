"""Oriel macOS deployment: independently inventory QML, verify and smoke-test.
Called by macos_bundle.py. No dependency installation or user-profile writes.
"""

from __future__ import annotations

import http.server
import json
import os
import re
import shutil
import signal
import subprocess
import tempfile
import uuid
import threading
from pathlib import Path


SMOKE_ARG = "--oriel-package-smoke-test"
SMOKE_MARKER = "ORIEL_PACKAGE_SMOKE_WEBENGINE_OK_v1"
STATIC_MODULES = {"Oriel.Browser", "Oriel.Privacy", "Oriel.Appearance"}
SYSTEM_PREFIXES = ("/System/Library/", "/usr/lib/")


def clean_env():
    # Do not let a working developer SDK, QML path or disabled sandbox mask a failure.
    return {
        k: v
        for k, v in os.environ.items()
        if not k.startswith(
            (
                "QT_",
                "QTWEBENGINE_",
                "QT6_",
                "QML_",
                "QML2_",
                "DYLD_",
                "ORIEL_TEST_",
                "ORIEL_PACKAGE_SMOKE_",
            )
        )
    }


def checked(args, *, env=None, capture=False, timeout=None):
    p = subprocess.run(
        [str(x) for x in args],
        env=env,
        text=True,
        errors="replace",
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
        timeout=timeout,
    )
    if p.returncode:
        if capture:
            print(p.stdout or "", end="")
            print(p.stderr or "", end="")
        raise RuntimeError(f"Command failed ({p.returncode}): {args[0]}")
    return p.stdout if capture else None


def inside(path, root):
    try:
        path.resolve(strict=True).relative_to(root.resolve(strict=True))
        return True
    except (OSError, ValueError, RuntimeError):
        return False


def copy_plain(source, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.is_symlink():
        dest.unlink()
    shutil.copyfile(source, dest)
    shutil.copymode(source, dest)


def declared_imports(qml_dir):
    result = set()
    for path in qml_dir.rglob("*.qml"):
        for match in re.finditer(
            r"^\s*import\s+([A-Za-z_]\w*(?:\.\w+)*)\b", path.read_text(encoding="utf-8"), re.M
        ):
            result.add(match.group(1))
    return result


def scanner_modules(qt_root, qml_dir, log_dir):
    sdk_qml = qt_root / "qml"
    scanner = next(
        (
            p
            for p in (qt_root / "libexec/qmlimportscanner", qt_root / "bin/qmlimportscanner")
            if p.is_file() and os.access(p, os.X_OK)
        ),
        None,
    )
    if scanner is None:
        raise RuntimeError("Missing qmlimportscanner in the selected Qt SDK.")
    p = subprocess.run(
        [str(scanner), "-rootPath", str(qml_dir), "-importPath", str(sdk_qml)],
        env=clean_env(),
        capture_output=True,
        text=True,
        errors="replace",
        timeout=120,
    )
    (log_dir / "qmlimportscanner.json").write_text(p.stdout, encoding="utf-8")
    (log_dir / "qmlimportscanner.stderr.log").write_text(p.stderr, encoding="utf-8")
    if p.returncode:
        raise RuntimeError(f"qmlimportscanner failed ({p.returncode}); see {log_dir}")
    records = json.loads(p.stdout)
    if not isinstance(records, list):
        raise RuntimeError("Unexpected qmlimportscanner response.")
    modules = {}
    for record in records:
        if record.get("type") != "module" or record.get("name") in STATIC_MODULES:
            continue
        name = record.get("name", "")
        source = record.get("path")
        if source:
            path = Path(source)
            if not inside(path, sdk_qml) or not (path / "qmldir").is_file():
                raise RuntimeError(f"QML module {name} has a missing or external path: {source}")
            relative = path.resolve().relative_to(sdk_qml.resolve())
            modules[relative] = name
        elif name:
            # Some scanner records describe C++-only/optional imports (e.g.
            # QtQuickControls2). Check direct app imports independently below.
            path = sdk_qml / name.replace(".", "/")
            if (path / "qmldir").is_file() and inside(path, sdk_qml):
                modules[path.resolve().relative_to(sdk_qml.resolve())] = name
            else:
                print(f"Scanner record has no on-disk qmldir: {name}")
    # QQuickStyle selects these fallback modules at runtime, not by an import.
    fallback_modules = {"QtQuick.Controls.Basic", "QtQuick.Controls.Basic.impl"}
    for name in sorted((declared_imports(qml_dir) | fallback_modules) - STATIC_MODULES):
        if name in modules.values():
            continue
        path = sdk_qml / name.replace(".", "/")
        if not (path / "qmldir").is_file() or not inside(path, sdk_qml):
            raise RuntimeError(f"Application directly imports a module not found in SDK: {name}")
        modules[path.resolve().relative_to(sdk_qml.resolve())] = name
    if not modules:
        raise RuntimeError("No QML runtime modules resolved.")
    return dict(sorted(modules.items(), key=lambda x: str(x[0])))


def module_files(sdk_qml, rel):
    source = sdk_qml / rel
    # A nested qmldir denotes a different module. Let the scanner select it,
    # rather than pulling in every unrelated Qt Quick module/SDK tool.
    for directory, dirs, names in os.walk(source, followlinks=False):
        folder = Path(directory)
        dirs[:] = sorted(
            d
            for d in dirs
            if d not in {"designer", ".git", "__pycache__"}
            and not (folder / d / "qmldir").is_file()
        )
        for name in sorted(names):
            path = folder / name
            if (
                name in {".DS_Store"}
                or name.endswith((".a", ".prl", ".dSYM"))
                or name.endswith("_debug.dylib")
            ):
                continue
            if not inside(path, sdk_qml) or not path.is_file():
                raise RuntimeError(f"Unexpected QML SDK file: {path}")
            yield path


def plugin_paths(qmldir):
    for line in qmldir.read_text(encoding="utf-8").splitlines():
        parts = line.split("#", 1)[0].split()
        optional = bool(parts and parts[0] == "optional")
        if optional:
            parts = parts[1:]
        if len(parts) >= 2 and parts[0] == "plugin":
            path = Path(parts[2]) if len(parts) >= 3 else Path(".")
            if path.is_absolute():
                raise RuntimeError(f"QML plugin has an absolute search path: {qmldir}")
            yield path / ("lib" + parts[1] + ".dylib"), optional


def stage_modules(bundle, qt_root, modules, is_macho):
    contents = bundle / "Contents"
    sdk_qml = qt_root / "qml"
    resource_qml = contents / "Resources/qml"
    plugin_root = contents / "PlugIns/qml"
    plugins = set()
    required_files = set()
    for rel in modules:
        for source in module_files(sdk_qml, rel):
            subpath = source.relative_to(sdk_qml)
            dest = resource_qml / subpath
            if is_macho(source):
                # Apple's standard bundle layout: executable code under PlugIns,
                # QML resource tree refers to it via a relative in-bundle symlink.
                real_dest = plugin_root / subpath
                copy_plain(source, real_dest)
                dest.parent.mkdir(parents=True, exist_ok=True)
                if dest.exists() or dest.is_symlink():
                    dest.unlink()
                dest.symlink_to(os.path.relpath(real_dest, dest.parent))
                plugins.add(real_dest)
            else:
                copy_plain(source, dest)
            required_files.add(dest.relative_to(bundle))
        qmldir = sdk_qml / rel / "qmldir"
        for plugin, optional in plugin_paths(qmldir):
            source = qmldir.parent / plugin
            if optional and not source.exists():
                print(f"Optional static/C++ QML plugin absent in SDK: {source}")
                continue
            if not inside(source, sdk_qml) or not is_macho(source):
                raise RuntimeError(f"Declared QML plugin missing from SDK: {source}")
            subpath = source.resolve().relative_to(sdk_qml.resolve())
            dest = resource_qml / rel / plugin
            # For an unusual ../ declaration the resolved path must still be
            # inside the bundle's QML directory.
            dest = Path(os.path.normpath(dest))
            dest.relative_to(resource_qml)
            real_dest = plugin_root / subpath
            copy_plain(source, real_dest)
            dest.parent.mkdir(parents=True, exist_ok=True)
            if dest.exists() or dest.is_symlink():
                dest.unlink()
            dest.symlink_to(os.path.relpath(real_dest, dest.parent))
            plugins.add(real_dest)
            required_files.add(dest.relative_to(bundle))
    return sorted(plugins), sorted(required_files)


def verify_modules(bundle, files, modules, is_macho):
    root = bundle / "Contents/Resources/qml"
    for rel in files:
        target = bundle / rel
        if not target.is_file() or not inside(target, bundle):
            raise RuntimeError(f"QML runtime file was not packaged: {rel}")
    for rel, name in modules.items():
        qmldir = root / rel / "qmldir"
        if not qmldir.is_file():
            raise RuntimeError(f"Missing QML module: {name}")
        for plugin, optional in plugin_paths(qmldir):
            path = qmldir.parent / plugin
            if optional and not path.exists():
                # Any optional plugin actually present in the SDK is included
                # in the independent required-files manifest checked above.
                continue
            if not inside(path, bundle) or not is_macho(path):
                raise RuntimeError(f"Missing or non-Mach-O QML plugin: {name}: {plugin}")
    # This was the exact failure which escaped the original builder.
    controls = root / "QtQuick/Controls/libqtquickcontrols2plugin.dylib"
    if not inside(controls, bundle) or not is_macho(controls):
        raise RuntimeError("QtQuick.Controls native plugin not deployed.")


def stage_platform_plugins(bundle, qt_root, is_macho):
    # These are runtime capabilities already used by the browser or exposed by
    # Qt (native windows, formats, certificates, connectivity, geolocation,
    # printing, accessibility). Preserve all SDK release plugins in these groups.
    root = qt_root / "plugins"
    dest_root = bundle / "Contents/PlugIns"
    result = []
    for category in (
        "platforms",
        "imageformats",
        "iconengines",
        "tls",
        "networkinformation",
        "position",
        "printsupport",
        "accessible",
        "platforminputcontexts",
        "styles",
    ):
        for source in sorted((root / category).glob("*.dylib")):
            if source.name.endswith("_debug.dylib"):
                continue
            if category == "platforms" and source.name != "libqcocoa.dylib":
                continue
            if not inside(source, root) or not is_macho(source):
                raise RuntimeError(f"Invalid Qt runtime plugin: {source}")
            target = dest_root / category / source.name
            copy_plain(source, target)
            result.append(target)
    if not any(path.name == "libqcocoa.dylib" for path in result):
        raise RuntimeError("Selected SDK lacks Cocoa plugin.")
    return result


def deploy(bundle, qt_root, root, logs, is_macho, arch, check_architecture):
    modules = scanner_modules(qt_root, root / "qml", logs)
    plugins, files = stage_modules(bundle, qt_root, modules, is_macho)
    platform_plugins = stage_platform_plugins(bundle, qt_root, is_macho)
    for path in [*platform_plugins, *plugins]:
        check_architecture(path, arch)
    print(f"QML: {len(modules)} modules, {len(plugins)} explicit native plugins.", flush=True)
    # Native Qt deployment still owns framework/resource/WebEngine deployment.
    # The scanner has already enumerated and staged QML, so do not ask
    # macdeployqt to recopy/rename those files; give it each binary instead.
    command = [
        qt_root / "bin/macdeployqt",
        bundle,
        f"-libpath={qt_root / 'lib'}",
        "-verbose=3",
        "-no-strip",
        "-no-codesign",
        *[f"-executable={p}" for p in [*platform_plugins, *plugins]],
    ]
    # macdeployqt may log ERROR even when exiting zero. Preserve full logs.
    error_lines = []
    with (logs / "macdeployqt.log").open("w", encoding="utf-8") as log:
        with subprocess.Popen(
            [str(x) for x in command],
            env=clean_env(),
            cwd=logs,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        ) as process:
            for line in process.stdout:
                log.write(line)
                if re.match(r"^\s*ERROR:", line, re.I):
                    error_lines.append(line.strip())
            rc = process.wait()
    if rc or error_lines:
        raise RuntimeError(
            f"macdeployqt reported failure (exit={rc}):\n"
            + "\n".join(error_lines[:20])
            + f"\nFull log: {logs / 'macdeployqt.log'}"
        )
    # Paths relative to Contents, not the SDK or the build machine.
    (bundle / "Contents/Resources/qt.conf").write_text(
        "[Paths]\nPrefix = .\nPlugins = PlugIns\nQmlImports = Resources/qml\n"
        "Libraries = Frameworks\nTranslations = Resources\n",
        encoding="utf-8",
    )
    verify_modules(bundle, files, modules, is_macho)
    for plugin in platform_plugins:
        if not inside(plugin, bundle) or not is_macho(plugin):
            raise RuntimeError(f"Runtime plugin missing after macdeployqt: {plugin}")
    (logs / "qml-manifest.json").write_text(
        json.dumps(
            {"modules": {str(k): v for k, v in modules.items()}, "files": [str(p) for p in files]},
            indent=2,
        ),
        encoding="utf-8",
    )
    return modules, files


def clean_metadata(bundle):
    # This is our freshly built local bundle only, never the existing app/SDK.
    checked(["xattr", "-cr", bundle])


def verify_links(bundle):
    for path in bundle.rglob("*"):
        if path.is_symlink():
            if os.path.isabs(os.readlink(path)) or not inside(path, bundle):
                raise RuntimeError(
                    f"External or dangling bundle symlink: {path.relative_to(bundle)}"
                )


def normalize_rpaths(bundle, binaries, rpaths):
    framework_dir = bundle / "Contents/Frameworks"
    for binary in binaries:
        original = rpaths(binary)
        # macdeployqt sometimes leaves the original SDK search path. Do not
        # allow a test to succeed by silently falling back to it. Replace it
        # with an explicit bundle-local path, or delete it if already present.
        local = "@loader_path/" + os.path.relpath(framework_dir, binary.parent)
        present = set(original)
        for old in dict.fromkeys(original):
            if old.startswith("/") and not old.startswith(SYSTEM_PREFIXES):
                if local in present:
                    checked(["install_name_tool", "-delete_rpath", old, binary])
                else:
                    checked(["install_name_tool", "-rpath", old, local, binary])
                    present.add(local)
        for value in rpaths(binary):
            if value.startswith("/") and not value.startswith(SYSTEM_PREFIXES):
                raise RuntimeError(f"Non-portable LC_RPATH remains in {binary}: {value}")
            if value.startswith("@loader_path"):
                candidate = Path(value.replace("@loader_path", str(binary.parent), 1))
                try:
                    candidate.resolve().relative_to(bundle.resolve())
                except ValueError:
                    raise RuntimeError(f"LC_RPATH escapes bundle: {binary}: {value}")
            elif value.startswith("@executable_path"):
                # Resolve according to nearest helper app, not the project SDK.
                app = next((p for p in binary.parents if p.suffix == ".app"), bundle)
                candidate = Path(value.replace("@executable_path", str(app / "Contents/MacOS"), 1))
                try:
                    candidate.resolve().relative_to(bundle.resolve())
                except ValueError:
                    raise RuntimeError(f"LC_RPATH escapes bundle: {binary}: {value}")
            elif not value.startswith(SYSTEM_PREFIXES):
                raise RuntimeError(f"Unrecognized LC_RPATH: {binary}: {value}")


class SmokePage(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/":
            content_type = "text/html; charset=utf-8"
            payload = b"<!doctype html><meta charset=utf-8><link rel=icon type=image/png href=/oriel-test-icon.png><title>Oriel Package Smoke</title><p id=oriel-probe>Oriel-renderer-ready</p>"
        elif self.path == "/watch?full=1":
            content_type = "text/html; charset=utf-8"
            payload = b"<!doctype html><meta charset=utf-8><title>Oriel Package Watch</title><p id=oriel-probe>Oriel-renderer-ready</p>"
        elif self.path == "/oriel-test.pdf":
            import base64

            content_type = "application/pdf"
            payload = base64.b64decode(
                "JVBERi0xLjQKJeLjz9MKMSAwIG9iago8PCAvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgPj4KZW5kb2JqCjIgMCBvYmoKPDwgL1R5cGUgL1BhZ2VzIC9LaWRzIFszIDAgUl0gL0NvdW50IDEgPj4KZW5kb2JqCjMgMCBvYmoKPDwgL1R5cGUgL1BhZ2UgL1BhcmVudCAyIDAgUiAvTWVkaWFCb3ggWzAgMCAzMDAgMTgwXSAvUmVzb3VyY2VzIDw8IC9Gb250IDw8IC9GMSA0IDAgUiA+PiA+PiAvQ29udGVudHMgNSAwIFIgPj4KZW5kb2JqCjQgMCBvYmoKPDwgL1R5cGUgL0ZvbnQgL1N1YnR5cGUgL1R5cGUxIC9CYXNlRm9udCAvSGVsdmV0aWNhID4+CmVuZG9iago1IDAgb2JqCjw8IC9MZW5ndGggNDcgPj4Kc3RyZWFtCkJUIC9GMSAyMCBUZiA0MCAxMjAgVGQgKE9yaWVsIFBERiBzbW9rZSkgVGogRVQKZW5kc3RyZWFtCmVuZG9iagp4cmVmCjAgNgowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMTUgMDAwMDAgbiAKMDAwMDAwMDA2NCAwMDAwMCBuIAowMDAwMDAwMTIxIDAwMDAwIG4gCjAwMDAwMDAyNDcgMDAwMDAgbiAKMDAwMDAwMDMxNyAwMDAwMCBuIAp0cmFpbGVyCjw8IC9TaXplIDYgL1Jvb3QgMSAwIFIgPj4Kc3RhcnR4cmVmCjQxMwolJUVPRgo="
            )
        elif self.path == "/oriel-test-icon.png":
            import base64

            content_type = "image/png"
            payload = base64.b64decode(
                "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAAXUlEQVR4nGPQyLj0Hxm/PpuCgmktzzCQloPEGAbScrgDBspysAMG0nIMBwxEgmQYSMvhDhjIrMgwkJaPlgOj5cBoOTBaDoyWA6PlwGg5MFoOjJYDo+XAaDkwKMoBAPy/+JeT1yuVAAAAAElFTkSuQmCC"
            )
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        if self.path == "/oriel-test.pdf":
            self.send_header("Content-Disposition", 'inline; filename="oriel-test.pdf"')
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *_):
        return


def verify_clean_launch(bundle, logs, qt_root, ui_catalogs):
    # Launch the real browser and navigate a real tab to an ephemeral loopback
    # HTTP server. No test-only Chromium flags, external network or fake UI.
    with tempfile.TemporaryDirectory(prefix="oriel-smoke-", dir=logs.parent) as temp:
        scratch = Path(temp)
        profile = scratch / "profile"
        profile.mkdir(mode=0o700)
        downloads = scratch / "downloads"
        downloads.mkdir(mode=0o700)
        env = clean_env()
        smoke_id = uuid.uuid4().hex
        env.update(
            {
                "ORIEL_PACKAGE_SMOKE_DATA_DIR": str(profile),
                "ORIEL_PACKAGE_SMOKE_ID": smoke_id,
                "QT_DEBUG_PLUGINS": "1",
                "QML_IMPORT_TRACE": "1",
                "NO_PROXY": "127.0.0.1,localhost",
                "no_proxy": "127.0.0.1,localhost",
            }
        )
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), SmokePage) as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                url = f"http://127.0.0.1:{server.server_port}/"
                command = [
                    str(bundle / "Contents/MacOS/oriel-browser"),
                    SMOKE_ARG,
                    url,
                    str(downloads),
                ]
                with (logs / "launch-smoke.log").open("w", encoding="utf-8") as log:
                    with subprocess.Popen(
                        command,
                        env=env,
                        cwd=scratch,
                        stdout=log,
                        stderr=subprocess.STDOUT,
                        start_new_session=True,
                    ) as process:
                        try:
                            rc = process.wait(timeout=120)
                        except (subprocess.TimeoutExpired, KeyboardInterrupt) as e:
                            # Kill only this explicitly isolated process group.
                            try:
                                os.killpg(process.pid, signal.SIGTERM)
                                process.wait(timeout=5)
                            except subprocess.TimeoutExpired:
                                os.killpg(process.pid, signal.SIGKILL)
                                process.wait()
                            except ProcessLookupError:
                                process.wait()
                            raise RuntimeError(
                                f"Smoke test interrupted; see {logs / 'launch-smoke.log'}"
                            ) from e
            finally:
                server.shutdown()
                thread.join(timeout=5)
        output = (logs / "launch-smoke.log").read_text(encoding="utf-8", errors="replace")
        if rc != 0 or SMOKE_MARKER not in output or "ORIEL_PACKAGE_SMOKE_FAILED" in output:
            raise RuntimeError(
                f"Actual GUI/WebEngine launch failed (exit={rc}); see {logs / 'launch-smoke.log'}"
            )
        if any(
            marker not in output
            for marker in (
                "ORIEL_PDF_INLINE_SMOKE_OK_v1",
                "ORIEL_STUDIO_REPLICA_SMOKE_OK_v1",
                "ORIEL_INDEPENDENT_APPEARANCE_SMOKE_OK_v1",
            )
        ):
            raise RuntimeError(
                f"Missing PDF, replica or independent-appearance regression evidence; see {logs / 'launch-smoke.log'}"
            )
        if str(qt_root.resolve()) in output:
            raise RuntimeError(
                f"External Qt SDK path appeared in the clean-launch trace; see {logs / 'launch-smoke.log'}"
            )
        if (
            "QQmlApplicationEngine failed to load component" in output
            or 'module "QtQuick.Controls" plugin' in output
        ):
            raise RuntimeError(f"QML startup error; see {logs / 'launch-smoke.log'}")
        # Check the real embedded translator and the presentation-only error/tab
        # adapter against the source catalog. Preserve the existing smoke gates.
        locales = re.findall(r"ORIEL_UI_LOCALE=([A-Za-z0-9-]+)", output)
        reports = re.findall(r"ORIEL_UI_LOCALE_SMOKE=(\{[^\n]*\})", output)
        if len(locales) != 1 or len(reports) != 1:
            raise RuntimeError(f"Missing or ambiguous UI localization smoke markers; see {logs}")
        catalog = ui_catalogs.get(locales[0])
        if catalog is None:
            raise RuntimeError(f"Unsupported UI localization selected: {locales[0]}")
        expected = {
            "settings": catalog["Ustawienia"],
            "error": catalog["Nie znaleziono karty."],
            "tab": catalog["Nowa karta"],
            "websiteTitle": "Nowa karta",
        }
        if json.loads(reports[0]) != expected:
            raise RuntimeError(
                f"Localized QML text or website title preservation failed; see {logs}"
            )
        if not any(profile.iterdir()):
            raise RuntimeError("Smoke profile was not initialized in the isolated directory.")
    print(
        "PASS: isolated GUI startup, profile initialization and Chromium JS round-trip.", flush=True
    )


def atomic_copy(source, destination):
    fd, tmp = tempfile.mkstemp(prefix=".oriel-publish-", dir=destination.parent)
    os.close(fd)
    try:
        shutil.copyfile(source, tmp)
        os.replace(tmp, destination)
    finally:
        Path(tmp).unlink(missing_ok=True)
