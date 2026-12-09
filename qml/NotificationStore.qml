pragma ComponentBehavior: Bound
import QtQuick
import "NotificationPolicy.js" as NotificationPolicy

QtObject {
    id: store
    // History stays in memory and is discarded on profile/private-context
    // changes. Neither a credential nor its metadata is accepted here.
    property string contextKey: ""
    property var entries: []
    property int sequence: 0
    property bool reading: false
    property string observedNotice: ""
    property string observedError: ""
    property var pendingNotice: null
    property var pendingError: null
    property bool captureQueued: false
    readonly property int unreadCount: NotificationPolicy.unread(entries)

    onContextKeyChanged: clearMessages()

    // The caller captures text and scope together. A delayed source cannot
    // cross scopes, and an unchanged banner is not replayed after switching.
    function observeSource(text, kind, capturedKey) {
        if (typeof text !== "string")
            return
        const isError = kind === "error"
        if (text === (isError ? observedError : observedNotice))
            return
        const pending = text ? {
            text: text,
            contextKey: capturedKey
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
        const next = NotificationPolicy.append(entries, text, kind, sequence + 1, Date.now(), reading)
        if (next === entries)
            return
        ++sequence
        entries = next
    }
    function markAllRead() {
        if (unreadCount)
            entries = NotificationPolicy.readAll(entries)
    }
    function dismiss(id) {
        const next = NotificationPolicy.dismiss(entries, id)
        if (next !== entries)
            entries = next
    }
    function clearMessages() {
        if (entries.length)
            entries = []
    }
}
