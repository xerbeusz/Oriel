"""Optional real Chromium test; run with Python Playwright and a Chromium executable.

No external website is used. The HTTPS origin is a loopback fixture; all requests
are fulfilled or aborted by the test context. Native Qt/QML is not tested here.
Run: python3 scripts/password_agent_browser_test.py
Set ORIEL_TEST_CHROMIUM to the Chromium/Chrome executable if necessary.
"""

import json
import os
import re
import shutil
import unittest
from pathlib import Path
from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
ORIGIN = "https://127.0.0.1:18443"
USER = "fixture@example.invalid"
PASSWORD = "fixture-only-test-password"


def load_source(name):
    source = (ROOT / "qml" / name).read_text(encoding="utf-8")
    return json.loads(re.search(r"^var source = (.+)$", source, re.M).group(1))


AGENT = load_source("PasswordAgent.js").replace(
    "/* ORIEL_LOGIN_MODEL */", load_source("FathomLoginModel.js")
)


class BrowserTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.playwright = sync_playwright().start()
        cls.addClassCleanup(cls.playwright.stop)
        executable = (
            os.environ.get("ORIEL_TEST_CHROMIUM")
            or shutil.which("chromium")
            or shutil.which("google-chrome")
        )
        cls.browser = cls.playwright.chromium.launch(executable_path=executable, headless=True)
        cls.addClassCleanup(cls.browser.close)

    def setUp(self):
        self.context = self.browser.new_context()
        self.addCleanup(self.context.close)
        self.page = self.context.new_page()

    def load(self, html):
        def route(request):
            if request.request.url.startswith(ORIGIN + "/"):
                request.fulfill(
                    status=200,
                    content_type="text/html",
                    body="<!doctype html><meta charset=utf-8>" + html,
                )
            else:
                request.abort()

        self.context.route("**/*", route)
        self.page.goto(ORIGIN + "/")
        self.session = self.context.new_cdp_session(self.page)
        frame = self.session.send("Page.getFrameTree")["frameTree"]["frame"]["id"]
        self.world = self.session.send(
            "Page.createIsolatedWorld", {"frameId": frame, "worldName": "oriel-test"}
        )["executionContextId"]
        self.evaluate(AGENT)

    def evaluate(self, expression):
        result = self.session.send(
            "Runtime.evaluate",
            {"expression": expression, "contextId": self.world, "returnByValue": True},
        )
        if "exceptionDetails" in result:
            self.fail(str(result["exceptionDetails"]))
        return result["result"].get("value")

    def scan(self, capture=True, fill=True, monitor=False):
        args = ",".join(json.dumps(x) for x in ("test-token", ORIGIN, capture, fill, monitor))
        return self.evaluate(f"globalThis.__orielPasswordAgent?.scan({args})")

    def login(self):
        self.page.locator("#u").fill(USER)
        self.page.locator("#p").fill(PASSWORD)
        self.page.locator("#go").click()

    def candidate(self, result):
        self.assertIsNotNone(result["candidate"])
        self.assertEqual(result["candidate"]["username"], USER)
        self.assertEqual(result["candidate"]["password"], PASSWORD)
        self.assertEqual(result["candidate"]["origin"], ORIGIN)

    def form(self, attrs="method=post", handler="event.preventDefault();this.remove()"):
        return f'<form {attrs} onsubmit="{handler}"><input id=u name=username autocomplete=username><input id=p name=password type=password autocomplete=current-password><button id=go>Sign in</button></form>'

    def test_post_and_isolated_world(self):
        self.load(self.form())
        self.assertIsNone(self.page.evaluate("globalThis.__orielPasswordAgent"))
        self.assertEqual(self.scan()["login"]["kind"], "password")
        self.login()
        result = self.scan()
        self.candidate(result)
        self.assertEqual(result["state"], "gone")

    def test_cancelled_spa_capture_not_autofill(self):
        self.load(self.form(""))
        self.assertIsNone(self.scan()["login"])
        self.login()
        self.candidate(self.scan())

    def test_explicit_get_rejected(self):
        self.load(self.form("method=get"))
        self.assertIsNone(self.scan()["login"])
        self.login()
        self.assertIsNone(self.scan()["candidate"])

    def test_cross_origin_rejected(self):
        self.load(self.form("method=post action=https://foreign-fixture.invalid/"))
        self.assertIsNone(self.scan()["login"])
        self.login()
        self.assertIsNone(self.scan()["candidate"])

    def test_open_shadow_root(self):
        self.load("""<div id=host></div><script>
        const root=document.querySelector('#host').attachShadow({mode:'open'});
        root.innerHTML='<form method=post><input id=u autocomplete=username><input id=p type=password><button id=go>Sign in</button></form>';
        root.querySelector('form').onsubmit=e=>e.preventDefault();
        </script>""")
        self.scan()
        self.login()
        result = self.scan()
        self.candidate(result)
        self.assertEqual(result["state"], "login")
        self.page.evaluate(
            "document.querySelector('#host').shadowRoot.querySelector('form').remove()"
        )
        self.assertEqual(self.scan(monitor=True)["state"], "gone")

    def test_same_document_two_step(self):
        self.load("""<div role=form id=flow><input id=u autocomplete=username><button id=next>Continue</button></div><script>
        document.querySelector('#next').onclick=()=>document.querySelector('#flow').innerHTML='<input id=p type=password autocomplete=current-password><button id=go>Sign in</button>';
        </script>""")
        self.scan()
        self.page.locator("#u").fill(USER)
        self.page.locator("#next").click()
        self.page.locator("#p").fill(PASSWORD)
        self.page.locator("#go").click()
        self.candidate(self.scan())

    def test_scripted_values_and_click_rejected(self):
        self.load(self.form())
        self.scan()
        self.page.evaluate(
            "document.querySelector('#u').value='fixture@example.invalid';document.querySelector('#p').value='synthetic';document.querySelector('#go').click()"
        )
        self.assertIsNone(self.scan()["candidate"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
