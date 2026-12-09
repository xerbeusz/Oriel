import QtQml
import QtWebEngine

QtObject {
    id: manager
    required property var app
    property var entries: []
    readonly property var activeEntries: entries.filter(isActive)
    function accept(download, profileId, profileKey, privateMode) {
        // Qt owns this request and deletes it after the signal unless accepted now.
        // The profile's Downloads directory and collision-safe file name remain intact.
        // Snapshot the origin here so closing a known view cannot turn its request into an unknown-origin download.
        const originView = download.view || null
        const source = typeof app.notificationContextForView === "function" ? app.notificationContextForView(originView) : null
        const noticeContext = source && source.profile === profileId && source.privateMode === !!privateMode ? source : null
        download.accept()
        entries = [
            {
                request: download,
                originView: originView,
                startedAt: Date.now(),
                profileId: profileId,
                profileKey: profileKey,
                privateMode: privateMode
            }
        ].concat(entries)
        app.toast(qsTranslate("OrielUI", "Pobieranie: ") + download.downloadFileName, noticeContext)
    }
    function visibleEntries(profileId, privateMode) {
        return entries.filter(function (e) {
            return e.request && e.profileId === profileId && !!e.privateMode === !!privateMode
        })
    }
    function isActive(entry) {
        return !!entry.request && !entry.request.isFinished
    }
    function activeCount() {
        return activeEntries.length
    }
    function cancelAll() {
        for (const entry of entries) {
            if (isActive(entry))
                entry.request.cancel()
        }
    }
    function togglePause(request) {
        if (!request || request.isFinished)
            return
        if (request.isPaused)
            request.resume()
        else
            request.pause()
    }
    function hasActiveForView(key, view) {
        return activeEntries.some(entry => entry.profileKey === key && entry.originView === view)
    }
    function hasActiveForProfileKey(key) {
        return activeEntries.some(entry => entry.profileKey === key)
    }
    function forgetProfile(key) {
        entries = entries.filter(function (e) {
            return e.profileKey !== key
        })
    }
    function stateText(request) {
        if (!request)
            return qsTranslate("OrielUI", "Niedostępne")
        if (request.isPaused)
            return qsTranslate("OrielUI", "Wstrzymano")
        if (request.state === WebEngineDownloadRequest.DownloadCompleted)
            return qsTranslate("OrielUI", "Zakończono")
        if (request.state === WebEngineDownloadRequest.DownloadCancelled)
            return qsTranslate("OrielUI", "Anulowano")
        if (request.state === WebEngineDownloadRequest.DownloadInterrupted)
            return request.interruptReasonString || qsTranslate("OrielUI", "Przerwano")
        return qsTranslate("OrielUI", "Pobieranie")
    }
    function summary(request) {
        if (!request)
            return stateText(request)
        let text = stateText(request) + " · " + bytes(request.receivedBytes)
        if (request.totalBytes > 0)
            text += " / " + bytes(request.totalBytes)
        return text
    }
    function bytes(value) {
        if (value < 0)
            return "—"
        if (value < 1024)
            return Number(value).toLocaleString(Qt.locale(), "f", 0) + " B"
        if (value < 1048576)
            return Number(value / 1024).toLocaleString(Qt.locale(), "f", 1) + " KB"
        if (value < 1073741824)
            return Number(value / 1048576).toLocaleString(Qt.locale(), "f", 1) + " MB"
        return Number(value / 1073741824).toLocaleString(Qt.locale(), "f", 1) + " GB"
    }
}
