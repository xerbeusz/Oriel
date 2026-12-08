pragma ComponentBehavior: Bound
import QtQuick

Rectangle {
    id: preview
    required property Theme motionTheme
    property string mode: "single"
    property real viewportWidth: 1000
    property real ratio: 0.5
    property bool selected: false
    readonly property int columns: mode === "single" ? 1 : mode === "two" ? 2 : mode === "three" ? 3 : mode === "grid" || (mode === "four" && viewportWidth < 900) ? 2 : 4
    readonly property int rows: mode === "grid" || (mode === "four" && viewportWidth < 900) ? 2 : 1
    readonly property real gap: 2 * width / 48
    readonly property real inset: 3 * width / 48
    readonly property real areaWidth: Math.max(0, width - inset * 2)
    readonly property real areaHeight: Math.max(0, height - inset * 2)
    readonly property real cellWidth: (areaWidth - gap * (columns - 1)) / columns
    readonly property real cellHeight: (areaHeight - gap * (rows - 1)) / rows
    radius: 5 * width / 48
    color: selected ? (preview.motionTheme ? preview.motionTheme.listSelected : "#879c83") : (preview.motionTheme ? preview.motionTheme.subtle : "#879c83")
    border.width: 1
    border.color: selected ? (preview.motionTheme ? preview.motionTheme.accent : "#879c83") : (preview.motionTheme ? preview.motionTheme.border : "#879c83")
    Repeater {
        model: preview.mode ? preview.columns * preview.rows : 0
        delegate: Rectangle {
            required property int index
            readonly property real firstWidth: (preview.areaWidth - preview.gap) * Math.max(0.15, Math.min(0.85, preview.ratio))
            x: preview.inset + (preview.mode === "two" ? (index === 0 ? 0 : firstWidth + preview.gap) : (index % preview.columns) * (preview.cellWidth + preview.gap))
            y: preview.inset + Math.floor(index / preview.columns) * (preview.cellHeight + preview.gap)
            width: preview.mode === "two" ? (index === 0 ? firstWidth : preview.areaWidth - preview.gap - firstWidth) : preview.cellWidth
            height: preview.cellHeight
            radius: Math.min(2 * preview.width / 48, width / 3, height / 3)
            color: preview.selected ? (preview.motionTheme ? preview.motionTheme.paneSelected : "#879c83") : (preview.motionTheme ? preview.motionTheme.paneFill : "#879c83")
        }
    }
}
