"""QML staging regressions using temporary files; no native Qt runtime is executed."""

import json
import os
from pathlib import Path
import stat
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

from macos_bundle import is_macho
import oriel_runtime_deploy as runtime


class QmlStagingTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.qt_root = self.root / "sdk"
        self.bundle = self.root / "Oriel Browser.app"
        self.relative_module = Path("Example/Controls")
        self.module = self.qt_root / "qml" / self.relative_module
        self.module.mkdir(parents=True)
        self.modules = {self.relative_module: "Example.Controls"}
        self.resources = self.bundle / "Contents/Resources/qml"
        self.plugins = self.bundle / "Contents/PlugIns/qml"
        self.plugin_bytes = bytes.fromhex("cffaedfe") + b"synthetic staging fixture"

    def declare(self, plugin):
        (self.module / "qmldir").write_text(
            "module Example.Controls\n" + plugin + "\n", encoding="utf-8"
        )

    def write_plugin(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(self.plugin_bytes)
        path.chmod(0o755)

    def stage(self):
        return runtime.stage_modules(self.bundle, self.qt_root, self.modules, is_macho)

    def assert_plugin(self, relative_path):
        binary = self.plugins / relative_path
        link = self.resources / relative_path
        self.assertFalse(binary.is_symlink())
        self.assertEqual(binary.read_bytes(), self.plugin_bytes)
        self.assertEqual(stat.S_IMODE(binary.stat().st_mode), 0o755)
        self.assertTrue(link.is_symlink())
        self.assertFalse(os.path.isabs(os.readlink(link)))
        self.assertEqual(link.resolve(), binary.resolve())

    def test_module_resources_and_required_plugin(self):
        self.declare("plugin fixture")
        relative_plugin = self.relative_module / "libfixture.dylib"
        self.write_plugin(self.qt_root / "qml" / relative_plugin)
        (self.module / "Widget.qml").write_text("import QtQuick\nItem {}\n", encoding="utf-8")

        plugins, files = self.stage()

        self.assertEqual(plugins, [self.plugins / relative_plugin])
        self.assertEqual(
            files,
            sorted(
                Path("Contents/Resources/qml") / self.relative_module / name
                for name in ("Widget.qml", "libfixture.dylib", "qmldir")
            ),
        )
        self.assert_plugin(relative_plugin)
        for name in ("Widget.qml", "qmldir"):
            copied = self.resources / self.relative_module / name
            self.assertFalse(copied.is_symlink())
            self.assertEqual(copied.read_bytes(), (self.module / name).read_bytes())

    def test_optional_missing_plugin_is_not_required(self):
        self.declare("optional plugin missing")

        plugins, files = self.stage()

        self.assertEqual(plugins, [])
        self.assertEqual(
            files, [Path("Contents/Resources/qml") / self.relative_module / "qmldir"]
        )
        self.assertFalse((self.resources / self.relative_module / "libmissing.dylib").exists())

    def test_optional_present_plugin_is_staged(self):
        self.declare("optional plugin fixture")
        relative_plugin = self.relative_module / "libfixture.dylib"
        self.write_plugin(self.qt_root / "qml" / relative_plugin)

        plugins, files = self.stage()

        self.assertEqual(plugins, [self.plugins / relative_plugin])
        self.assertIn(Path("Contents/Resources/qml") / relative_plugin, files)
        self.assert_plugin(relative_plugin)

    def test_parent_plugin_stays_inside_qml_tree(self):
        self.declare("plugin shared ..")
        relative_plugin = Path("Example/libshared.dylib")
        self.write_plugin(self.qt_root / "qml" / relative_plugin)

        plugins, files = self.stage()

        self.assertEqual(plugins, [self.plugins / relative_plugin])
        self.assertEqual(
            files,
            sorted(
                [
                    Path("Contents/Resources/qml") / self.relative_module / "qmldir",
                    Path("Contents/Resources/qml") / relative_plugin,
                ]
            ),
        )
        self.assert_plugin(relative_plugin)

    def test_plugin_outside_sdk_qml_tree_is_rejected(self):
        self.declare("plugin outside ../../..")
        outside = self.qt_root / "liboutside.dylib"
        self.write_plugin(outside)

        with self.assertRaisesRegex(RuntimeError, "Declared QML plugin missing from SDK"):
            self.stage()

        self.assertEqual(outside.read_bytes(), self.plugin_bytes)
        self.assertFalse(self.plugins.exists())

    def test_missing_required_plugin_is_rejected(self):
        self.declare("plugin missing")

        with self.assertRaisesRegex(RuntimeError, "Declared QML plugin missing from SDK"):
            self.stage()

        self.assertFalse(self.plugins.exists())

    def test_existing_links_are_replaced_without_changing_external_targets(self):
        self.declare("plugin fixture")
        relative_plugin = self.relative_module / "libfixture.dylib"
        self.write_plugin(self.qt_root / "qml" / relative_plugin)
        outside = self.root / "outside.dylib"
        outside.write_bytes(b"outside remains untouched")
        binary = self.plugins / relative_plugin
        binary.parent.mkdir(parents=True)
        binary.symlink_to(outside)
        link = self.resources / relative_plugin
        link.parent.mkdir(parents=True)
        link.symlink_to(self.root / "missing.dylib")

        self.stage()

        self.assert_plugin(relative_plugin)
        self.assertEqual(outside.read_bytes(), b"outside remains untouched")
        self.assertFalse((self.root / "missing.dylib").exists())

    def test_repeated_staging_preserves_manifest_and_relative_links(self):
        self.declare("plugin fixture")
        relative_plugin = self.relative_module / "libfixture.dylib"
        self.write_plugin(self.qt_root / "qml" / relative_plugin)

        first_manifest = self.stage()
        first_link = os.readlink(self.resources / relative_plugin)
        second_manifest = self.stage()

        self.assertEqual(second_manifest, first_manifest)
        self.assertEqual(os.readlink(self.resources / relative_plugin), first_link)
        self.assert_plugin(relative_plugin)


    def test_scanner_recognizes_native_oriel_extensions_without_sdk_qmldir(self):
        qml = self.root / "app"
        qml.mkdir()
        (qml / "BrowserProfile.qml").write_bytes(
            (Path(__file__).resolve().parents[1] / "qml/BrowserProfile.qml").read_bytes()
        )
        for name in ("QtQuick", "QtWebEngine", "QtQuick.Controls.Basic",
                     "QtQuick.Controls.Basic.impl"):
            directory = self.qt_root / "qml" / name.replace(".", "/")
            directory.mkdir(parents=True, exist_ok=True)
            (directory / "qmldir").write_text(f"module {name}\n", encoding="utf-8")
        scanner = self.qt_root / "libexec/qmlimportscanner"
        scanner.parent.mkdir(parents=True)
        scanner.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        scanner.chmod(0o755)
        log = self.root / "logs"
        log.mkdir()
        records = [{"type": "module", "name": name} for name in
                   ("QtQuick", "QtWebEngine", "QtQuickControls2", "Oriel.Extensions")]
        response = SimpleNamespace(returncode=0, stdout=json.dumps(records), stderr="")
        with mock.patch.object(runtime.subprocess, "run", return_value=response):
            modules = runtime.scanner_modules(self.qt_root, qml, log)
            self.assertEqual(set(modules.values()), {
                "QtQuick", "QtWebEngine", "QtQuick.Controls.Basic",
                "QtQuick.Controls.Basic.impl"
            })
            (qml / "Unknown.qml").write_text(
                "import Oriel.Unknown 1.0\nQtObject {}\n", encoding="utf-8"
            )
            with self.assertRaisesRegex(RuntimeError, "Oriel.Unknown"):
                runtime.scanner_modules(self.qt_root, qml, log)


if __name__ == "__main__":
    unittest.main()
