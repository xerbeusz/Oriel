"""Native Qt coverage for password capture requiring explicit account identity.

Uses the HTTPS fixture and production QML/UserWorld agent from the main auth
test. The six default cases use a classification stub for the vault. No
installed profile is opened. The inherited broader auth suite does not run.

Optional encrypted-persistence test: build scripts/auth_backend_probe (see its
README) and set ORIEL_AUTH_BACKEND_PROBE to that binary, then run separately:
python3 scripts/password_identity_qt_test.py RealVaultIdentityTests.test_native_identity_persists_encrypted_and_survives_restart
Headless Qt requires QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software.
"""

import unittest

from PySide6.QtCore import QPointF, Qt
from PySide6.QtQuick import QQuickItem
from PySide6.QtTest import QTest

from password_offer_qt_test import NativeOfferTests, NEW_PASSWORD, PASSWORD, USER
from password_vault_qt_test import RealVaultQtTests, MASTER, CONTAINER


class IdentityOfferTests(NativeOfferTests):
    def native_item(self, name):
        item = self.offer.findChild(QQuickItem, name)
        self.assertIsNotNone(item, "Production native control exists: " + name)
        return item

    def click_native(self, item):
        # Polish the newly opened popup before reading its native geometry.
        self.window.grabWindow()
        point = item.mapToScene(QPointF(item.width() / 2, item.height() / 2))
        QTest.mouseClick(self.window, Qt.MouseButton.LeftButton,
                         Qt.KeyboardModifier.NoModifier, point.toPoint())
        QTest.qWait(25)

    def enter_identity(self, username=USER):
        field = self.native_item("orielLoginIdentityInput")
        self.assertTrue(field.isVisible())
        self.click_native(field)
        for character in username:
            QTest.keyClick(self.window, Qt.Key(ord(character.upper())),
                           Qt.KeyboardModifier.NoModifier)
        self.assertEqual(field.property("text"), username)
        return field

    def submit_unresolved(self, kind="password"):
        if kind == "reset":
            self.load("/new-password?mode=reset")
            self.evaluate("document.querySelector('#u').remove()")
            self.type("#p", NEW_PASSWORD)
            self.type("#confirm", NEW_PASSWORD)
            password = NEW_PASSWORD
        elif kind == "ambiguous":
            self.load("/login")
            self.evaluate("""(()=>{
                const first=document.querySelector('#u');
                first.value='pagefirstaccount';
                const second=first.cloneNode();
                second.id='other'; second.name='other'; second.value='pagesecondaccount';
                first.after(second);
            })()""")
            self.type("#p", PASSWORD)
            password = PASSWORD
        else:
            self.load("/password")
            self.type("#p", PASSWORD)
            password = PASSWORD
        previous = len(self.server.submissions)
        self.click("#go")
        self.wait(lambda: len(self.server.submissions) > previous
                  and "/done" in str(self.window.property("pageUrl"))
                  and not self.window.property("pageLoading"), "Actual password POST completes")
        self.assertEqual(self.server.submissions[-1]["password"], [password])
        self.expect_offer("identity")
        self.assertEqual(self.driver.calls, [], "No guessed account is inspected or saved")
        self.assertEqual(self.native_item("orielLoginIdentityInput").property("text"), "")
        self.assertFalse(self.native_item("orielConfirmLoginIdentity").isEnabled())
        return password

    def confirm_and_save(self, password):
        field = self.enter_identity()
        self.click_native(self.native_item("orielConfirmLoginIdentity"))
        self.expect_offer()
        self.assertEqual(field.property("text"), "", "Native entry is cleared after confirmation")
        self.assertEqual([operation for operation, _ in self.driver.calls], ["frame_login_inspect"])
        record = self.driver.calls[0][1]["record"]
        self.assertEqual(record, {
            "origin": self.origin, "container_id": "fixture-container",
            "username": USER, "password": password
        })
        self.assertEqual(self.save_offer()["record"], record)

    def test_password_only_capture_requires_native_identity_and_separate_save(self):
        self.confirm_and_save(self.submit_unresolved())

    def test_ambiguous_live_usernames_require_native_identity(self):
        self.confirm_and_save(self.submit_unresolved("ambiguous"))

    def test_password_reset_without_username_supports_native_identity(self):
        self.confirm_and_save(self.submit_unresolved("reset"))

    def test_cancel_clears_native_identity_and_password_without_vault_call(self):
        self.submit_unresolved()
        field = self.enter_identity()
        retained = self.offer.property("candidate")
        QTest.keyClick(self.window, Qt.Key.Key_Escape)
        self.wait(lambda: not self.popup_visible(), "Escape dismisses native offer")
        self.assertEqual(field.property("text"), "")
        self.assertEqual(retained.property("password").toString(), "")
        self.assertEqual(self.driver.calls, [])

    def test_private_context_change_clears_unresolved_identity(self):
        self.submit_unresolved()
        field = self.enter_identity()
        retained = self.offer.property("candidate")
        self.window.setPrivate(True)
        self.wait(lambda: not self.popup_visible(), "Private context invalidates pending offer")
        self.assertEqual(field.property("text"), "")
        self.assertEqual(retained.property("password").toString(), "")
        self.assertEqual(self.driver.calls, [])

    def test_expired_capture_cannot_be_confirmed_in_native_prompt(self):
        self.submit_unresolved()
        field = self.enter_identity()
        retained = self.offer.property("candidate")
        retained.setProperty("expires", 0)
        self.click_native(self.native_item("orielConfirmLoginIdentity"))
        self.wait(lambda: not self.popup_visible(), "Expired offer is dismissed")
        self.assertEqual(field.property("text"), "")
        self.assertEqual(retained.property("password").toString(), "")
        self.assertEqual(self.driver.calls, [])


