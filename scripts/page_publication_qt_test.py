"""Run Main's production publication handlers with real Sidebar, TabStrip and Qt models.

The backend and page surfaces are lightweight doubles. No WebEngine or native
Rust bridge is loaded here. FullAppAuthSmoke exercises the production bridge.
"""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from xml.etree import ElementTree as ET

import PySide6

from PySide6.QtCore import QObject, QUrl, QTranslator
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlApplicationEngine, QQmlExpression, qmlContext
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QSignalSpy, QTest

SCRIPTS = Path(__file__).resolve().parent
MAIN = (SCRIPTS.parent / "qml/Main.qml").read_text()


def section(first, after):
    start = MAIN.index(first)
    return MAIN[start:MAIN.index(after, start)]


def harness():
    fixture = (SCRIPTS / "fixtures/PagePublicationHarness.qml.in").read_text()
    for marker, start, end in [
        ("TITLE", "    title: activeTab.title", "\n"),
        ("ACTIVE", "    readonly property var activeTab:", "    readonly property var activeWebView:"),
        ("VISIBLE", "    readonly property var visibleTabSnapshot:", "    function moveTab("),
        ("ADDRESS", "    function isHome(", "    function isBookmarked("),
        ("PROFILES", "    function profileKey(", "    function cleanPrivateProfiles("),
        ("HANDLERS", "    function applyPublication(", "    // The closing row"),
        ("STRIP", "    function syncTabList(", "    readonly property var visibleTabSnapshot:"),
    ]:
        fixture = fixture.replace("// PRODUCTION_" + marker, section(start, end))
    return fixture


def descendants(item):
    yield item
    for child in item.childItems():
        yield from descendants(child)


