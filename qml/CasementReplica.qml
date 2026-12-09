pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes

Item {
    id: replica
    required property var theme
    required property var labelFor
    property string selectedTarget: ""
    property url wallpaperSource: theme.darkMode ? "../assets/casement-valley-night.png" : "../assets/casement-valley-home.png"
    property bool interactive: true
    signal editRequested(string key)
    readonly property real unit: Math.max(0.60, Math.min(1.05, width / 620))
    readonly property real gap: 0
    readonly property real rim: Math.max(5, 7 * unit)
    readonly property real topFrame: 30 * unit
    readonly property real railWidth: 48 * unit
    readonly property real contentX: railWidth
    readonly property real contentWidth: Math.max(1, width - contentX - rim)
    readonly property real tabHeight: 32 * unit
    readonly property real toolbarHeight: 38 * unit
    readonly property real pageTop: topFrame + tabHeight + toolbarHeight
    readonly property real innerBottom: Math.max(pageTop, height - rim)
    readonly property real pageHeight: Math.max(1, innerBottom - pageTop)
    readonly property real heroHeight: Math.round(pageHeight * 0.68)
    readonly property real outerRadius: 12
    readonly property real activeBend: Math.max(0, Math.min(10 * unit, activeTab.width / 4, tabHeight / 2))
    readonly property real activeCap: Math.min(6 * unit, activeBend / 2)

    function colorFor(key) {
        switch (key) {
        case "tabs":
            return theme.orielTabsColor
        case "active":
            return theme.orielActiveTabColor
        case "toolbar":
            return theme.orielToolbarColor
        case "address":
            return theme.orielAddressColor
        case "home":
            return theme.orielHomeColor
        case "shade":
            return theme.wallpaperShade
        case "wallpaper":
            return theme.orielHomeColor
        default:
            return theme.shell
        }
    }
    function stopsFor(key) {
        switch (key) {
        case "frame":
            return theme.orielFrameStops
        case "tabs":
            return theme.orielTabsStops
        case "toolbar":
            return theme.orielToolbarStops
        case "home":
            return theme.orielHomeStops
        default:
            return [colorFor(key), colorFor(key), colorFor(key), colorFor(key), colorFor(key)]
        }
    }
    function roundedPath(x, y, w, h, radius) {
        const right = x + w, bottom = y + h, q = Math.max(0, Math.min(radius, w / 2, h / 2))
        return `M${x + q} ${y}H${right - q}Q${right} ${y} ${right} ${y + q}V${bottom - q}Q${right} ${bottom} ${right - q} ${bottom}H${x + q}Q${x} ${bottom} ${x} ${bottom - q}V${y + q}Q${x} ${y} ${x + q} ${y}Z`
    }
    function tabPath(w, h, b, c) {
        return `M0 ${h}V${c}Q0 0 ${c} 0H${w - b - c}Q${w - b} 0 ${w - b} ${c}V${h - b}C${w - b} ${h - b * 0.447715} ${w - b * 0.552285} ${h} ${w} ${h}Z`
    }
    component Region: Button {
        id: region
        required property string targetKey
        required property string outlinePath
        readonly property color surfaceColor: replica.colorFor(targetKey)
        readonly property var surfaceStops: replica.stopsFor(targetKey)
        readonly property bool selected: replica.selectedTarget === targetKey
        readonly property bool hasGradient: ["frame", "tabs", "toolbar", "home"].indexOf(targetKey) >= 0 && replica.theme.orielGradientVisible(targetKey)
        objectName: "orielStudioRegion_" + targetKey
        text: replica.labelFor(targetKey)
        Accessible.name: text
        enabled: replica.interactive
        hoverEnabled: true
        padding: 0
        implicitWidth: 0
        implicitHeight: 0
        background: Item {}
        containmentMask: vector
        onClicked: replica.editRequested(targetKey)
        contentItem: Shape {
            id: vector
            containsMode: Shape.FillContains
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                fillColor: region.surfaceColor
                fillGradient: region.hasGradient ? surfaceGradient : null
                fillRule: ShapePath.OddEvenFill
                strokeWidth: region.selected || region.visualFocus || region.hovered ? 2 : -1
                strokeColor: replica.theme.readableOn(replica.theme.accent, region.surfaceColor)
                property LinearGradient surfaceGradient: LinearGradient {
                    x1: 0
                    y1: 0
                    x2: region.width
                    y2: region.targetKey === "frame" ? region.height : 0
                    GradientStop {
                        position: 0
                        color: region.surfaceStops[0]
                    }
                    GradientStop {
                        position: 0.25
                        color: region.surfaceStops[1]
                    }
                    GradientStop {
                        position: 0.5
                        color: region.surfaceStops[2]
                    }
                    GradientStop {
                        position: 0.75
                        color: region.surfaceStops[3]
                    }
                    GradientStop {
                        position: 1
                        color: region.surfaceStops[4]
                    }
                }
                PathSvg {
                    path: region.outlinePath
                }
            }
        }
        ToolTip.visible: hovered && !down
        ToolTip.delay: 450
        ToolTip.text: text
    }
    Region {
        id: frame
        anchors.fill: parent
        targetKey: "frame"
        outlinePath: replica.roundedPath(0, 0, width, height, replica.outerRadius) + " " + replica.roundedPath(replica.contentX, replica.topFrame, replica.contentWidth, Math.max(1, height - replica.topFrame - replica.rim), 7 * replica.unit)
    }
    Row {
        x: 12 * replica.unit
        y: (replica.topFrame - height) / 2
        spacing: 5 * replica.unit
        Repeater {
            model: ["#E18475", "#DEC17C", "#8CB69A"]
            delegate: Rectangle {
                required property string modelData
                width: 7 * replica.unit
                height: width
                radius: width / 2
                color: modelData
            }
        }
    }
    Text {
        x: replica.contentX + 10
        y: (replica.topFrame - height) / 2
        text: "Oriel"
        color: replica.theme.sidebarText
        font.pixelSize: Math.max(10, 12 * replica.unit)
        font.weight: Font.DemiBold
    }
    Column {
        x: (replica.railWidth - width) / 2
        y: replica.topFrame + 14 * replica.unit
        spacing: 18 * replica.unit
        Repeater {
            model: ["oriel", "search", "bookmark", "history"]
            delegate: Icon {
                required property string modelData
                name: modelData
                tint: replica.theme.sidebarText
                width: 17 * replica.unit
                height: width
            }
        }
    }
    Region {
        id: activeTab
        z: 2
        x: replica.contentX
        y: replica.topFrame
        width: Math.min(replica.contentWidth * 0.48, 180 * replica.unit)
        height: replica.tabHeight
        targetKey: "active"
        outlinePath: replica.tabPath(width, height, replica.activeBend, replica.activeCap)
        Row {
            anchors.centerIn: parent
            spacing: 7 * replica.unit
            Icon {
                width: 13 * replica.unit
                height: width
                name: "oriel"
                tint: replica.theme.orielActiveTabTitle
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                text: qsTranslate("OrielUI", "Nowa karta")
                color: replica.theme.orielActiveTabTitle
                font.pixelSize: Math.max(9, 12 * replica.unit)
                font.weight: Font.Medium
                anchors.verticalCenter: parent.verticalCenter
            }
        }
        Rectangle {
            anchors.fill: parent
            anchors.margins: 5
            color: "transparent"
            radius: 5
            border.width: replica.selectedTarget === "tabText" ? 2 : 0
            border.color: replica.theme.readableOn(replica.theme.accent, replica.theme.orielActiveTabColor)
        }
    }
    Region {
        id: tabs
        z: 1
        x: activeTab.x + activeTab.width - replica.activeBend
        y: activeTab.y
        width: Math.max(1, replica.contentX + replica.contentWidth - x)
        height: replica.tabHeight
        targetKey: "tabs"
        outlinePath: replica.roundedPath(0, 0, width, height, 0)
        Text {
            x: replica.activeBend + 15 * replica.unit
            anchors.verticalCenter: parent.verticalCenter
            text: "oriel.browser"
            color: replica.theme.orielIdleTabTitle
            font.pixelSize: Math.max(9, 11 * replica.unit)
        }
        Icon {
            anchors.right: parent.right
            anchors.rightMargin: 12 * replica.unit
            anchors.verticalCenter: parent.verticalCenter
            name: "plus"
            tint: replica.theme.orielTabsInk
            width: 13 * replica.unit
            height: width
        }
    }
    Region {
        id: toolbar
        z: 1
        x: replica.contentX
        y: activeTab.y + activeTab.height
        width: replica.contentWidth
        height: replica.toolbarHeight
        targetKey: "toolbar"
        outlinePath: replica.roundedPath(0, 0, width, height, 0) + " " + replica.roundedPath(address.x - x, address.y - y, address.width, address.height, 5 * replica.unit)
        Row {
            x: 10 * replica.unit
            anchors.verticalCenter: parent.verticalCenter
            spacing: 10 * replica.unit
            Repeater {
                model: ["back", "reload"]
                delegate: Icon {
                    required property string modelData
                    name: modelData
                    width: 12 * replica.unit
                    height: width
                    tint: replica.theme.orielToolbarInk
                }
            }
        }
    }
    Region {
        id: address
        z: 2
        x: toolbar.x + toolbar.width * 0.20
        y: toolbar.y + (toolbar.height - height) / 2
        width: toolbar.width * 0.72
        height: 24 * replica.unit
        targetKey: "address"
        outlinePath: replica.roundedPath(0, 0, width, height, 5 * replica.unit)
        Text {
            anchors.centerIn: parent
            text: "oriel://newtab"
            font.pixelSize: Math.max(9, 11 * replica.unit)
            color: replica.theme.orielAddressInk
        }
    }
    Region {
        id: wallpaper
        z: 1
        x: replica.contentX
        y: replica.pageTop
        width: replica.contentWidth
        height: replica.heroHeight
        targetKey: "wallpaper"
        outlinePath: replica.roundedPath(0, 0, width, height, 0)
        Image {
            anchors.fill: parent
            source: replica.wallpaperSource
            sourceSize: Qt.size(900, 506)
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            smooth: true
        }
        Rectangle {
            anchors.fill: parent
            visible: replica.theme.orielShadeEnabled
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop {
                    position: 0
                    color: replica.theme.wallpaperShadeStart
                }
                GradientStop {
                    position: 1
                    color: replica.theme.wallpaperShadeEnd
                }
            }
        }
        Column {
            x: 20 * replica.unit
            anchors.verticalCenter: parent.verticalCenter
            spacing: 6 * replica.unit
            Text {
                text: "Oriel"
                color: "#FFFAF0"
                font.pixelSize: Math.max(10, 13 * replica.unit)
                font.weight: Font.Medium
            }
            Text {
                text: qsTranslate("OrielUI", "Dokąd dzisiaj?")
                color: "#FFFAF0"
                font.family: "Georgia"
                font.pixelSize: Math.max(18, 30 * replica.unit)
            }
        }
        Rectangle {
            anchors.fill: parent
            color: "transparent"
            border.width: replica.selectedTarget === "wallpaper" ? 2 : 0
            border.color: replica.theme.accent
        }
    }
    Region {
        id: shade
        z: 3
        x: wallpaper.x + wallpaper.width - width - 8
        y: wallpaper.y + 8
        width: 30
        height: 30
        targetKey: "shade"
        outlinePath: replica.roundedPath(0, 0, width, height, 7)
        Icon {
            anchors.centerIn: parent
            width: 16
            height: 16
            name: "moon"
            tint: replica.theme.readableOn(replica.theme.ink, replica.theme.wallpaperShade)
        }
    }
    Region {
        id: home
        z: 1
        x: wallpaper.x
        y: wallpaper.y + wallpaper.height
        width: wallpaper.width
        height: Math.max(1, replica.innerBottom - y)
        targetKey: "home"
        outlinePath: replica.roundedPath(0, 0, width, height, 0)
        Row {
            x: 20 * replica.unit
            y: 14 * replica.unit
            spacing: 10 * replica.unit
            Repeater {
                model: ["search", "bookmark", "history"]
                delegate: Rectangle {
                    required property string modelData
                    width: 30 * replica.unit
                    height: width
                    radius: 7
                    color: replica.theme.primary
                    border.width: replica.selectedTarget === "accent" ? 2 : 0
                    border.color: replica.theme.readableOn(replica.theme.ink, replica.theme.primary)
                    Icon {
                        anchors.centerIn: parent
                        width: 14 * replica.unit
                        height: width
                        name: modelData
                        tint: replica.theme.selectionText
                    }
                }
            }
        }
    }
}
