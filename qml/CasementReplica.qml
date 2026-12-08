pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Shapes

Item {
    id: replica
    required property var theme
    required property var labelFor
    signal editRequested(string key)
    readonly property real unit: Math.max(0.65, Math.min(1.10, width / 960))
    readonly property real gap: Math.max(6, Math.round(9 * unit))
    readonly property real rim: Math.max(5, Math.round(8 * unit))
    readonly property real topFrame: Math.max(44, Math.round(58 * unit))
    readonly property real railWidth: Math.max(44, Math.round(64 * unit))
    readonly property real contentX: railWidth + gap
    readonly property real contentWidth: Math.max(1, width - contentX - rim - gap)
    readonly property real tabHeight: theme.tabHeight * unit
    readonly property real toolbarHeight: theme.toolbarHeight * unit
    readonly property real pageTop: topFrame + gap + tabHeight + gap + toolbarHeight + gap
    readonly property real innerBottom: Math.max(pageTop, height - rim - gap)
    readonly property real pageHeight: Math.max(0, innerBottom - pageTop)
    readonly property real heroHeight: Math.round(pageHeight * 0.68)
    readonly property real outerRadius: 13 * unit
    readonly property real activeBend: Math.max(0, Math.min(13 * unit, activeTab.width / 4, tabHeight / 2))
    readonly property real activeCap: Math.max(0, Math.min(7 * unit, activeBend / 2))
    // Constant neutral paint. No wallpaper decoding or frame-gradient subscriptions.
    readonly property color vectorColor: theme.darkMode ? "#9FA2A5" : "#81868A"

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
        readonly property color surfaceColor: replica.vectorColor
        objectName: "orielStudioRegion_" + targetKey
        text: replica.labelFor(targetKey)
        Accessible.name: text
        hoverEnabled: true
        padding: 0
        background: Item {}
        containmentMask: vector
        onClicked: replica.editRequested(targetKey)
        contentItem: Item {
            scale: !replica.theme.motionEnabled ? 1 : region.down ? 0.985 : region.hovered || region.visualFocus ? (region.targetKey === "frame" ? 1.012 : 1.025) : 1
            Behavior on scale {
                enabled: replica.theme.motionEnabled
                NumberAnimation {
                    duration: 150
                    easing.type: Easing.OutCubic
                }
            }
            layer.enabled: region.hovered || region.visualFocus
            layer.effect: MultiEffect {
                shadowEnabled: true
                shadowOpacity: 0.28
                shadowBlur: 0.40
                blurMax: 12
                shadowVerticalOffset: 3
                autoPaddingEnabled: true
            }
            Shape {
                id: vector
                anchors.fill: parent
                containsMode: Shape.FillContains
                preferredRendererType: Shape.CurveRenderer
                ShapePath {
                    fillColor: region.surfaceColor
                    fillRule: ShapePath.OddEvenFill
                    strokeWidth: region.visualFocus ? 1.5 : -1
                    strokeColor: replica.theme.darkMode ? "#FFFFFF" : "#333333"
                    PathSvg {
                        path: region.outlinePath
                    }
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
        outlinePath: replica.roundedPath(0, 0, width, height, replica.outerRadius) + " " + replica.roundedPath(replica.railWidth, replica.topFrame, Math.max(1, width - replica.railWidth - replica.rim), Math.max(1, height - replica.topFrame - replica.rim), replica.outerRadius)
    }
    Region {
        id: activeTab
        z: 2
        x: replica.contentX
        y: replica.topFrame + replica.gap
        width: Math.min(replica.contentWidth * 0.58, Math.max(90 * replica.unit, Math.min(225 * replica.unit, replica.contentWidth * 0.32)))
        height: replica.tabHeight
        targetKey: "active"
        outlinePath: replica.tabPath(width, height, replica.activeBend, replica.activeCap)
    }
    Region {
        id: tabs
        z: 1
        x: activeTab.x + activeTab.width - replica.activeBend + replica.gap
        y: activeTab.y
        width: Math.max(1, replica.contentX + replica.contentWidth - x)
        height: replica.tabHeight
        targetKey: "tabs"
        readonly property real bend: Math.min(replica.activeBend, width / 2)
        readonly property real cap: Math.min(replica.activeCap, width / 4)
        outlinePath: `M0 0H${width - cap}Q${width} 0 ${width} ${cap}V${height}H${bend}C${bend * 0.447715} ${height} 0 ${height - bend * 0.447715} 0 ${height - bend}Z`
    }
    Region {
        id: toolbar
        z: 1
        x: replica.contentX
        y: activeTab.y + activeTab.height + replica.gap
        width: replica.contentWidth
        height: replica.toolbarHeight
        targetKey: "toolbar"
        outlinePath: replica.roundedPath(0, 0, width, height, 4 * replica.unit) + " " + replica.roundedPath(address.x - x - replica.gap / 2, address.y - y - replica.gap / 2, address.width + replica.gap, address.height + replica.gap, 8 * replica.unit)
    }
    Region {
        id: address
        z: 2
        x: toolbar.x + toolbar.width * 0.20
        y: toolbar.y + (toolbar.height - height) / 2
        width: toolbar.width * 0.62
        height: Math.max(1, toolbar.height - 2 * replica.gap - 4 * replica.unit)
        targetKey: "address"
        outlinePath: replica.roundedPath(0, 0, width, height, 5 * replica.unit)
    }
    Region {
        id: shade
        z: 1
        x: replica.contentX
        y: replica.pageTop
        width: replica.contentWidth
        height: Math.max(1, Math.min(32 * replica.unit, replica.heroHeight * 0.27))
        targetKey: "shade"
        outlinePath: replica.roundedPath(0, 0, width, height, 6 * replica.unit)
    }
    Region {
        id: wallpaper
        z: 1
        x: shade.x
        y: shade.y + shade.height + replica.gap
        width: shade.width
        height: Math.max(1, replica.heroHeight - shade.height - replica.gap)
        targetKey: "wallpaper"
        outlinePath: replica.roundedPath(0, 0, width, height, 9 * replica.unit)
    }
    Region {
        id: home
        z: 1
        x: wallpaper.x
        y: wallpaper.y + wallpaper.height + replica.gap
        width: wallpaper.width
        height: Math.max(1, replica.innerBottom - y)
        targetKey: "home"
        outlinePath: replica.roundedPath(0, 0, width, height, 7 * replica.unit)
    }
}