class Presentation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QGuiApplication.instance() or QGuiApplication([])
        with tempfile.TemporaryDirectory() as tmp:
            ts = ET.Element("TS", version="2.1", language="en")
            context = ET.SubElement(ts, "context")
            ET.SubElement(context, "name").text = "OrielUI"
            catalog = json.loads((SCRIPTS.parent / "qml/i18n/en.json").read_text())
            for key in ["Ładowanie…", "Nowa karta"]:
                message = ET.SubElement(context, "message")
                ET.SubElement(message, "source").text = key
                ET.SubElement(message, "translation").text = catalog[key]
            source, compiled = Path(tmp) / "labels.ts", Path(tmp) / "labels.qm"
            ET.ElementTree(ts).write(source, encoding="utf-8")
            subprocess.run([Path(PySide6.__file__).parent / "lrelease", "-silent", source, "-qm", compiled], check=True)
            cls.translator = QTranslator(cls.app)
            if not cls.translator.load(str(compiled)):
                raise RuntimeError("Could not load translated tab labels")
        cls.app.installTranslator(cls.translator)
        cls.addClassCleanup(cls.app.removeTranslator, cls.translator)

    def js(self, code):
        expr = QQmlExpression(qmlContext(self.window), self.window, code)
        result, _ = expr.evaluate()
        self.assertFalse(expr.hasError(), expr.error().toString())
        return result

    def send(self, patch):
        self.window.setProperty("patch", json.dumps(patch))
        self.js("applyPublication()")
        self.assertEqual(self.window.property("error"), "")

    def exercise(self, count):
        engine = QQmlApplicationEngine()
        engine.loadData(harness().encode(), QUrl.fromLocalFile(str(SCRIPTS / "page_publication_test.qml")))
        self.assertTrue(engine.rootObjects())
        self.window = engine.rootObjects()[0]
        window = self.window
        records = [dict(id=f"t{i}", title=f"Tab {i}", url="https://initial.test/", loading=False,
                        private=False, pinned=i == 1, navigation_seq=3, profile_id="p", container_id="default",
                        space_id="hidden" if i == count - 1 else "s") for i in range(count)]
        state = dict(active_id="t1", active_profile="p", active_space="s", route="browser",
                     mode="single", panes=["t1"], profiles=[], spaces=[], settings={}, revision=10, tabs=records)
        window.setProperty("complete", json.dumps(state))
        self.js("applyPublication()")
        self.assertEqual(window.property("error"), "")
        model = window.findChild(QObject, "rows")
        self.assertEqual(model.rowCount(), count - 1)
        # Close a normal row before the pinned active tab and observe its real exit animation.
        state["tabs"].pop(0)
        state["revision"] += 1
        window.setProperty("complete", json.dumps(state))
        self.js("applyPublication(); capture()")
        self.assertTrue(self.js('tabModel.get(0).closingTab && tabBarActiveIndex === 1'))
        changes = [QSignalSpy(getattr(model, signal)) for signal in ("rowsInserted", "rowsRemoved", "rowsMoved", "modelReset")]
        roles = QSignalSpy(model.dataChanged)
        root_changes = QSignalSpy(window.stateChanged)
        writes = window.property("surfaceWrites")
        layouts = window.property("layouts")
        full_reads = window.property("fullReads")
        strip = next(i for i in descendants(window.contentItem()) if i.property("currentOrderSignature") is not None)
        repeater = next(i for i in descendants(strip) if hasattr(i, "itemAt") and i.property("count") == count - 1)
        delegates = [QSignalSpy(repeater.itemAdded), QSignalSpy(repeater.itemRemoved)]
        pinned = next(i for i in descendants(window.contentItem()) if i.property("glyph") == "star" and i.property("text") == "Tab 1")
        old_own_writes = self.js('tabViews.t1.writes')
        def patch(revision, tab=None):
            data = dict(baseRevision=revision-1, revision=revision, activeProfile="p")
            if tab:
                data["tab"] = tab
            self.send(data)

        metadata = dict(id="t1", title="Ładowanie…", url="https://next.test/", loading=True)
        patch(12, metadata)
        self.assertEqual(pinned.property("text"), "Loading…")
        self.assertEqual(window.title(), "Loading… — Oriel Browser")
        self.assertEqual(window.property("address"), metadata["url"])
        self.assertTrue(self.js('tabModel.get(1).tabTitle === "Loading…" && tabModel.get(1).loadingTab && activeTab.loading'))
        self.assertEqual(roles.count(), 3)
        patch(13, dict(metadata, title="Nowa karta", url="oriel://newtab", loading=False))
        self.assertEqual(pinned.property("text"), "New tab")
        self.assertEqual(window.title(), "Oriel Browser")
        self.assertEqual(window.property("address"), "")
        self.assertEqual(roles.count(), 6)
        for i in range(roles.count()):
            first, last, changed_roles = roles.at(i)
            self.assertEqual((first.row(), last.row(), len(changed_roles)), (1, 1, 1))
        hidden = f"t{count-1}"
        patch(14, dict(metadata, id=hidden))
        patch(15)
        self.assertTrue(self.js('entryState === state && entryTabs === state.tabs && entryVisible === visibleTabs() && state.revision === 15'))
        self.assertEqual(self.js("tabViews.t1.writes"), old_own_writes + 2)
        self.assertEqual(window.property("surfaceWrites"), writes + 3)
        self.assertEqual(window.property("fullReads"), full_reads)
        self.assertEqual(window.property("layouts"), layouts)
        self.assertEqual(roles.count(), 6)
        self.assertEqual(root_changes.count(), 0)
        self.assertEqual([s.count() for s in changes + delegates], [0] * 6)
        self.assertTrue(self.js('tabModel.get(0).closingTab && tabBarActiveIndex === 1'))
        QTest.qWait(900)
        self.assertTrue(self.js('tabBarActiveIndex === 0 && tabModel.get(0).tabId === "t1"'))
        self.assertEqual(model.rowCount(), count - 2)

        # A gap followed by another publication queues one real Qt.callLater.
        # The complete property advances after scheduling, before event delivery.
        self.send(dict(baseRevision=20, revision=21, activeProfile="p"))
        self.send(dict(baseRevision=21, revision=22, activeProfile="p"))
        state["revision"] = 22
        state["tabs"][0]["title"] = "At execution"
        window.setProperty("complete", json.dumps(state))
        self.assertEqual(window.property("fullReads"), full_reads)
        QTest.qWait(20)
        self.assertEqual(window.property("fullReads"), full_reads + 1)
        self.assertTrue(self.js('state.revision === 22 && activeTab.title === "At execution"'))
        self.assertTrue(self.js('tabModel.get(0).tabTitle === "At execution"'))
        window.close()

    def test_fifty_tabs(self):
        self.exercise(50)

    def test_one_hundred_sixty_tabs(self):
        self.exercise(160)


if __name__ == "__main__":
    unittest.main()
