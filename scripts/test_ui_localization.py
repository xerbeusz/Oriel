"""Independent catalog and packaging regression tests; no Qt SDK needed."""

import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import ui_localization as loc


class LocalizationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "qml/i18n").mkdir(parents=True)
        (self.root / "qml/Main.qml").write_text('Text { text: qsTranslate("OrielUI", "Witaj %1") }')
        self.catalog("pl", {"Witaj %1": "Witaj %1"})
        self.catalog("en", {"Witaj %1": "Hello %1"})
        self.catalog("nl", {"Witaj %1": "Hallo %1"})

    def catalog(self, language, content):
        (self.root / "qml/i18n" / (language + ".json")).write_text(json.dumps(content))

    def test_complete_catalogs(self):
        self.assertEqual(loc.validate(self.root), ["en", "nl", "pl"])

    def test_incomplete_catalog_not_advertised(self):
        self.catalog("de", {"Other": "Anderes"})
        with self.assertRaisesRegex(ValueError, "Incomplete catalog"):
            loc.validate(self.root)

    def test_placeholder_integrity(self):
        self.catalog("nl", {"Witaj %1": "Hallo"})
        with self.assertRaisesRegex(ValueError, "Placeholder mismatch"):
            loc.validate(self.root)

    def test_new_untranslated_source_rejected(self):
        with (self.root / "qml/Main.qml").open("a") as f:
            f.write('\nText { text: qsTranslate("OrielUI", "Brak tekstu") }')
        with self.assertRaisesRegex(ValueError, "Unregistered UI source"):
            loc.validate(self.root)

    def test_duplicate_keys_rejected(self):
        path = self.root / "qml/i18n/nl.json"
        path.write_text('{"Witaj %1":"Hallo %1","Witaj %1":"Hoi %1"}')
        with self.assertRaisesRegex(ValueError, "Duplicate catalog key"):
            loc.validate(self.root)

    def test_excluded_language(self):
        for tag in ("he", "iw", "he-IL"):
            self.catalog(tag, {"Witaj %1": "Test %1"})
            with self.assertRaisesRegex(ValueError, "Unsupported catalog filename"):
                loc.validate(self.root)
            (self.root / "qml/i18n" / (tag + ".json")).unlink()

    def test_plist_matches_actual_catalogs(self):
        info = {"CFBundleIdentifier": "io.oriel.browser.rust", "CFBundleLocalizations": ["de"]}
        loc.configure_info(info, loc.validate(self.root))
        self.assertEqual(info["CFBundleLocalizations"], ["en", "nl", "pl"])
        self.assertEqual(info["CFBundleDevelopmentRegion"], "en")
        self.assertEqual(info["CFBundleIdentifier"], "io.oriel.browser.rust")

    def test_native_qt_catalog_scope(self):
        sdk = self.root / "sdk"
        translations = sdk / "translations"
        translations.mkdir(parents=True)
        for filename in (
            "qtbase_nl.qm",
            "qtbase_pl.qm",
            "qtdeclarative_pl.qm",
            "qtbase_he.qm",
            "qtbase_nl_NL.qm",
            "qtbase_nlc.qm",
        ):
            (translations / filename).write_bytes(b"fixture")
        resources = self.root / "Resources"
        resources.mkdir()
        loc.stage_qt_catalogs(sdk, resources, ["en", "nl", "pl"])
        self.assertEqual(
            {p.name for p in (resources / "OrielQtTranslations").iterdir()},
            {"qtbase_nl.qm", "qtbase_pl.qm", "qtdeclarative_pl.qm", "qtbase_nl_NL.qm"},
        )

    def test_qt_catalog_base_is_staged_once_across_aliases(self):
        sdk = self.root / "sdk"
        translations = sdk / "translations"
        translations.mkdir(parents=True)
        (translations / "qtbase_es.qm").write_bytes(b"fixture-a")
        (translations / "qtbase_es_ES.qm").write_bytes(b"fixture-b")
        (translations / "qtwebengine_es.qm").write_bytes(b"fixture-c")
        resources = self.root / "Resources"
        resources.mkdir()
        with mock.patch.object(loc.shutil, "copy2", wraps=loc.shutil.copy2) as copy:
            loc.stage_qt_catalogs(sdk, resources, ["es", "es-419", "es-ES", "es-MX", "es-US"])
            self.assertEqual(copy.call_count, 3)
        actual = {p.name: p.read_bytes() for p in (resources / "OrielQtTranslations").iterdir()}
        self.assertEqual(
            actual,
            {
                "qtbase_es.qm": b"fixture-a",
                "qtbase_es_ES.qm": b"fixture-b",
                "qtwebengine_es.qm": b"fixture-c",
            },
        )

    def test_actual_project_catalogs(self):
        root = Path(__file__).resolve().parent.parent
        self.assertIn("en", loc.validate(root))
        self.assertIn("pl", loc.validate(root))
        en = loc.load_catalog(root / "qml/i18n/en.json")
        self.assertEqual(en["Nieprawidłowe hasło główne."], "Incorrect master password.")
        self.assertEqual(
            en["Adres HTTP — połączenie nie jest szyfrowane."],
            "HTTP address — the connection is not encrypted.",
        )


if __name__ == "__main__":
    unittest.main()
