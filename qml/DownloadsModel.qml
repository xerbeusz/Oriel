import QtQml
import QtWebEngine

QtObject {
    id: manager
    required property var app
    property var entries: []
    function accept(download, profileId, profileKey, privateMode) {
        // Qt owns this request and deletes it after the signal unless accepted now.
        // The profile's Downloads directory and collision-safe file name remain intact.
        download.accept()
        entries = [{request:download,startedAt:Date.now(),profileId:profileId,profileKey:profileKey,privateMode:privateMode}].concat(entries)
        app.toast(qsTranslate("OrielUI", "Pobieranie: ") + download.downloadFileName)
    }
    function visibleEntries(profileId, privateMode) {
        return entries.filter(function(e) {
            return e.request && e.profileId === profileId && !!e.privateMode === !!privateMode
        })
    }
    function activeCount() {
        return entries.filter(function(e) { return e.request && !e.request.isFinished }).length
    }
    function cancelAll() {
        entries.forEach(function(e) { if (e.request && !e.request.isFinished) e.request.cancel() })
    }
    function hasActiveForProfileKey(key) {
        return entries.some(function(e) { return e.profileKey === key && e.request && !e.request.isFinished })
    }
    function forgetProfile(key) {
        entries = entries.filter(function(e) { return e.profileKey !== key })
    }
    function stateText(request) {
        if (!request) return qsTranslate("OrielUI", "Niedostępne")
        if (request.isPaused) return qsTranslate("OrielUI", "Wstrzymano")
        if (request.state === WebEngineDownloadRequest.DownloadCompleted) return qsTranslate("OrielUI", "Zakończono")
        if (request.state === WebEngineDownloadRequest.DownloadCancelled) return qsTranslate("OrielUI", "Anulowano")
        if (request.state === WebEngineDownloadRequest.DownloadInterrupted) return request.interruptReasonString || qsTranslate("OrielUI", "Przerwano")
        return qsTranslate("OrielUI", "Pobieranie")
    }
    function bytes(value) {
        if (value < 0) return "—"
        if (value < 1024) return Number(value).toLocaleString(Qt.locale(), "f", 0) + " B"
        if (value < 1048576) return Number(value / 1024).toLocaleString(Qt.locale(), "f", 1) + " KB"
        if (value < 1073741824) return Number(value / 1048576).toLocaleString(Qt.locale(), "f", 1) + " MB"
        return Number(value / 1073741824).toLocaleString(Qt.locale(), "f", 1) + " GB"
    }
}