class RealVaultIdentityTests(RealVaultQtTests):
    def test_native_identity_persists_encrypted_and_survives_restart(self):
        case = self.fixture
        case.load("/password")
        case.type("#p", PASSWORD)
        previous = len(case.server.submissions)
        case.click("#go")
        case.wait(lambda: len(case.server.submissions) > previous
                  and str(case.window.property("pageUrl")).endswith("/done")
                  and not case.window.property("pageLoading"), "Actual password-only POST completes")
        case.expect_offer("identity")
        self.assertEqual(case.driver.calls, [], "No account is inspected before native identity")
        self.assertEqual(self.call("list")["result"]["records"], [])
        self.assertNotIn("certificate-error", case.driver.events)

        field = case.offer.findChild(QQuickItem, "orielLoginIdentityInput")
        self.assertIsNotNone(field)
        case.window.grabWindow()
        self.click_item(field)
        for character in USER:
            QTest.keyClick(case.window, Qt.Key(ord(character.upper())),
                           Qt.KeyboardModifier.NoModifier)
        self.assertEqual(field.property("text"), USER)
        self.click_item(case.offer.findChild(QQuickItem, "orielConfirmLoginIdentity"))
        case.expect_offer("new")
        self.assertEqual(field.property("text"), "")
        self.assertEqual([operation for operation, _ in case.driver.calls], ["frame_login_inspect"])
        self.assertEqual(case.driver.calls[0][1]["record"], {
            "origin": case.origin, "container_id": CONTAINER,
            "username": USER, "password": PASSWORD
        })
        self.assertEqual(self.call("list")["result"]["records"], [],
                         "Confirming identity does not persist the password")
        self.save_current_offer()
        records = self.call("list")["result"]["records"]
        self.assertEqual(len(records), 1)
        self.assertEqual(records[0]["username"], USER)
        self.assertEqual(records[0]["origin"], case.origin)
        self.assertEqual(records[0]["container_id"], CONTAINER)
        self.assert_encrypted_files(PASSWORD)

        self.backend.restart()
        self.assertFalse(self.call("status")["status"]["unlocked"])
        self.assertTrue(self.call("unlock", {"password": MASTER})["result"]["ok"])
        self.assertEqual(self.call("list")["result"]["records"], records)
        self.manual_fill(records[0], path="/password")
        self.assertEqual(case.evaluate("document.querySelector('#p').value"), PASSWORD)


def load_tests(loader, tests, pattern):
    return unittest.TestSuite(IdentityOfferTests(name) for name in sorted(
        name for name in IdentityOfferTests.__dict__ if name.startswith("test_")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
