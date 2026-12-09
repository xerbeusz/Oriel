pragma ComponentBehavior: Bound
import QtQuick
import "NotificationPolicy.js" as NotificationPolicy

QtObject {
    id: store
    // History stays in memory and is discarded on profile/private-context
    // changes. Neither a credential nor its metadata is accepted here.
    property string contextKey: ""
    property var noticeEvent: null
    property var errorEvent: null
    property var entries: []
    property int sequence: 0
    property bool initialized: false
    property string observedNotice: ""
    property string observedError: ""
    property var pendingNotice: null
    property var pendingError: null
    property bool captureQueued: false
    readonly property int unreadCount: NotificationPolicy.unread(entries)

    onContextKeyChanged: entries = []
    onNoticeEventChanged: if (initialized)
        observeSource(noticeEvent, "info")
    onErrorEventChanged: if (initialized)
        observeSource(errorEvent, "error")
    Component.onCompleted: {
        initialized = true
        observeSource(noticeEvent, "info")
        observeSource(errorEvent, "error")
    }

    // A source snapshot carries its own scope, captured in the same binding as
    // its text. Defer publication until profile/tab bindings have settled, then
    // reject a previous scope. An unchanged banner is never replayed merely
    // because the profile changed.
    function observeSource(event, kind) {
        const text = event && typeof event.text === "string" ? event.text : ""
        const isError = kind === "error"
        if (text === (isError ? observedError : observedNotice))
            return
        const pending = text ? {
            text: text,
            contextKey: event.contextKey
        } : null
        if (isError) {
            observedError = text
            pendingError = pending
        } else {
            observedNotice = text
            pendingNotice = pending
        }
        if (captureQueued)
            return
        captureQueued = true
        Qt.callLater(function () {
            store.flushSources()
        })
    }
    function flushSources() {
        captureQueued = false
        const notice = pendingNotice, error = pendingError
        pendingNotice = null
        pendingError = null
        if (notice && notice.contextKey === contextKey)
            publish(notice.text, "info")
        if (error && error.contextKey === contextKey)
            publish(error.text, "error")
    }

    function publish(text, kind) {
        entries = NotificationPolicy.append(entries, text, kind, ++sequence, Date.now())
    }
    function markAllRead() {
        entries = NotificationPolicy.readAll(entries)
    }
    function dismiss(id) {
        entries = NotificationPolicy.dismiss(entries, id)
    }
    function clearMessages() {
        entries = []
    }
}
