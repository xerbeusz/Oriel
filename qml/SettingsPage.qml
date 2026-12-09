pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects
import QtQuick.Shapes
import QtQuick.Dialogs as Dialogs

Item {
    id: page
    required property var app
    property alias framePalette: frameColorPalette
    property bool profileNameDirty: false
    property string profileNameTarget: ""
    function saveProfileName() {
        if (!profileNameDirty || profileNameTarget !== app.state.active_profile || !profileNameEdit.text.trim())
            return
        const result = app.act("profile_rename", {
            id: profileNameTarget,
            name: profileNameEdit.text
        })
        if (result) {
            profileNameDirty = false
            profileNameTarget = ""
        }
    }
    AppearanceCropEditor {
        id: appearanceEditor
        app: page.app
    }
    Connections {
        target: page.app
        function onStateChanged() {
            if (page.profileNameDirty && page.profileNameTarget !== page.app.state.active_profile) {
                page.profileNameDirty = false
                page.profileNameTarget = ""
            }
        }
    }
    property bool homeDirty: false
    property string editProfile: ""
    function saveHome() {
        const result = app.act("settings", {
            patch: {
                home_page: homePage.text
            }
        })
        if (result)
            homeDirty = false
    }
    readonly property bool wideContents: width >= 920
    readonly property var sectionCards: [interfaceSection, frameSection, searchSection, privacySection, shieldSection, performanceSection, downloadSection, profilesSection]
    property int currentSection: 0
    readonly property var studioTargets: ["frame", "tabs", "active", "toolbar", "address", "home", "wallpaper", "accent", "tabText", "shade"]
    readonly property url studioWallpaper: app.homeWallpaper === "custom" && String(app.appearanceAsset(app.state.active_profile, "wallpaper")) ? app.appearanceAsset(app.state.active_profile, "wallpaper") : (app.nightWallpaper ? "../assets/casement-valley-night.png" : "../assets/casement-valley-home.png")
    function jumpTo(index) {
        if (index < 0 || index >= sectionCards.length)
            return
        currentSection = index
        settingsFlick.cancelFlick()
        settingsFlick.contentY = settingsFlick.originY
    }
    function applyFrameColor(value) {
        if (!/^#[0-9a-fA-F]{6}$/.test(value))
            return
        page.app.frameColorPreview = ""
        page.app.frameColorOverride = value.toUpperCase()
    }
    function applyColorPreset(key) {
        const preset = page.app.theme.orielPresetFor(key)
        if (!preset)
            return false
        page.app.frameColorPreview = ""
        page.app.frameColorOverride = preset.frame
        page.app.orielColorPreset = preset.key
        if (key !== "casement-studio" && page.app.orielStudioIndex(page.orielColorTarget) >= 0)
            page.orielColorTarget = "frame"
        return true
    }
    property string orielColorTarget: "frame"
    function orielTargetColor(target) {
        target = target || orielColorTarget
        const studioIndex = app.orielStudioIndex(target)
        if (studioIndex >= 0)
            return Qt.color(app.theme.orielStudioPalette[studioIndex])
        switch (target) {
        case "tabs":
            return app.theme.orielTabsColor
        case "active":
            return app.theme.orielActiveTabColor
        case "toolbar":
            return app.theme.orielToolbarColor
        case "address":
            return app.theme.orielAddressColor
        case "home":
            return app.theme.orielHomeColor
        case "accent":
            return app.theme.orielCustomAccentActive ? app.theme.orielAccentSeed : app.theme.accent
        case "tabText":
            return app.theme.orielTabTextSeed
        case "shade":
            return app.theme.wallpaperShade
        case "wallpaper":
            return app.theme.orielHomeColor
        default:
            return app.theme.shell
        }
    }
    function orielTargetLabel(target) {
        switch (target) {
        case "frame":
            return qsTranslate("OrielUI", "Rama i lewy panel")
        case "tabs":
            return qsTranslate("OrielUI", "Tło paska kart")
        case "active":
            return qsTranslate("OrielUI", "Aktywna karta")
        case "toolbar":
            return qsTranslate("OrielUI", "Tło paska adresu")
        case "address":
            return qsTranslate("OrielUI", "Pole adresu URL")
        case "home":
            return qsTranslate("OrielUI", "Tło pod tapetą")
        case "wallpaper":
            return qsTranslate("OrielUI", "Tapeta nowej karty")
        case "accent":
            return qsTranslate("OrielUI", "Kolor akcentów")
        case "tabText":
            return qsTranslate("OrielUI", "Kolor tekstu kart")
        case "shade":
            return qsTranslate("OrielUI", "Przyciemnienie tapety")
        default:
            return "Casement Studio · " + qsTranslate("OrielUI", "Kolor ") + (app.orielStudioIndex(target) + 1)
        }
    }
    function openColorEditor(target) {
        if (app.orielStudioIndex(target) >= 0 && app.orielColorPreset !== "casement-studio") {
            applyColorPreset("casement-studio")
            app.orielSetGradientArea("frame", true, app.theme.orielAreaStrength("frame") > 0 ? undefined : 0.70)
        }
        orielColorTarget = target
        colorHexEdit.dirty = false
        frameColorPalette.syncFromShell()
        colorScroll.contentY = 0
        wallpaperScroll.contentY = 0
        studioPopup.open()
    }
    function orielApplyTargetColor(value) {
        if (orielColorTarget === "frame" && value !== "")
            applyFrameColor(value)
        else
            app.orielSetChromeOverride(orielColorTarget, value)
    }
    onOrielColorTargetChanged: {
        if (frameColorPalette) {
            frameColorPalette.cancelChoice()
            frameColorPalette.syncFromShell()
        }
    }
    Component.onDestruction: if (page.app) {
        page.app.frameColorPreview = ""
        page.app.orielStudioPreview = ""
        page.app.orielClearChromePreview()
    }
    Connections {
        target: page.app
        function onStateChanged() {
            if (page.editProfile !== page.app.state.active_profile) {
                page.homeDirty = false
                page.editProfile = page.app.state.active_profile || ""
            }
        }
    }

    component MockArea: Button {
        id: area
        required property string targetKey
        required property color surfaceColor
        text: page.orielTargetLabel(targetKey)
        Accessible.name: text
        hoverEnabled: true
        padding: 0
        z: hovered || visualFocus ? 2 : 0
        onClicked: page.openColorEditor(targetKey)
        background: Item {}
        contentItem: Rectangle {
            radius: 9
            color: area.surfaceColor
            scale: !page.app.theme.motionEnabled ? 1 : area.down ? 0.98 : area.hovered || area.visualFocus ? 1.035 : 1
            Behavior on scale {
                enabled: page.app.theme.motionEnabled
                NumberAnimation {
                    duration: 150
                    easing.type: Easing.OutCubic
                }
            }
            border.width: area.visualFocus ? 2 : 1
            border.color: area.visualFocus ? page.app.theme.accent : page.app.theme.border
            Text {
                anchors.centerIn: parent
                width: Math.max(0, parent.width - 12)
                text: area.text
                color: page.app.theme.readableOn(page.app.theme.ink, area.surfaceColor)
                font.pixelSize: 12
                font.weight: Font.Medium
                wrapMode: Text.Wrap
                horizontalAlignment: Text.AlignHCenter
                maximumLineCount: 2
                elide: Text.ElideRight
            }
        }
        ToolTip.visible: hovered && !down
        ToolTip.delay: 450
        ToolTip.text: text
    }

    component SectionCard: Rectangle {
        id: card
        required property string heading
        required property string glyph
        property string description: ""
        default property alias entries: body.data
        Layout.fillWidth: true
        implicitHeight: content.implicitHeight
        radius: 0
        color: "transparent"
        border.width: 0
        border.color: page.app.theme.border
        ColumnLayout {
            id: content
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            spacing: 20
            RowLayout {
                Layout.fillWidth: true
                spacing: 11
                Rectangle {
                    Layout.preferredWidth: 36
                    Layout.preferredHeight: 36
                    radius: 9
                    color: page.app.theme.iconTile
                    Icon {
                        anchors.centerIn: parent
                        width: 19
                        height: 19
                        name: card.glyph
                        tint: page.app.theme.accent
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 3
                    Text {
                        Layout.fillWidth: true
                        text: card.heading
                        font.pixelSize: 24
                        font.weight: Font.DemiBold
                        color: page.app.theme.ink
                        wrapMode: Text.WordWrap
                    }
                    Text {
                        Layout.fillWidth: true
                        visible: !!card.description
                        text: card.description
                        font.pixelSize: 13
                        color: page.app.theme.muted
                        wrapMode: Text.WordWrap
                    }
                }
            }
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 1
                color: page.app.theme.divider
            }
            ColumnLayout {
                id: body
                Layout.fillWidth: true
                spacing: 20
            }
        }
    }
    component SettingHint: Text {
        Layout.fillWidth: true
        color: page.app.theme.muted
        font.pixelSize: 12
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
    }
    component SettingLabel: Text {
        Layout.fillWidth: true
        color: page.app.theme.ink
        font.pixelSize: 13
        font.weight: Font.Medium
        wrapMode: Text.WordWrap
    }
    component SettingToggle: Switch {
        id: toggle
        Layout.fillWidth: true
        implicitHeight: Math.max(44, toggleText.implicitHeight + 16)
        leftPadding: 1
        rightPadding: 1
        topPadding: 6
        bottomPadding: 6
        spacing: 12
        hoverEnabled: true
        indicator: Rectangle {
            x: toggle.width - width - 3
            y: (toggle.height - height) / 2
            width: 40
            height: 23
            radius: 12
            color: !toggle.enabled ? page.app.theme.switchOff : toggle.checked ? page.app.theme.primary : page.app.theme.switchOff
            border.width: 1
            border.color: toggle.checked ? page.app.theme.accent : page.app.theme.border
            Rectangle {
                width: 17
                height: 17
                radius: 9
                x: toggle.checked ? 20 : 3
                y: 3
                color: page.app.theme.selectionText
                Behavior on x {
                    enabled: page.app.theme.motionEnabled
                    NumberAnimation {
                        duration: 135
                        easing.type: Easing.OutCubic
                    }
                }
            }
        }
        contentItem: Text {
            id: toggleText
            text: toggle.text
            color: toggle.enabled ? page.app.theme.ink : page.app.theme.disabled
            font.pixelSize: 13
            verticalAlignment: Text.AlignVCenter
            wrapMode: Text.WordWrap
            rightPadding: 54
        }
        background: Rectangle {
            radius: 7
            color: toggle.down ? page.app.theme.listHover : toggle.hovered ? page.app.theme.listHover : "transparent"
            border.width: toggle.visualFocus ? 2 : 0
            border.color: page.app.theme.accent
        }
    }
    component ActionButton: Button {
        id: button
        property bool primary: false
        implicitHeight: 38
        leftPadding: 14
        rightPadding: 14
        hoverEnabled: true
        contentItem: Text {
            text: button.text
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: 12
            font.weight: Font.Medium
            color: !button.enabled ? page.app.theme.disabled : button.primary ? page.app.theme.selectionText : page.app.theme.ink
        }
        background: Rectangle {
            radius: 7
            color: {
                const theme = page.app.theme
                if (!button.enabled)
                    return theme.subtle
                if (button.down)
                    return button.primary ? theme.primaryPressed : theme.listPressed
                if (button.hovered)
                    return button.primary ? theme.primaryHover : theme.listHover
                return button.primary ? theme.primary : theme.subtle
            }
            border.width: button.visualFocus ? 2 : 1
            border.color: button.primary || button.visualFocus ? page.app.theme.accent : page.app.theme.border
        }
    }
    component SettingCombo: ComboBox {
        id: combo
        implicitHeight: 40
        leftPadding: 12
        rightPadding: 34
        hoverEnabled: true
        contentItem: Text {
            text: combo.displayText
            color: page.app.theme.ink
            font.pixelSize: 13
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }
        indicator: Icon {
            name: "down"
            tint: page.app.theme.accent
            x: combo.width - width - 11
            y: (combo.height - height) / 2
            width: 16
            height: 16
        }
        background: Rectangle {
            radius: 7
            color: combo.down ? page.app.theme.listHover : combo.hovered ? page.app.theme.subtle : page.app.theme.field
            border.color: combo.visualFocus ? page.app.theme.accent : page.app.theme.border
            border.width: combo.visualFocus ? 2 : 1
        }
    }

    component LegalLink: Button {
        id: legalLink
        objectName: "orielSettingsLegalLink"
        Layout.fillWidth: true
        text: qsTranslate("OrielUI", "Licencje i informacje prawne")
        Accessible.name: text
        hoverEnabled: true
        leftPadding: 11
        rightPadding: 10
        topPadding: 8
        bottomPadding: 8
        implicitHeight: Math.max(34, legalText.implicitHeight + 16)
        onClicked: page.app.dialogs.showSiteInfo(qsTranslate("OrielUI", "Licencje Oriela"), qsTranslate("OrielUI", "Oriel wykorzystuje Qt, Qt WebEngine (Chromium) i Bergamot. Licencje komponentów mają odrębne warunki.") + "\n\n" + qsTranslate("OrielUI", "Autorski kod: MIT. Qt i Qt WebEngine: licencje odpowiednich modułów, w tym LGPL; Chromium i jego zależności: odrębne licencje. Bergamot: MPL 2.0. Informacje i teksty licencji znajdują się w pakiecie aplikacji, w Contents/Resources/ORIEL-RELEASE-NOTICES.md oraz Contents/Resources/Licenses. Wydanie lokalne nie jest automatycznie zatwierdzone do publicznej dystrybucji."))
        contentItem: Text {
            id: legalText
            text: legalLink.text
            wrapMode: Text.WordWrap
            color: page.app.theme.readableOn(page.app.theme.muted, legalLink.hovered ? page.app.theme.listHover : page.app.theme.paper)
            font.pixelSize: 12
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            radius: 7
            color: legalLink.hovered ? page.app.theme.listHover : "transparent"
            border.width: legalLink.visualFocus ? 2 : 0
            border.color: page.app.theme.accent
        }
    }
    ColumnLayout {
        id: compactNavigation
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        visible: !page.wideContents
        spacing: 5
        SettingCombo {
            id: compactContents
            Layout.fillWidth: true
            model: page.sectionCards.map(function (card) {
                return card ? card.heading : ""
            })
            currentIndex: page.currentSection
            Accessible.name: qsTranslate("OrielUI", "Spis treści ustawień")
            onActivated: function (index) {
                page.jumpTo(index)
            }
        }
        LegalLink {}
    }
    Rectangle {
        id: contentsRail
        objectName: "orielSettingsSections"
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: page.wideContents ? 228 : 0
        visible: page.wideContents
        color: "transparent"
        ColumnLayout {
            anchors.fill: parent
            spacing: 10
            Text {
                Layout.fillWidth: true
                text: qsTranslate("OrielUI", "Ustawienia")
                color: page.app.theme.muted
                font.pixelSize: 22
                font.letterSpacing: 0
                font.weight: Font.DemiBold
            }
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 1
                color: page.app.theme.divider
            }
            ListView {
                id: contentsList
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 4
                boundsBehavior: Flickable.StopAtBounds
                model: page.sectionCards
                currentIndex: page.currentSection
                onCurrentIndexChanged: if (currentIndex >= 0)
                    positionViewAtIndex(currentIndex, ListView.Contain)
                ScrollBar.vertical: ScrollBar {
                    policy: ScrollBar.AsNeeded
                }
                delegate: Button {
                    id: sectionLink
                    required property int index
                    required property var modelData
                    width: Math.max(0, contentsList.width - 8)
                    text: modelData ? modelData.heading : ""
                    hoverEnabled: true
                    readonly property bool isCurrentSection: index === page.currentSection
                    implicitHeight: Math.max(44, sectionLabel.implicitHeight + 16)
                    leftPadding: 11
                    rightPadding: 8
                    topPadding: 6
                    bottomPadding: 6
                    Accessible.name: text
                    onClicked: page.jumpTo(index)
                    contentItem: Text {
                        id: sectionLabel
                        text: sectionLink.text
                        wrapMode: Text.WordWrap
                        color: {
                            const theme = page.app.theme
                            if (sectionLink.isCurrentSection)
                                return theme.readableOn(theme.accent, theme.listSelected)
                            if (sectionLink.down)
                                return theme.readableOn(theme.muted, theme.listPressed)
                            if (sectionLink.hovered)
                                return theme.readableOn(theme.muted, theme.listHover)
                            return theme.muted
                        }
                        font.pixelSize: 12
                        font.weight: sectionLink.isCurrentSection ? Font.DemiBold : Font.Normal
                        verticalAlignment: Text.AlignVCenter
                    }
                    background: Rectangle {
                        radius: 7
                        color: sectionLink.isCurrentSection ? page.app.theme.listSelected : sectionLink.down ? page.app.theme.listPressed : sectionLink.hovered ? page.app.theme.listHover : "transparent"
                        border.width: sectionLink.visualFocus ? 2 : 0
                        border.color: page.app.theme.accent
                        Rectangle {
                            visible: sectionLink.isCurrentSection
                            width: 3
                            height: Math.max(0, parent.height - 12)
                            radius: 1.5
                            x: 2
                            anchors.verticalCenter: parent.verticalCenter
                            color: page.app.theme.accent
                        }
                    }
                }
            }
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 1
                color: page.app.theme.divider
            }
            LegalLink {}
        }
    }
    Flickable {
        id: settingsFlick
        objectName: "orielSettingsWorkspace"
        anchors.left: page.wideContents ? contentsRail.right : parent.left
        anchors.right: parent.right
        anchors.top: page.wideContents ? parent.top : compactNavigation.bottom
        anchors.bottom: parent.bottom
        anchors.leftMargin: page.wideContents ? 28 : 0
        anchors.topMargin: page.wideContents ? 0 : 10
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        acceptedButtons: Qt.NoButton
        contentWidth: width
        contentHeight: sections.implicitHeight
        ScrollBar.vertical: ScrollBar {
            policy: ScrollBar.AsNeeded
        }
        Item {
            width: Math.max(0, settingsFlick.width - 12)
            implicitHeight: sections.implicitHeight
            height: implicitHeight
            ColumnLayout {
                id: sections
                x: 0
                width: parent.width
                spacing: 16
                SectionCard {
                    id: interfaceSection
                    objectName: "orielSettingsSection_0"
                    visible: page.currentSection === 0
                    heading: qsTranslate("OrielUI", "Interfejs i wyświetlanie")
                    glyph: "settings"
                    description: qsTranslate("OrielUI", "Pasek boczny, ruch i rozmiar elementów.")
                    GridLayout {
                        Layout.fillWidth: true
                        columns: width >= 640 ? 2 : 1
                        columnSpacing: 20
                        rowSpacing: 20
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Wygląd i zachowanie")
                            SettingLabel {
                                text: qsTranslate("OrielUI", "Motyw przeglądarki")
                            }
                            SettingCombo {
                                Layout.fillWidth: true
                                textRole: "label"
                                valueRole: "key"
                                model: [
                                    {
                                        label: qsTranslate("OrielUI", "Jasny — krem i leśna zieleń"),
                                        key: "light"
                                    },
                                    {
                                        label: qsTranslate("OrielUI", "Ciemny — nocna dolina"),
                                        key: "dark"
                                    },
                                    {
                                        label: qsTranslate("OrielUI", "Zgodny z systemem"),
                                        key: "system"
                                    }
                                ]
                                currentIndex: model.findIndex(function (e) {
                                    return e.key === page.app.colorTheme
                                })
                                onActivated: page.app.colorTheme = currentValue
                                Accessible.name: qsTranslate("OrielUI", "Motyw przeglądarki")
                            }
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Zwiń pasek boczny")
                                checked: !!page.app.state.settings.sidebar_collapsed
                                onToggled: page.app.act("settings", {
                                    patch: {
                                        sidebar_collapsed: checked
                                    }
                                })
                            }
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Ogranicz animacje interfejsu")
                                checked: !!page.app.state.settings.reduce_motion
                                onToggled: page.app.act("settings", {
                                    patch: {
                                        reduce_motion: checked
                                    }
                                })
                            }
                        }
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Rozmiar i pełny ekran")
                            SettingLabel {
                                text: qsTranslate("OrielUI", "Skala interfejsu")
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 9
                                SettingCombo {
                                    id: scaleCombo
                                    Layout.preferredWidth: 130
                                    model: [80, 90, 100, 110, 120, 130, 140, 150]
                                    currentIndex: model.indexOf(Math.round(page.app.uiScale * 100))
                                    displayText: Math.round(page.app.uiScale * 100) + "%"
                                    delegate: OrielListItem {
                                        motionTheme: page.app.theme
                                        required property int index
                                        text: scaleCombo.textAt(index) + "%"
                                        width: ListView.view.width
                                        highlighted: scaleCombo.highlightedIndex === index
                                    }
                                    onActivated: function (index) {
                                        page.app.setUiScale(model[index] / 100)
                                    }
                                    Accessible.name: qsTranslate("OrielUI", "Skala interfejsu")
                                }
                                ActionButton {
                                    text: qsTranslate("OrielUI", "Resetuj")
                                    enabled: page.app.uiScale !== 1
                                    onClicked: page.app.setUiScale(1)
                                }
                                Item {
                                    Layout.fillWidth: true
                                }
                            }
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: 44
                                radius: 7
                                color: page.app.theme.address
                                clip: true
                                RowLayout {
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    spacing: 8
                                    Rectangle {
                                        Layout.preferredWidth: 28
                                        Layout.preferredHeight: 28
                                        radius: 6
                                        color: page.app.theme.primary
                                        Icon {
                                            anchors.centerIn: parent
                                            name: "globe"
                                            tint: page.app.theme.selectionText
                                            width: 16
                                            height: 16
                                        }
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTranslate("OrielUI", "Podgląd skali  ·  ") + Math.round(page.app.uiScale * 100) + "%"
                                        font.pixelSize: 12
                                        color: page.app.theme.ink
                                        elide: Text.ElideRight
                                    }
                                    Rectangle {
                                        Layout.preferredWidth: 46
                                        Layout.preferredHeight: 23
                                        radius: 5
                                        color: page.app.theme.field
                                        border.color: page.app.theme.border
                                        Icon {
                                            tint: page.app.theme.ink
                                            anchors.centerIn: parent
                                            name: "plus"
                                            width: 13
                                            height: 13
                                        }
                                    }
                                }
                            }
                            SettingHint {
                                text: qsTranslate("OrielUI", "Zmienia rozmiar narzędzi przeglądarki, nie powiększenie witryn.")
                            }
                            SettingLabel {
                                text: qsTranslate("OrielUI", "Pełny ekran witryn i filmów")
                            }
                            SettingCombo {
                                id: fullscreenCombo
                                Layout.fillWidth: true
                                model: [qsTranslate("OrielUI", "Z interfejsem przeglądarki"), qsTranslate("OrielUI", "Tylko witryna / film")]
                                currentIndex: page.app.immersiveWebFullscreen ? 1 : 0
                                onActivated: function (index) {
                                    page.app.immersiveWebFullscreen = index === 1
                                }
                                delegate: OrielListItem {
                                    motionTheme: page.app.theme
                                    required property int index
                                    text: fullscreenCombo.textAt(index)
                                    width: ListView.view.width
                                    highlighted: fullscreenCombo.highlightedIndex === index
                                }
                                Accessible.name: qsTranslate("OrielUI", "Tryb pełnoekranowy witryn")
                            }
                            SettingHint {
                                text: page.app.immersiveWebFullscreen ? qsTranslate("OrielUI", "Pełny ekran ukryje karty, pasek adresu i panele. Esc przywróci układ.") : qsTranslate("OrielUI", "Pełny ekran zachowa dostęp do kart, narzędzi i Pane View. Zmiana obowiązuje przy następnym wejściu w pełny ekran.")
                            }
                        }
                    }
                }
                SectionCard {
                    id: frameSection
                    objectName: "orielSettingsSection_1"
                    visible: page.currentSection === 1
                    heading: qsTranslate("OrielUI", "Personalizacja interfejsu")
                    glyph: "oriel"
                    description: qsTranslate("OrielUI", "Kolory, tapeta i gradienty w jednym miejscu.")
                    RowLayout {
                        Layout.fillWidth: true
                        SettingHint {
                            text: qsTranslate("OrielUI", "Wybierz element w podglądzie, aby zmienić jego wygląd.")
                        }
                        ActionButton {
                            objectName: "orielOpenStudio"
                            text: qsTranslate("OrielUI", "Otwórz Casement Studio")
                            primary: true
                            onClicked: studioPopup.open()
                        }
                    }
                    Loader {
                        objectName: "orielSettingsAppearancePreview"
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.max(250, Math.min(500, width * 0.54))
                        active: frameSection.visible
                        sourceComponent: Component {
                            CasementReplica {
                                theme: page.app.theme
                                wallpaperSource: page.studioWallpaper
                                labelFor: function (key) {
                                    return page.orielTargetLabel(key)
                                }
                                onEditRequested: function (key) {
                                    page.openColorEditor(key)
                                }
                            }
                        }
                    }
                    SettingHint {
                        text: qsTranslate("OrielUI", "Zmiana jest widoczna od razu. Tekst i kolorowe ikony automatycznie dopasowują kontrast. Motyw jasny lub ciemny nadal określa pozostałe powierzchnie. Gradient nie zastępuje tapety.")
                    }
                }
                SectionCard {
                    id: searchSection
                    objectName: "orielSettingsSection_2"
                    visible: page.currentSection === 2
                    heading: qsTranslate("OrielUI", "Wyszukiwanie i uruchamianie")
                    glyph: "search"
                    description: qsTranslate("OrielUI", "Wyszukiwarka, strona domowa i ostatnia sesja.")
                    GridLayout {
                        Layout.fillWidth: true
                        columns: width >= 640 ? 2 : 1
                        columnSpacing: 20
                        rowSpacing: 20
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Wyszukiwarka")
                            SettingLabel {
                                text: qsTranslate("OrielUI", "Domyślna wyszukiwarka")
                            }
                            SettingCombo {
                                id: engine
                                Layout.fillWidth: true
                                textRole: "label"
                                valueRole: "key"
                                model: [
                                    {
                                        label: "DuckDuckGo",
                                        key: "duckduckgo"
                                    },
                                    {
                                        label: "Google",
                                        key: "google"
                                    },
                                    {
                                        label: "Brave",
                                        key: "brave"
                                    },
                                    {
                                        label: "Startpage",
                                        key: "startpage"
                                    }
                                ]
                                currentIndex: model.findIndex(function (e) {
                                    return e.key === page.app.state.settings.search_engine
                                })
                                onActivated: page.app.act("settings", {
                                    patch: {
                                        search_engine: currentValue
                                    }
                                })
                                Accessible.name: qsTranslate("OrielUI", "Domyślna wyszukiwarka")
                                delegate: OrielListItem {
                                    motionTheme: page.app.theme
                                    required property int index
                                    width: ListView.view.width
                                    text: engine.textAt(index)
                                    highlighted: engine.highlightedIndex === index
                                }
                            }
                        }
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Rozpoczynanie przeglądania")
                            SettingLabel {
                                text: qsTranslate("OrielUI", "Strona domowa")
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                TextField {
                                    id: homePage
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 65
                                    implicitHeight: 36
                                    selectByMouse: true
                                    color: page.app.theme.ink
                                    selectionColor: page.app.theme.selectionFill
                                    selectedTextColor: page.app.theme.selectionText
                                    Accessible.name: qsTranslate("OrielUI", "Adres strony domowej")
                                    onTextEdited: {
                                        page.editProfile = page.app.state.active_profile
                                        page.homeDirty = true
                                    }
                                    onAccepted: page.saveHome()
                                    background: Rectangle {
                                        radius: 7
                                        color: page.app.theme.field
                                        border.width: homePage.activeFocus ? 2 : 1
                                        border.color: homePage.activeFocus ? page.app.theme.accent : page.app.theme.border
                                    }
                                    Binding {
                                        target: homePage
                                        property: "text"
                                        value: page.app.state.settings.home_page || "oriel://newtab"
                                        when: !page.homeDirty
                                        restoreMode: Binding.RestoreNone
                                    }
                                }
                                ActionButton {
                                    text: qsTranslate("OrielUI", "Zapisz")
                                    primary: true
                                    onClicked: page.saveHome()
                                }
                            }
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Przywracaj karty z ostatniej sesji")
                                checked: page.app.state.settings.restore_session !== false
                                onToggled: page.app.act("settings", {
                                    patch: {
                                        restore_session: checked
                                    }
                                })
                            }
                        }
                    }
                }
                SectionCard {
                    id: privacySection
                    objectName: "orielSettingsSection_3"
                    visible: page.currentSection === 3
                    heading: qsTranslate("OrielUI", "Prywatność i logowanie")
                    glyph: "key"
                    description: qsTranslate("OrielUI", "Kontroluj historię i automatyczne uzupełnianie danych.")
                    GridLayout {
                        Layout.fillWidth: true
                        columns: width >= 640 ? 2 : 1
                        columnSpacing: 20
                        rowSpacing: 20
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Historia przeglądania")
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Zapisuj historię odwiedzanych stron")
                                checked: page.app.state.settings.record_history !== false
                                onToggled: page.app.act("settings", {
                                    patch: {
                                        record_history: checked
                                    }
                                })
                            }
                            SettingHint {
                                text: qsTranslate("OrielUI", "Karty prywatne korzystają z oddzielnych danych w pamięci i nie trafiają do zapisanej historii ani sesji.")
                            }
                            ActionButton {
                                text: qsTranslate("OrielUI", "Wyczyść historię…")
                                onClicked: page.app.dialogs.clearHistory()
                            }
                        }
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Hasła i autouzupełnianie")
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Proponuj zapisywanie haseł po zalogowaniu")
                                checked: page.app.offerPasswordsEnabled
                                onToggled: page.app.offerPasswordsEnabled = checked
                            }
                            SettingHint {
                                text: qsTranslate("OrielUI", "Tylko zwykłe karty HTTPS. Wykrywa także formularze osadzone w ramkach. Każdy zapis lub zmiana wymaga zgody.")
                            }
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Automatycznie wypełniaj zapisane loginy i hasła")
                                checked: page.app.autoFillEnabled
                                onToggled: page.app.autoFillEnabled = checked
                            }
                            SettingHint {
                                text: qsTranslate("OrielUI", "Tylko w odblokowanym sejfie. Przy wielu kontach lub formularzu z innej domeny wybierz konto w powiadomieniu Oriela. Nie wysyła formularzy.")
                            }
                        }
                    }
                }
                SectionCard {
                    id: shieldSection
                    objectName: "orielSettingsSection_4"
                    visible: page.currentSection === 4
                    heading: "Oriel Privacy Shield"
                    glyph: "shield"
                    description: qsTranslate("OrielUI", "Ochrona działa lokalnie, bez przesyłania historii do zewnętrznych usług.")
                    GridLayout {
                        Layout.fillWidth: true
                        columns: width >= 640 ? 2 : 1
                        columnSpacing: 20
                        rowSpacing: 20
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Blokowanie zawartości")
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Blokuj reklamy z listy znanych domen")
                                checked: page.app.blockAds
                                onToggled: page.app.blockAds = checked
                            }
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Blokuj znane trackery")
                                checked: page.app.blockTrackers
                                onToggled: page.app.blockTrackers = checked
                            }
                        }
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Dane sieciowe")
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Ogranicz ujawnianie lokalnych adresów IP przez WebRTC")
                                checked: page.app.limitFingerprint
                                onToggled: page.app.limitFingerprint = checked
                            }
                            SettingHint {
                                text: qsTranslate("OrielUI", "Nawigacja, pobrania, czcionki i style omijają filtr domen. Odczyt Canvas pozostaje dostępny, aby dokumenty i grafika działały poprawnie. Ta ochrona nie zapewnia anonimowości.")
                            }
                        }
                    }
                }
                SectionCard {
                    id: performanceSection
                    objectName: "orielSettingsSection_5"
                    visible: page.currentSection === 5
                    heading: qsTranslate("OrielUI", "Wydajność")
                    glyph: "moon"
                    description: qsTranslate("OrielUI", "Ogranicz pracę nieużywanych kart w tle.")
                    GridLayout {
                        Layout.fillWidth: true
                        columns: width >= 640 ? 2 : 1
                        columnSpacing: 20
                        rowSpacing: 20
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Karty w tle")
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Inteligentnie usypiaj karty")
                                checked: page.app.smartSleep
                                onToggled: page.app.smartSleep = checked
                            }
                            SettingHint {
                                text: qsTranslate("OrielUI", "Po dwóch minutach bezczynności przeglądarka może wstrzymać kartę, jeśli pozwala na to silnik. Widoczne strony, filmy PiP, dźwięk i aktywne pobrania są chronione. Karty nie są usuwane z pamięci.")
                            }
                            SettingToggle {
                                text: "Deep Sleep"
                                enabled: page.app.smartSleep
                                checked: page.app.deepSleep
                                onToggled: page.app.deepSleep = checked
                            }
                            SettingHint {
                                text: qsTranslate("OrielUI", "Deep Sleep zwalnia pamięć nieużywanych kart po około 10 minutach lub wcześniej przy presji pamięci. Powrót do karty przeładuje stronę i może utracić niezapisany stan.")
                            }
                        }
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Zasoby i multimedia")
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Adaptacyjne zarządzanie pamięcią")
                                checked: page.app.adaptiveMemory
                                onToggled: page.app.adaptiveMemory = checked
                            }
                            SettingHint {
                                text: qsTranslate("OrielUI", "Przy presji pamięci zwalnia nieużywane zasoby interfejsu i przyspiesza Deep Sleep, jeśli jest włączony.")
                            }
                            SettingToggle {
                                text: qsTranslate("OrielUI", "Odtwarzaj multimedia dopiero po interakcji")
                                checked: page.app.siteMediaSaver
                                onToggled: page.app.siteMediaSaver = checked
                            }
                        }
                    }
                }
                SectionCard {
                    id: downloadSection
                    objectName: "orielSettingsSection_6"
                    visible: page.currentSection === 6
                    heading: qsTranslate("OrielUI", "Pobieranie")
                    glyph: "download"
                    description: qsTranslate("OrielUI", "Miejsce zapisu pobieranych plików.")
                    GridLayout {
                        Layout.fillWidth: true
                        columns: width >= 640 ? 2 : 1
                        columnSpacing: 20
                        rowSpacing: 20
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Miejsce zapisu")
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: folderPath.implicitHeight + 20
                                color: page.app.theme.subtle
                                radius: 7
                                Text {
                                    id: folderPath
                                    x: 10
                                    y: 10
                                    width: parent.width - 20
                                    text: page.app.state.settings.download_directory || qsTranslate("OrielUI", "Systemowy folder Pobrane")
                                    textFormat: Text.PlainText
                                    color: page.app.theme.ink
                                    font.pixelSize: 13
                                    wrapMode: Text.WrapAnywhere
                                }
                            }
                            ActionButton {
                                text: qsTranslate("OrielUI", "Wybierz folder…")
                                onClicked: page.app.dialogs.chooseDownloadFolder()
                            }
                            ActionButton {
                                text: qsTranslate("OrielUI", "Przywróć domyślny")
                                enabled: !!page.app.state.settings.download_directory
                                onClicked: page.app.act("settings", {
                                    patch: {
                                        download_directory: ""
                                    }
                                })
                            }
                        }
                    }
                }
                SectionCard {
                    id: profilesSection
                    objectName: "orielSettingsSection_7"
                    visible: page.currentSection === 7
                    heading: qsTranslate("OrielUI", "Profile i przestrzenie")
                    glyph: "panes"
                    description: qsTranslate("OrielUI", "Rozdziel swoje zadania i dane przeglądania.")
                    GridLayout {
                        Layout.fillWidth: true
                        columns: width >= 640 ? 2 : 1
                        columnSpacing: 20
                        rowSpacing: 20
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Tożsamość profilu")
                            SettingLabel {
                                text: qsTranslate("OrielUI", "Aktywny profil: ") + page.app.profileName()
                                textFormat: Text.PlainText
                            }
                            SettingLabel {
                                text: qsTranslate("OrielUI", "Nazwa profilu")
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                TextField {
                                    id: profileNameEdit
                                    Layout.fillWidth: true
                                    Layout.minimumWidth: 60
                                    implicitHeight: 36
                                    color: page.app.theme.ink
                                    selectByMouse: true
                                    maximumLength: 128
                                    selectionColor: page.app.theme.selectionFill
                                    selectedTextColor: page.app.theme.selectionText
                                    Accessible.name: qsTranslate("OrielUI", "Nazwa aktywnego profilu")
                                    onTextEdited: {
                                        page.profileNameTarget = page.app.state.active_profile
                                        page.profileNameDirty = true
                                    }
                                    onAccepted: page.saveProfileName()
                                    background: Rectangle {
                                        radius: 7
                                        color: page.app.theme.field
                                        border.width: profileNameEdit.activeFocus ? 2 : 1
                                        border.color: profileNameEdit.activeFocus ? page.app.theme.accent : page.app.theme.border
                                    }
                                    Binding {
                                        target: profileNameEdit
                                        property: "text"
                                        value: page.app.profileName()
                                        when: !page.profileNameDirty
                                        restoreMode: Binding.RestoreNone
                                    }
                                }
                                ActionButton {
                                    text: qsTranslate("OrielUI", "Zapisz")
                                    primary: true
                                    enabled: page.profileNameDirty && !!profileNameEdit.text.trim()
                                    onClicked: page.saveProfileName()
                                }
                            }
                            SettingLabel {
                                text: qsTranslate("OrielUI", "Zdjęcie profilowe")
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 10
                                ProfileAvatar {
                                    app: page.app
                                    profileId: page.app.state.active_profile || ""
                                    profileName: page.app.profileName()
                                    Layout.preferredWidth: 48
                                    Layout.preferredHeight: 48
                                }
                                ActionButton {
                                    text: qsTranslate("OrielUI", "Wybierz…")
                                    onClicked: appearanceEditor.choose("avatar")
                                }
                                ActionButton {
                                    text: qsTranslate("OrielUI", "Usuń")
                                    enabled: !!String(page.app.appearanceAsset(page.app.state.active_profile, "avatar"))
                                    onClicked: appearanceEditor.resetAsset("avatar")
                                }
                                Item {
                                    Layout.fillWidth: true
                                }
                            }
                            SettingHint {
                                text: qsTranslate("OrielUI", "Nazwa i zdjęcie nie zmieniają identyfikatora profilu, historii, ciasteczek ani sejfu.")
                            }
                        }
                        SettingsGroup {
                            theme: page.app.theme
                            heading: qsTranslate("OrielUI", "Profile i przestrzenie")
                            SettingHint {
                                text: qsTranslate("OrielUI", "Przestrzeń: ") + page.app.spaceName()
                            }
                            ActionButton {
                                text: qsTranslate("OrielUI", "Nowy profil…")
                                onClicked: page.app.dialogs.createProfile()
                            }
                            ActionButton {
                                text: qsTranslate("OrielUI", "Nowa przestrzeń…")
                                onClicked: page.app.dialogs.createSpace()
                            }
                        }
                    }
                }
                Item {
                    Layout.preferredHeight: 18
                }
            }
        }
    }

    Popup {
        id: studioPopup
        objectName: "orielCasementStudio"
        parent: Overlay.overlay
        anchors.centerIn: parent
        width: Math.max(1, Math.min(1580, parent ? parent.width - 24 : 1280))
        height: Math.max(1, Math.min(980, parent ? parent.height - 24 : 820))
        readonly property bool wideStudio: availableWidth >= 1120
        popupType: Popup.Item
        modal: true
        focus: true
        padding: width >= 800 ? 20 : 12
        closePolicy: Popup.CloseOnEscape
        enter: PopupFade {
            motionTheme: page.app.theme
            zooming: true
        }
        exit: PopupFade {
            motionTheme: page.app.theme
            entering: false
            zooming: true
        }
        palette.window: page.app.theme.card
        palette.windowText: page.app.theme.ink
        palette.text: page.app.theme.ink
        palette.base: page.app.theme.field
        palette.highlight: page.app.theme.selectionFill
        palette.highlightedText: page.app.theme.selectionText
        background: Rectangle {
            color: page.app.theme.paper
            radius: 14
            border.color: page.app.theme.border
            border.width: 1
        }
        onClosed: {
            frameColorPalette.cancelChoice()
            colorHexEdit.dirty = false
        }
        contentItem: ColumnLayout {
            spacing: 14
            RowLayout {
                Layout.fillWidth: true
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    Text {
                        text: "Casement Studio"
                        color: page.app.theme.ink
                        font.pixelSize: 24
                        font.weight: Font.DemiBold
                    }
                    SettingHint {
                        text: qsTranslate("OrielUI", "Wybierz element z listy albo kliknij go w podglądzie.")
                    }
                }
                ActionButton {
                    objectName: "orielStudioDone"
                    text: qsTranslate("OrielUI", "Gotowe")
                    primary: true
                    onClicked: studioPopup.close()
                }
            }
            GridLayout {
                id: studioPresetBar
                Layout.fillWidth: true
                columns: width >= 980 ? 3 : width >= 620 ? 2 : 1
                columnSpacing: 20
                rowSpacing: 10
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 2
                    spacing: 4
                    SettingLabel {
                        text: qsTranslate("OrielUI", "Kolekcja gradientowa")
                    }
                    SettingCombo {
                        objectName: "orielStudioPreset"
                        Layout.fillWidth: true
                        textRole: "label"
                        valueRole: "key"
                        model: [
                            {
                                label: qsTranslate("OrielUI", "Wyłącz preset"),
                                key: ""
                            }
                        ].concat(page.app.theme.orielColorPresets, [
                            {
                                label: "Casement Studio",
                                key: "casement-studio"
                            }
                        ])
                        currentIndex: model.findIndex(function (e) {
                            return e.key === page.app.orielColorPreset
                        })
                        onActivated: {
                            if (currentValue === "")
                                page.app.orielColorPreset = ""
                            else {
                                page.applyColorPreset(currentValue)
                                if (currentValue === "casement-studio")
                                    page.app.orielSetGradientArea("frame", true, page.app.theme.orielAreaStrength("frame") > 0 ? undefined : 0.70)
                            }
                        }
                        Accessible.name: qsTranslate("OrielUI", "Kolekcja gradientowa")
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 2
                    spacing: 4
                    SettingLabel {
                        text: qsTranslate("OrielUI", "Własna paleta gradientu")
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Repeater {
                            model: 4
                            delegate: MockArea {
                                required property int index
                                targetKey: "studio" + index
                                text: String(index + 1)
                                Accessible.name: qsTranslate("OrielUI", "Kolor ") + (index + 1)
                                surfaceColor: page.app.theme.orielStudioPalette[index]
                                Layout.fillWidth: true
                                Layout.preferredHeight: 40
                            }
                        }
                    }
                }
                GridLayout {
                    Layout.fillWidth: true
                    Layout.preferredWidth: 2
                    Layout.columnSpan: studioPresetBar.columns === 2 ? 2 : 1
                    columns: studioPresetBar.columns === 2 ? 2 : 1
                    columnSpacing: 8
                    rowSpacing: 4
                    ActionButton {
                        text: qsTranslate("OrielUI", "Wyłącz wszystkie gradienty")
                        Layout.fillWidth: true
                        implicitHeight: 30
                        enabled: !!page.app.theme.orielGradientPalette && page.app.theme.orielGradientLocations.some(function (key) {
                            return page.app.theme.orielGradientSelected(key)
                        })
                        onClicked: page.app.orielDisableGradients()
                    }
                    ActionButton {
                        text: qsTranslate("OrielUI", "Resetuj wszystkie kolory pasków")
                        Layout.fillWidth: true
                        implicitHeight: 30
                        onClicked: {
                            for (const target of ["tabs", "active", "toolbar", "address"])
                                page.app.orielSetChromeOverride(target, "")
                        }
                    }
                }
            }
            SettingCombo {
                objectName: "orielStudioCompactSurface"
                Layout.fillWidth: true
                visible: !studioPopup.wideStudio
                model: page.studioTargets.map(function (key) {
                    return page.orielTargetLabel(key)
                })
                currentIndex: page.studioTargets.indexOf(page.orielColorTarget)
                displayText: page.orielTargetLabel(page.orielColorTarget)
                Accessible.name: qsTranslate("OrielUI", "Edytowany element")
                onActivated: function (index) {
                    page.openColorEditor(page.studioTargets[index])
                }
            }
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 1
                color: page.app.theme.divider
            }
            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 20
                CasementSurfaceList {
                    Layout.preferredWidth: 200
                    Layout.fillHeight: true
                    visible: studioPopup.wideStudio
                    theme: page.app.theme
                    selectedTarget: page.orielColorTarget
                    labelFor: function (key) {
                        return page.orielTargetLabel(key)
                    }
                    colorFor: function (key) {
                        return page.orielTargetColor(key)
                    }
                    onTargetSelected: function (key) {
                        page.openColorEditor(key)
                    }
                }
                Flickable {
                    id: studioScroll
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    contentWidth: width
                    contentHeight: studioBody.implicitHeight
                    clip: true
                    acceptedButtons: Qt.NoButton
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                    }
                    GridLayout {
                        id: studioBody
                        width: Math.max(1, studioScroll.width - 12)
                        columns: width >= 720 ? 2 : 1
                        columnSpacing: 20
                        rowSpacing: 16
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 3
                            Layout.alignment: Qt.AlignTop
                            spacing: 10
                            SettingLabel {
                                text: qsTranslate("OrielUI", "Podgląd na żywo")
                            }
                            Loader {
                                id: replicaLoader
                                objectName: "orielStudioReplicaLoader"
                                Layout.fillWidth: true
                                Layout.preferredHeight: studioBody.columns === 1 ? Math.max(170, Math.min(240, width * 0.40)) : Math.max(220, Math.min(480, width * 0.64))
                                active: studioPopup.visible
                                sourceComponent: Component {
                                    CasementReplica {
                                        theme: page.app.theme
                                        selectedTarget: page.orielColorTarget
                                        wallpaperSource: page.studioWallpaper
                                        labelFor: function (key) {
                                            return page.orielTargetLabel(key)
                                        }
                                        onEditRequested: function (key) {
                                            page.openColorEditor(key)
                                        }
                                    }
                                }
                            }
                            SettingHint {
                                text: qsTranslate("OrielUI", "Kolory i tapeta odpowiadają bieżącemu wyglądowi przeglądarki.")
                            }
                        }
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredWidth: 2
                            Layout.preferredHeight: studioBody.columns === 2 ? Math.max(400, studioScroll.height) : (page.orielColorTarget === "wallpaper" ? wallpaperBody.implicitHeight : colorBody.implicitHeight) + 100
                            color: page.app.theme.card
                            radius: 10
                            border.color: page.app.theme.border
                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 16
                                spacing: 10
                                Text {
                                    text: qsTranslate("OrielUI", "Edytowany element")
                                    color: page.app.theme.muted
                                    font.pixelSize: 12
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 10
                                    Rectangle {
                                        Layout.preferredWidth: 28
                                        Layout.preferredHeight: 28
                                        color: page.orielTargetColor()
                                        radius: 7
                                        border.color: page.app.theme.border
                                    }
                                    Text {
                                        objectName: "orielStudioInspectorHeading"
                                        Layout.fillWidth: true
                                        text: page.orielTargetLabel(page.orielColorTarget)
                                        color: page.app.theme.ink
                                        font.pixelSize: 18
                                        font.weight: Font.DemiBold
                                        wrapMode: Text.WordWrap
                                    }
                                }
                                Flickable {
                                    id: colorScroll
                                    objectName: "orielStudioColorEditor"
                                    visible: page.orielColorTarget !== "wallpaper"
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    contentWidth: width
                                    contentHeight: colorBody.implicitHeight
                                    clip: true
                                    boundsBehavior: Flickable.StopAtBounds
                                    ScrollBar.vertical: ScrollBar {
                                        policy: ScrollBar.AsNeeded
                                    }
                                    ColumnLayout {
                                        id: colorBody
                                        width: Math.max(1, colorScroll.width - 12)
                                        spacing: 10
                                        SettingToggle {
                                            id: shadeToggle
                                            objectName: "orielShadeToggle"
                                            visible: page.orielColorTarget === "shade"
                                            text: qsTranslate("OrielUI", "Przyciemnienie tapety")
                                            checked: page.app.orielShadeEnabled
                                            onToggled: page.app.orielShadeEnabled = checked
                                        }
                                        SettingLabel {
                                            visible: shadeToggle.visible
                                            text: qsTranslate("OrielUI", "Intensywność: ") + Math.round(shadeStrength.value * 100) + "%"
                                        }
                                        Slider {
                                            id: shadeStrength
                                            objectName: "orielShadeStrength"
                                            visible: shadeToggle.visible
                                            enabled: shadeToggle.checked
                                            Layout.fillWidth: true
                                            from: 0
                                            to: 1
                                            stepSize: 0.01
                                            value: page.app.orielShadeOpacity
                                            onMoved: page.app.orielShadeOpacity = value
                                            Accessible.name: qsTranslate("OrielUI", "Intensywność: ") + qsTranslate("OrielUI", "Przyciemnienie tapety")
                                            palette.highlight: page.app.theme.primary
                                        }
                                        Flow {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: implicitHeight
                                            spacing: 6
                                            Repeater {
                                                model: ["#202020", "#192D49", "#44576C", "#214C49", "#324B39", "#4D365C", "#673A48", "#A55E44", "#E9DFC8", "#C5CBD4"]
                                                delegate: Button {
                                                    id: swatch
                                                    required property string modelData
                                                    readonly property bool chosen: page.app.orielChromeOverride(page.orielColorTarget).toUpperCase() === modelData
                                                    width: 28
                                                    height: 28
                                                    padding: 4
                                                    hoverEnabled: true
                                                    Accessible.name: qsTranslate("OrielUI", "Kolor ") + modelData
                                                    ToolTip.visible: hovered && !down
                                                    ToolTip.text: modelData
                                                    onClicked: {
                                                        colorHexEdit.dirty = false
                                                        page.orielApplyTargetColor(modelData)
                                                    }
                                                    background: Rectangle {
                                                        radius: 9
                                                        color: page.app.theme.card
                                                        border.width: swatch.chosen || swatch.visualFocus ? 2 : 1
                                                        border.color: swatch.chosen || swatch.visualFocus || swatch.hovered ? page.app.theme.accent : page.app.theme.border
                                                    }
                                                    contentItem: Rectangle {
                                                        color: swatch.modelData
                                                        radius: 6
                                                        Icon {
                                                            visible: swatch.chosen
                                                            name: "check"
                                                            width: 15
                                                            height: 15
                                                            anchors.centerIn: parent
                                                            tint: page.app.theme.readableOn(Qt.rgba(1, 1, 1, 1), parent.color)
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        SettingLabel {
                                            text: qsTranslate("OrielUI", "Wybierz własny kolor")
                                        }
                                        Item {
                                            id: frameColorPalette
                                            Layout.fillWidth: true
                                            implicitHeight: paletteLayout.implicitHeight
                                            property real hue: 0.6
                                            property real saturation: 0.5
                                            property real brightness: 0.5
                                            property string editing: ""
                                            property string savedPreview: ""
                                            readonly property color chosenColor: Qt.hsva(hue, saturation, brightness, 1)
                                            function clampChannel(n) {
                                                return Math.max(0, Math.min(1, n))
                                            }
                                            function syncFromShell() {
                                                if (editing)
                                                    return
                                                const c = page.orielTargetColor()
                                                if (c.hsvHue >= 0)
                                                    hue = c.hsvHue
                                                saturation = c.hsvSaturation
                                                brightness = c.hsvValue
                                            }
                                            function beginChoice(owner) {
                                                if (editing === owner)
                                                    return
                                                if (editing)
                                                    cancelChoice()
                                                syncFromShell()
                                                savedPreview = page.app.frameColorPreview
                                                colorHexEdit.dirty = false
                                                editing = owner
                                            }
                                            function flushPreview() {
                                                previewClock.stop()
                                                if (!editing)
                                                    return
                                                const hex = page.app.theme.colorHex(chosenColor)
                                                const studioIndex = page.app.orielStudioIndex(page.orielColorTarget)
                                                if (studioIndex >= 0) {
                                                    page.app.orielSetStudioColor(studioIndex, hex, true)
                                                } else if (page.orielColorTarget === "frame") {
                                                    if (page.app.frameColorPreview !== hex)
                                                        page.app.frameColorPreview = hex
                                                } else {
                                                    page.app.orielPreviewTarget = page.orielColorTarget
                                                    page.app.orielPreviewColor = hex
                                                }
                                            }
                                            function queuePreview() {
                                                if (editing && !previewClock.running)
                                                    previewClock.start()
                                            }
                                            function chooseAt(x, y) {
                                                saturation = clampChannel(x / Math.max(1, colorPlane.width))
                                                brightness = 1 - clampChannel(y / Math.max(1, colorPlane.height))
                                                queuePreview()
                                            }
                                            function finishChoice() {
                                                if (!editing)
                                                    return
                                                previewClock.stop()
                                                const hex = page.app.theme.colorHex(chosenColor)
                                                page.orielApplyTargetColor(hex)
                                                editing = ""
                                                savedPreview = ""
                                                syncFromShell()
                                            }
                                            function cancelChoice() {
                                                if (!editing)
                                                    return
                                                previewClock.stop()
                                                page.app.frameColorPreview = savedPreview
                                                page.app.orielStudioPreview = ""
                                                page.app.orielClearChromePreview()
                                                editing = ""
                                                savedPreview = ""
                                                syncFromShell()
                                            }
                                            Component.onCompleted: syncFromShell()
                                            Connections {
                                                target: page.app.theme
                                                function onShellChanged() {
                                                    frameColorPalette.syncFromShell()
                                                }
                                                function onOrielStudioPaletteChanged() {
                                                    frameColorPalette.syncFromShell()
                                                }
                                                function onOrielTabsColorChanged() {
                                                    frameColorPalette.syncFromShell()
                                                }
                                                function onOrielActiveTabColorChanged() {
                                                    frameColorPalette.syncFromShell()
                                                }
                                                function onOrielToolbarColorChanged() {
                                                    frameColorPalette.syncFromShell()
                                                }
                                                function onOrielAddressColorChanged() {
                                                    frameColorPalette.syncFromShell()
                                                }
                                                function onOrielHomeColorChanged() {
                                                    frameColorPalette.syncFromShell()
                                                }
                                                function onOrielAccentSeedChanged() {
                                                    frameColorPalette.syncFromShell()
                                                }
                                                function onOrielTabTextSeedChanged() {
                                                    frameColorPalette.syncFromShell()
                                                }
                                                function onWallpaperShadeChanged() {
                                                    frameColorPalette.syncFromShell()
                                                }
                                            }
                                            Timer {
                                                id: previewClock
                                                interval: 16
                                                repeat: false
                                                onTriggered: frameColorPalette.flushPreview()
                                            }
                                            ColumnLayout {
                                                id: paletteLayout
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.top: parent.top
                                                spacing: 9
                                                Rectangle {
                                                    id: colorPlane
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: Math.max(150, Math.min(240, colorScroll.width * 0.56, studioBody.columns === 2 ? studioScroll.height - 350 : 240))
                                                    radius: 8
                                                    clip: true
                                                    activeFocusOnTab: true
                                                    Accessible.role: Accessible.Slider
                                                    Accessible.name: qsTranslate("OrielUI", "Nasycenie i jasność wybranego koloru")
                                                    Accessible.description: qsTranslate("OrielUI", "Strzałki w lewo i prawo zmieniają nasycenie, w górę i dół jasność.")
                                                    gradient: Gradient {
                                                        orientation: Gradient.Horizontal
                                                        GradientStop {
                                                            position: 0
                                                            color: "white"
                                                        }
                                                        GradientStop {
                                                            position: 1
                                                            color: Qt.hsva(frameColorPalette.hue, 1, 1, 1)
                                                        }
                                                    }
                                                    Rectangle {
                                                        anchors.fill: parent
                                                        radius: parent.radius
                                                        gradient: Gradient {
                                                            GradientStop {
                                                                position: 0
                                                                color: "#00000000"
                                                            }
                                                            GradientStop {
                                                                position: 1
                                                                color: "#FF000000"
                                                            }
                                                        }
                                                    }
                                                    Rectangle {
                                                        x: frameColorPalette.saturation * colorPlane.width - width / 2
                                                        y: (1 - frameColorPalette.brightness) * colorPlane.height - height / 2
                                                        width: 15
                                                        height: 15
                                                        radius: 8
                                                        color: frameColorPalette.chosenColor
                                                        border.width: 2
                                                        border.color: "white"
                                                        Rectangle {
                                                            anchors.fill: parent
                                                            anchors.margins: 2
                                                            radius: 5
                                                            color: "transparent"
                                                            border.width: 1
                                                            border.color: "#99000000"
                                                        }
                                                    }
                                                    Rectangle {
                                                        anchors.fill: parent
                                                        radius: parent.radius
                                                        color: "transparent"
                                                        border.width: colorPlane.activeFocus ? 2 : 1
                                                        border.color: colorPlane.activeFocus ? page.app.theme.accent : page.app.theme.border
                                                    }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        acceptedButtons: Qt.LeftButton
                                                        preventStealing: true
                                                        cursorShape: Qt.CrossCursor
                                                        onPressed: function (mouse) {
                                                            colorPlane.forceActiveFocus()
                                                            frameColorPalette.beginChoice("plane")
                                                            frameColorPalette.chooseAt(mouse.x, mouse.y)
                                                        }
                                                        onPositionChanged: function (mouse) {
                                                            if (pressed && frameColorPalette.editing === "plane")
                                                                frameColorPalette.chooseAt(mouse.x, mouse.y)
                                                        }
                                                        onReleased: function (mouse) {
                                                            if (frameColorPalette.editing !== "plane")
                                                                return
                                                            frameColorPalette.chooseAt(mouse.x, mouse.y)
                                                            frameColorPalette.finishChoice()
                                                        }
                                                        onCanceled: if (frameColorPalette.editing === "plane")
                                                            frameColorPalette.cancelChoice()
                                                    }
                                                    Keys.onPressed: function (event) {
                                                        if (event.key === Qt.Key_Escape && frameColorPalette.editing) {
                                                            frameColorPalette.cancelChoice()
                                                            event.accepted = true
                                                            return
                                                        }
                                                        if ([Qt.Key_Left, Qt.Key_Right, Qt.Key_Up, Qt.Key_Down].indexOf(event.key) < 0)
                                                            return
                                                        frameColorPalette.beginChoice("keyboard")
                                                        const step = event.modifiers & Qt.ShiftModifier ? 0.1 : 0.02
                                                        if (event.key === Qt.Key_Left)
                                                            frameColorPalette.saturation = frameColorPalette.clampChannel(frameColorPalette.saturation - step)
                                                        if (event.key === Qt.Key_Right)
                                                            frameColorPalette.saturation = frameColorPalette.clampChannel(frameColorPalette.saturation + step)
                                                        if (event.key === Qt.Key_Up)
                                                            frameColorPalette.brightness = frameColorPalette.clampChannel(frameColorPalette.brightness + step)
                                                        if (event.key === Qt.Key_Down)
                                                            frameColorPalette.brightness = frameColorPalette.clampChannel(frameColorPalette.brightness - step)
                                                        frameColorPalette.finishChoice()
                                                        event.accepted = true
                                                    }
                                                }
                                                Slider {
                                                    id: hueSlider
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 29
                                                    from: 0
                                                    to: 1
                                                    stepSize: 0.005
                                                    live: true
                                                    leftPadding: 8
                                                    rightPadding: 8
                                                    Accessible.name: qsTranslate("OrielUI", "Odcień wybranego koloru")
                                                    Binding {
                                                        target: hueSlider
                                                        property: "value"
                                                        value: frameColorPalette.hue
                                                        when: !hueSlider.pressed
                                                        restoreMode: Binding.RestoreNone
                                                    }
                                                    onPressedChanged: {
                                                        if (pressed)
                                                            frameColorPalette.beginChoice("hue")
                                                        else if (frameColorPalette.editing === "hue") {
                                                            frameColorPalette.hue = frameColorPalette.clampChannel(value)
                                                            frameColorPalette.finishChoice()
                                                        }
                                                    }
                                                    onMoved: {
                                                        if (pressed) {
                                                            frameColorPalette.beginChoice("hue")
                                                            frameColorPalette.hue = frameColorPalette.clampChannel(value)
                                                            frameColorPalette.queuePreview()
                                                        } else {
                                                            const chosenHue = value
                                                            frameColorPalette.beginChoice("keyboard")
                                                            frameColorPalette.hue = frameColorPalette.clampChannel(chosenHue)
                                                            frameColorPalette.finishChoice()
                                                        }
                                                    }
                                                    Keys.onEscapePressed: if (frameColorPalette.editing === "hue")
                                                        frameColorPalette.cancelChoice()
                                                    background: Rectangle {
                                                        x: hueSlider.leftPadding
                                                        y: (hueSlider.height - height) / 2
                                                        width: hueSlider.availableWidth
                                                        height: 12
                                                        radius: 6
                                                        gradient: Gradient {
                                                            orientation: Gradient.Horizontal
                                                            GradientStop {
                                                                position: 0
                                                                color: "#FF0000"
                                                            }
                                                            GradientStop {
                                                                position: 1 / 6
                                                                color: "#FFFF00"
                                                            }
                                                            GradientStop {
                                                                position: 2 / 6
                                                                color: "#00FF00"
                                                            }
                                                            GradientStop {
                                                                position: 3 / 6
                                                                color: "#00FFFF"
                                                            }
                                                            GradientStop {
                                                                position: 4 / 6
                                                                color: "#0000FF"
                                                            }
                                                            GradientStop {
                                                                position: 5 / 6
                                                                color: "#FF00FF"
                                                            }
                                                            GradientStop {
                                                                position: 1
                                                                color: "#FF0000"
                                                            }
                                                        }
                                                    }
                                                    handle: Rectangle {
                                                        x: hueSlider.leftPadding + hueSlider.visualPosition * (hueSlider.availableWidth - width)
                                                        y: (hueSlider.height - height) / 2
                                                        width: 16
                                                        height: 24
                                                        radius: 7
                                                        color: Qt.hsva(frameColorPalette.hue, 1, 1, 1)
                                                        border.width: hueSlider.activeFocus ? 3 : 2
                                                        border.color: "white"
                                                        Rectangle {
                                                            anchors.fill: parent
                                                            anchors.margins: 2
                                                            radius: 5
                                                            color: "transparent"
                                                            border.width: 1
                                                            border.color: "#88000000"
                                                        }
                                                    }
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 8
                                                    Rectangle {
                                                        Layout.preferredWidth: 29
                                                        Layout.preferredHeight: 29
                                                        radius: 7
                                                        color: page.orielTargetColor()
                                                        border.color: page.app.theme.border
                                                    }
                                                    TextField {
                                                        id: colorHexEdit
                                                        Layout.fillWidth: true
                                                        property bool dirty: false
                                                        function commit() {
                                                            if (!/^#[0-9a-fA-F]{6}$/.test(text))
                                                                return
                                                            page.orielApplyTargetColor(text)
                                                            dirty = false
                                                            frameColorPalette.syncFromShell()
                                                        }
                                                        implicitHeight: 36
                                                        maximumLength: 7
                                                        selectByMouse: true
                                                        Accessible.name: qsTranslate("OrielUI", "Wybrany kolor") + " · HEX"
                                                        placeholderText: "#RRGGBB"
                                                        color: page.app.theme.ink
                                                        Binding {
                                                            target: colorHexEdit
                                                            property: "text"
                                                            value: page.app.theme.colorHex(page.orielTargetColor())
                                                            when: !colorHexEdit.dirty
                                                            restoreMode: Binding.RestoreNone
                                                        }
                                                        onTextEdited: dirty = true
                                                        onAccepted: commit()
                                                        background: Rectangle {
                                                            radius: 7
                                                            color: page.app.theme.field
                                                            border.width: colorHexEdit.activeFocus ? 2 : 1
                                                            border.color: colorHexEdit.activeFocus ? page.app.theme.accent : page.app.theme.border
                                                        }
                                                    }
                                                    ActionButton {
                                                        text: qsTranslate("OrielUI", "Zapisz")
                                                        enabled: colorHexEdit.dirty && /^#[0-9a-fA-F]{6}$/.test(colorHexEdit.text)
                                                        onClicked: colorHexEdit.commit()
                                                    }
                                                }
                                            }
                                        }

                                        SettingToggle {
                                            id: localGradient
                                            visible: page.app.theme.orielGradientLocations.indexOf(page.orielColorTarget) >= 0
                                            enabled: !!page.app.theme.orielGradientPalette
                                            text: qsTranslate("OrielUI", "Gradient: ") + page.orielTargetLabel(page.orielColorTarget)
                                            checked: page.app.theme.orielGradientSelected(page.orielColorTarget)
                                            onToggled: page.app.orielSetGradientArea(page.orielColorTarget, checked, undefined)
                                        }
                                        SettingLabel {
                                            visible: localGradient.visible && localGradient.checked && localGradient.enabled
                                            text: qsTranslate("OrielUI", "Intensywność: ") + Math.round(localStrength.value * 100) + "%"
                                        }
                                        Slider {
                                            id: localStrength
                                            visible: localGradient.visible && localGradient.checked && localGradient.enabled
                                            enabled: localGradient.enabled
                                            Layout.fillWidth: true
                                            from: 0
                                            to: 1
                                            stepSize: 0.05
                                            value: page.app.theme.orielAreaStrength(page.orielColorTarget)
                                            onPressedChanged: if (!pressed && visible)
                                                page.app.orielSetGradientArea(page.orielColorTarget, undefined, value)
                                            onMoved: if (!pressed && visible)
                                                page.app.orielSetGradientArea(page.orielColorTarget, undefined, value)
                                            Accessible.name: qsTranslate("OrielUI", "Intensywność: ") + page.orielTargetLabel(page.orielColorTarget)
                                            palette.highlight: page.app.theme.primary
                                        }
                                        ActionButton {
                                            text: qsTranslate("OrielUI", "Resetuj kolor elementu")
                                            Layout.fillWidth: true
                                            enabled: page.app.orielChromeOverride(page.orielColorTarget) !== ""
                                            onClicked: {
                                                colorHexEdit.dirty = false
                                                page.orielApplyTargetColor("")
                                                frameColorPalette.syncFromShell()
                                            }
                                        }
                                    }
                                }
                                Flickable {
                                    id: wallpaperScroll
                                    objectName: "orielStudioWallpaperEditor"
                                    visible: page.orielColorTarget === "wallpaper"
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    contentWidth: width
                                    contentHeight: wallpaperBody.implicitHeight
                                    clip: true
                                    boundsBehavior: Flickable.StopAtBounds
                                    ScrollBar.vertical: ScrollBar {
                                        policy: ScrollBar.AsNeeded
                                    }
                                    ColumnLayout {
                                        id: wallpaperBody
                                        width: Math.max(1, wallpaperScroll.width - 12)
                                        spacing: 12
                                        SettingCombo {
                                            Layout.fillWidth: true
                                            textRole: "label"
                                            valueRole: "key"
                                            model: [
                                                {
                                                    label: qsTranslate("OrielUI", "Dopasuj do motywu"),
                                                    key: "follow"
                                                },
                                                {
                                                    label: qsTranslate("OrielUI", "Casement Valley — dzień"),
                                                    key: "day"
                                                },
                                                {
                                                    label: qsTranslate("OrielUI", "Casement Valley — noc"),
                                                    key: "night"
                                                },
                                                {
                                                    label: qsTranslate("OrielUI", "Własna tapeta"),
                                                    key: "custom"
                                                }
                                            ]
                                            currentIndex: model.findIndex(function (e) {
                                                return e.key === page.app.homeWallpaper
                                            })
                                            onActivated: page.app.homeWallpaper = currentValue
                                            Accessible.name: qsTranslate("OrielUI", "Tapeta nowej karty")
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8
                                            ActionButton {
                                                text: qsTranslate("OrielUI", "Wybierz i kadruj tapetę…")
                                                onClicked: {
                                                    studioPopup.close()
                                                    appearanceEditor.choose("wallpaper")
                                                }
                                            }
                                            ActionButton {
                                                text: qsTranslate("OrielUI", "Usuń własną")
                                                enabled: !!String(page.app.appearanceAsset(page.app.state.active_profile, "wallpaper"))
                                                onClicked: appearanceEditor.resetAsset("wallpaper")
                                            }
                                        }
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: visible ? 92 : 0
                                            visible: studioPopup.visible && page.orielColorTarget === "wallpaper" && !!String(page.app.appearanceAsset(page.app.state.active_profile, "wallpaper"))
                                            radius: 8
                                            color: page.app.theme.subtle
                                            clip: true
                                            Image {
                                                anchors.fill: parent
                                                anchors.margins: 1
                                                source: studioPopup.visible && page.orielColorTarget === "wallpaper" ? page.app.appearanceAsset(page.app.state.active_profile, "wallpaper") : ""
                                                cache: false
                                                sourceSize: Qt.size(512, 288)
                                                fillMode: Image.PreserveAspectCrop
                                                asynchronous: true
                                                smooth: true
                                            }
                                        }
                                        SettingHint {
                                            text: qsTranslate("OrielUI", "Własna tapeta jest kopią lokalną przypisaną do profilu. W trybie prywatnym pozostaje domyślne tło.")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
