pragma ComponentBehavior: Bound
import QtQuick
import "UiText.js" as UiText
import QtQuick.Controls
import QtQuick.Layouts
import QtWebEngine

Item {
    id: controller
    required property var app
    required property var backend
    visible: false
    property bool busy: false
    property bool polling: false
    property string message: ""
    property string requestId: ""
    property string jobId: ""
    property string phase: "idle"
    property var job: null
    property var outcome: null
    property var consent: null
    property double started: 0
    property int sequence: 0
    readonly property var languages: [
        {
            code: "en",
            name: "English"
        },
        {
            code: "pl",
            name: "Polski"
        },
        {
            code: "nl",
            name: "Nederlands"
        },
        {
            code: "de",
            name: "Deutsch"
        },
        {
            code: "fr",
            name: "Français"
        },
        {
            code: "es",
            name: "Español"
        },
        {
            code: "it",
            name: "Italiano"
        },
        {
            code: "pt",
            name: "Português"
        },
        {
            code: "uk",
            name: "Українська"
        }
    ]

    function open() {
        if (!app.activeWebView)
            return
        translationDialog.open()
        if (busy)
            return
        message = ""
        var view = app.activeWebView
        view.runJavaScript("document.documentElement.lang.slice(0,2).toLowerCase()", WebEngineScript.ApplicationWorld, function (code) {
            if (view !== app.activeWebView)
                return
            var index = languages.findIndex(function (row) {
                return row.code === code
            })
            if (index >= 0)
                sourceLanguage.currentIndex = index
        })
    }
    function hasJobForView(profileId, tabId, view) {
        return busy && !!job && !!view && job.profile === profileId && job.tab === tabId && job.view === view
    }
    function stillCurrent() {
        return job && job.view && app.state.active_profile === job.profile && app.state.active_id === job.tab && job.view === app.activeWebView && job.view.url.toString() === job.url
    }
    function start() {
        if (busy || !app.activeWebView)
            return
        var from = languages[sourceLanguage.currentIndex].code
        var to = languages[targetLanguage.currentIndex].code
        if (from === to) {
            message = qsTranslate("OrielUI", "Wybierz różne języki.")
            return
        }
        outcome = null
        var view = app.activeWebView
        job = {
            view: view,
            profile: app.state.active_profile,
            tab: app.state.active_id,
            url: view.url.toString(),
            from: from,
            to: to
        }
        busy = true
        phase = "preparing"
        consent = null
        message = qsTranslate("OrielUI", "Sprawdzanie lokalnych modeli językowych…")
        requestId = "translation-prepare-" + (++sequence)
        backend.prepareTranslation(from, to, false, requestId)
    }
    function download() {
        if (!job || !consent || !stillCurrent()) {
            cancel()
            return
        }
        phase = "preparing"
        message = qsTranslate("OrielUI", "Pobieranie i sprawdzanie pakietów językowych…")
        requestId = "translation-prepare-" + (++sequence)
        backend.prepareTranslation(job.from, job.to, true, requestId)
        consent = null
    }
    function fail(text, cancelled) {
        outcome = {
            status: cancelled ? "cancelled" : "failed",
            phase: phase,
            message: String(text).slice(0, 500),
            segments: job && job.document && job.document.texts ? job.document.texts.length : 0
        }
        backend.cancelTranslation(requestId)
        requestId = "cancelled-" + (++sequence)
        busy = false
        phase = "idle"
        message = text
        poll.stop()
        polling = false
        if (jobId && engine.url.toString())
            engine.runJavaScript("window.orielTranslation && window.orielTranslation.forget(" + JSON.stringify(jobId) + ")")
        jobId = ""
        job = null
        consent = null
    }
    function cancel() {
        fail(qsTranslate("OrielUI", "Anulowano tłumaczenie."), true)
    }
    function capture() {
        if (!stillCurrent()) {
            cancel()
            return
        }
        phase = "capture"
        message = qsTranslate("OrielUI", "Odczytywanie tekstu strony…")
        var current = job
        current.view.runJavaScript(backend.translationCaptureScript(), WebEngineScript.ApplicationWorld, function (document) {
            if (job !== current)
                return
            if (!stillCurrent()) {
                cancel()
                return
            }
            if (!document || !document.texts || !backend.sameDocumentUrl(document.url, current.url)) {
                fail(qsTranslate("OrielUI", "Nie można odczytać tekstu tej strony."))
                return
            }
            if (!document.texts.length) {
                fail(qsTranslate("OrielUI", "Na tej stronie nie znaleziono tekstu do tłumaczenia."))
                return
            }
            current.document = document
            jobId = "translation-job-" + (++sequence)
            var request = {
                id: jobId,
                from: current.from,
                to: current.to,
                texts: document.texts
            }
            engine.runJavaScript("window.orielTranslation.start(" + JSON.stringify(request) + ")", function (result) {
                if (job !== current)
                    return
                if (!stillCurrent()) {
                    cancel()
                    return
                }
                if (!result || !result.accepted) {
                    fail(result && result.error ? UiText.error(result.error) : qsTranslate("OrielUI", "Nie można uruchomić lokalnego tłumaczenia."))
                    return
                }
                phase = "running"
                message = qsTranslate("OrielUI", "Tłumaczenie na tym komputerze…")
                started = Date.now()
                poll.start()
            })
        })
    }
    function check() {
        if (!busy || polling)
            return
        if (!stillCurrent()) {
            cancel()
            return
        }
        if (Date.now() - started > (phase === "waiting" ? 30000 : 185000)) {
            fail(qsTranslate("OrielUI", "Lokalny tłumacz nie odpowiedział w przewidzianym czasie."))
            return
        }
        polling = true
        if (phase === "waiting") {
            engine.runJavaScript("!!window.orielTranslation && window.orielTranslation.ready === true", function (ready) {
                polling = false
                if (!busy || phase !== "waiting")
                    return
                if (ready) {
                    poll.stop()
                    capture()
                }
            })
            return
        }
        if (phase !== "running") {
            polling = false
            return
        }
        var id = jobId
        var current = job
        engine.runJavaScript("window.orielTranslation.status(" + JSON.stringify(id) + ")", function (result) {
            polling = false
            if (!busy || jobId !== id || job !== current)
                return
            if (!stillCurrent()) {
                cancel()
                return
            }
            if (!result) {
                fail(qsTranslate("OrielUI", "Utracono połączenie z lokalnym tłumaczem."))
                return
            }
            if (result.status === "error") {
                fail(UiText.error(result.error) || qsTranslate("OrielUI", "Tłumaczenie nie powiodło się."))
                return
            }
            if (result.status === "running") {
                message = qsTranslate("OrielUI", "Tłumaczenie lokalne: ") + (result.completed || 0) + " / " + (result.total || current.document.texts.length)
                return
            }
            if (result.status !== "done" || !result.texts)
                return
            poll.stop()
            phase = "applying"
            var code = "window.__orielPageTranslation && window.__orielPageTranslation.apply(" + JSON.stringify(current.document.generation) + "," + JSON.stringify(result.texts) + ")"
            current.view.runJavaScript(code, WebEngineScript.ApplicationWorld, function (applied) {
                if (job !== current)
                    return
                engine.runJavaScript("window.orielTranslation.forget(" + JSON.stringify(id) + ")")
                message = applied && applied.ok ? qsTranslate("OrielUI", "Przetłumaczono stronę lokalnie.") : qsTranslate("OrielUI", "Strona zmieniła się podczas tłumaczenia. Spróbuj ponownie.")
                if (applied && applied.ok && current.document.truncated)
                    message += qsTranslate("OrielUI", " Przetłumaczono pierwszą część długiej strony.")
                outcome = {
                    status: applied && applied.ok ? "succeeded" : "failed",
                    phase: phase,
                    message: message.slice(0, 500),
                    segments: current.document.texts ? current.document.texts.length : 0,
                    changed: applied && applied.ok ? applied.changed || 0 : 0
                }
                busy = false
                phase = "idle"
                jobId = ""
                job = null
                app.toast(message)
            })
        })
    }
    function restore() {
        if (busy)
            cancel()
        var view = app.activeWebView
        if (!view)
            return
        view.runJavaScript("window.__orielPageTranslation ? window.__orielPageTranslation.restore() : false", WebEngineScript.ApplicationWorld, function (restored) {
            message = restored ? qsTranslate("OrielUI", "Przywrócono oryginalny tekst.") : qsTranslate("OrielUI", "Ta strona nie była tłumaczona.")
        })
    }

    Connections {
        target: app
        function onStateChanged() {
            if (controller.busy && !controller.stillCurrent())
                controller.cancel()
        }
    }
    Connections {
        target: controller.busy && controller.job ? controller.job.view : null
        function onUrlChanged() {
            if (controller.busy && !controller.stillCurrent())
                controller.cancel()
        }
    }
    Connections {
        target: backend
        function onTranslationResult(id, raw) {
            if (id !== controller.requestId || !controller.busy)
                return
            if (!controller.stillCurrent()) {
                controller.cancel()
                return
            }
            var result
            try {
                result = JSON.parse(raw)
            } catch (error) {
                controller.fail(qsTranslate("OrielUI", "Nieprawidłowa odpowiedź tłumacza."))
                return
            }
            if (result.status === "permission_required") {
                controller.consent = result
                controller.phase = "consent"
                controller.message = qsTranslate("OrielUI", "Do tej pary języków trzeba pobrać pakiety: %1 MB. Po pobraniu tłumaczenie działa offline.").arg(Math.ceil(result.download_bytes / 1048576))
            } else if (result.status === "ready") {
                controller.message = qsTranslate("OrielUI", "Uruchamianie lokalnego silnika…")
                controller.phase = "waiting"
                controller.started = Date.now()
                poll.start()
            } else
                controller.fail(result.error === "translation_cancelled" ? qsTranslate("OrielUI", "Anulowano tłumaczenie.") : UiText.error(result.error) || qsTranslate("OrielUI", "Nie można przygotować tłumaczenia."), result.error === "translation_cancelled")
        }
    }
    WebEngineProfile {
        id: engineProfile
        offTheRecord: true
        persistentCookiesPolicy: WebEngineProfile.NoPersistentCookies
    }
    WebEngineView {
        id: engine
        width: 1
        height: 1
        visible: false
        profile: engineProfile
        url: backend.translationEndpoint || "about:blank"
        settings.localContentCanAccessFileUrls: false
        settings.localContentCanAccessRemoteUrls: false
        settings.javascriptCanOpenWindows: false
        onPermissionRequested: function (permission) {
            permission.deny()
        }
        onCertificateError: function (error) {
            error.rejectCertificate()
        }
        onNavigationRequested: function (request) {
            if (request.url.toString() !== backend.translationEndpoint && request.url.toString() !== "about:blank")
                request.reject()
        }
        onLoadingChanged: function (info) {
            if (info.status === WebEngineView.LoadFailedStatus && controller.busy)
                controller.fail(qsTranslate("OrielUI", "Nie można załadować lokalnego silnika tłumaczenia."))
        }
    }
    Timer {
        id: poll
        interval: 150
        repeat: true
        onTriggered: controller.check()
    }
    component LanguagePicker: ComboBox {
        id: picker
        implicitHeight: 43
        leftPadding: 12
        rightPadding: 34
        hoverEnabled: true
        model: controller.languages
        textRole: "name"
        enabled: !controller.busy
        contentItem: Text {
            text: picker.displayText
            textFormat: Text.PlainText
            color: picker.enabled ? controller.app.theme.ink : controller.app.theme.disabled
            font.pixelSize: 14
            font.weight: Font.Medium
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
        indicator: Icon {
            name: "down"
            tint: controller.app.theme.accent
            x: picker.width - width - 11
            y: (picker.height - height) / 2
            width: 16
            height: 16
        }
        background: Rectangle {
            radius: 9
            color: !picker.enabled ? controller.app.theme.subtle : picker.down ? controller.app.theme.listHover : picker.hovered ? controller.app.theme.subtle : controller.app.theme.field
            border.color: picker.visualFocus ? controller.app.theme.accent : controller.app.theme.border
            border.width: picker.visualFocus ? 2 : 1
        }
        delegate: OrielListItem {
            id: languageRow
            motionTheme: controller.app.theme
            required property int index
            width: ListView.view.width
            implicitHeight: 37
            highlighted: picker.highlightedIndex === languageRow.index
            contentItem: Text {
                text: picker.textAt(languageRow.index)
                color: controller.app.theme.ink
                font.pixelSize: 13
                verticalAlignment: Text.AlignVCenter
                textFormat: Text.PlainText
                elide: Text.ElideRight
            }
        }
        popup: Popup {
            y: picker.height + 5
            width: picker.width
            height: Math.min(276, contentItem.implicitHeight + 12)
            padding: 6
            margins: 8
            popupType: Popup.Item
            background: Rectangle {
                radius: 10
                color: controller.app.theme.card
                border.width: 1
                border.color: controller.app.theme.border
            }
            contentItem: ListView {
                implicitHeight: contentHeight
                clip: true
                model: picker.delegateModel
                currentIndex: picker.highlightedIndex
                ScrollIndicator.vertical: ScrollIndicator {}
            }
            enter: PopupFade {
                motionTheme: controller.app.theme
            }
            exit: PopupFade {
                motionTheme: controller.app.theme
                entering: false
            }
        }
    }
    OrielDialog {
        id: translationDialog
        app: controller.app
        glyph: "translate"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.min(540, app.width - 40)
        title: qsTranslate("OrielUI", "Tłumaczenie offline")
        modal: true
        standardButtons: Dialog.Close
        contentItem: ColumnLayout {
            spacing: 16
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: offlineText.implicitHeight + 22
                radius: 9
                color: controller.app.theme.subtle
                RowLayout {
                    anchors.fill: parent
                    anchors.margins: 11
                    spacing: 9
                    Icon {
                        name: "check"
                        tint: controller.app.theme.accent
                        Layout.preferredWidth: 18
                        Layout.preferredHeight: 18
                    }
                    Text {
                        id: offlineText
                        Layout.fillWidth: true
                        text: qsTranslate("OrielUI", "Tekst strony jest tłumaczony na Twoim komputerze.")
                        color: controller.app.theme.accent
                        font.pixelSize: 12
                        wrapMode: Text.WordWrap
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 12
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 6
                    Text {
                        text: qsTranslate("OrielUI", "Z języka")
                        color: controller.app.theme.muted
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                    }
                    LanguagePicker {
                        id: sourceLanguage
                        Layout.fillWidth: true
                        Accessible.name: qsTranslate("OrielUI", "Język źródłowy")
                    }
                }
                IconButton {
                    motionTheme: controller.app.theme
                    glyph: "swap"
                    label: qsTranslate("OrielUI", "Zamień języki")
                    enabled: !controller.busy
                    Layout.alignment: Qt.AlignBottom
                    implicitWidth: 34
                    implicitHeight: 43
                    onClicked: {
                        const previous = sourceLanguage.currentIndex
                        sourceLanguage.currentIndex = targetLanguage.currentIndex
                        targetLanguage.currentIndex = previous
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 6
                    Text {
                        text: qsTranslate("OrielUI", "Na język")
                        color: controller.app.theme.muted
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                    }
                    LanguagePicker {
                        id: targetLanguage
                        Layout.fillWidth: true
                        currentIndex: 1
                        Accessible.name: qsTranslate("OrielUI", "Język docelowy")
                    }
                }
            }
            Rectangle {
                visible: !!controller.message || controller.busy
                Layout.fillWidth: true
                implicitHeight: statusRow.implicitHeight + 22
                radius: 9
                color: controller.app.theme.field
                border.color: controller.app.theme.border
                RowLayout {
                    id: statusRow
                    anchors.fill: parent
                    anchors.margins: 11
                    spacing: 10
                    BusyIndicator {
                        running: controller.busy && controller.phase !== "consent"
                        visible: running
                        Layout.preferredWidth: 26
                        Layout.preferredHeight: 26
                    }
                    Text {
                        Layout.fillWidth: true
                        text: controller.message
                        color: controller.app.theme.ink
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        font.pixelSize: 13
                    }
                }
            }
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                OrielAction {
                    motionTheme: controller.app.theme
                    text: qsTranslate("OrielUI", "Przywróć oryginał")
                    enabled: !!app.activeWebView
                    onClicked: controller.restore()
                }
                Item {
                    Layout.fillWidth: true
                }
                OrielAction {
                    motionTheme: controller.app.theme
                    text: qsTranslate("OrielUI", "Anuluj")
                    visible: controller.busy
                    onClicked: controller.cancel()
                }
                OrielAction {
                    motionTheme: controller.app.theme
                    primary: true
                    text: qsTranslate("OrielUI", "Pobierz pakiety")
                    visible: controller.phase === "consent"
                    onClicked: controller.download()
                }
                OrielAction {
                    motionTheme: controller.app.theme
                    primary: true
                    text: qsTranslate("OrielUI", "Przetłumacz")
                    visible: !controller.busy
                    enabled: !!app.activeWebView
                    onClicked: controller.start()
                }
            }
        }
    }
}
