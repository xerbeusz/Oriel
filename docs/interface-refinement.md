# Interface refinement

Comparison baseline: `2956e006dece148b95574e8d32b4914429424108`.
The standing coding constraints are recorded in `AGENTS.md`.

## Measured work

Native fixtures use PySide6 / Qt 6.12.1 with the software Qt Quick renderer.
Notification counts use the same 900 × 700 view and 30 synthetic messages.
These are object and operation counts, not full-browser RAM or CPU estimates.

| Measurement | Before | After |
| --- | ---: | ---: |
| Closed notification popup with history: QQuickItem instances | 656 | 55 |
| Closed notification popup: message delegates | 30 | 0 |
| Open notification popup: QQuickItem instances | 656 | 196 |
| Open notification popup: message delegates | 30 | 7 |
| Model publications for one message received while reading | 2 | 1 |
| Copied records when marking 2 read + 1 unread entries read | 3 | 1 |
| Ready password offer: Document.querySelectorAll calls over 4 s | 10 | 0 |
| Form element collections read for a login click | 4 | 2 |
| Simultaneous Casement preview declarations | 2 | 1 |
| Flickable declarations in SettingsPage.qml | 4 | 1 |

The password controller still performs its existing transport/lease tick. It
skips form classification while an offer is ready; new captured credentials,
cancellation and context checks remain live. A native regression waits beyond
the lease period and then captures a different trusted login on the same page.
No-op notification operations preserve array identity, and already-read
records are reused. The heavy Studio has one live preview in Personalization
and zero in other sections. Its primary controls fit a 1280 × 720 fixture.

The inner frame uses four 5 px gradient strips, following the existing content
bounds. They accept no input, add no blur/render layer, and disappear in immersive
fullscreen. A native render probe verified click-through on all four edges,
collapsed/focus geometry, light/dark appearance and fullscreen visibility.

The macOS frame also has a native `NSVisualEffectView` below the Qt view, using
behind-window blending. Only the frame exposes alpha; the website and toolbar
remain opaque. This is a live AppKit background material, with no image texture,
shader or background capture loop. Fullscreen and the system Reduce Transparency
setting restore the opaque frame. Linux QML probes verify alpha and fallback
geometry; they cannot verify AppKit's rendered blur on a Mac.

## Returning to the browser

The production focus regression reproduced two distinct symptoms with two real
Qt windows and WebEngine pages: a hidden tab became active after window
reactivation, and an unfinished address edit was replaced by the current URL.
`activeFocus` changed when the window lost activation even though the user's
chosen control still had `focus`.

Tab selection now follows an actual focus choice in a visible, presented pane.
Hidden WebEngine views are disabled for input. A passive press observer preserves
selection of a pane that already retained keyboard focus, without consuming the
click intended for its page. Address bindings follow `focus`, keeping unfinished
text when switching applications. No focus polling, restore timer or additional
selection cache was added.

`scripts/focus_qt_test.py` passed four native Qt cases: stable tab selection after
reactivation, editable address text after returning, selecting a Pane View
panel, and delivery of the same first click to the real page's DOM input. This
is Linux Qt regression evidence; a macOS application-switching run remains a
platform verification step.

## Verification and limits

Focused regressions exercise production handlers in `test_ui_feedback.js`,
`test_password_agent.js`, `test_notifications.js`, `password_offer_qt_test.py`,
`notifications_qt_test.py` and `settings_studio_qt_test.py`. Existing package and
rebuild gates remain required; their automated runs are silent.

The user reports that live Google sign-in still does not offer password saving.
This remains a known limitation; synthetic fixture results are not evidence of
that provider flow succeeding. The current task does not broaden credential
capture or consent rules to work around it.

The original sound is inspired by a short, low ANC-style transition, not sampled
from another product. Mac compilation and audible playback require the user's
Mac; Linux verification does not establish those results.
