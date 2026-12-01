pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Shapes

Shape {
    id: outline
    required property color surfaceColor
    property real unitScale: 1
    property bool joinPrevious: false
    property real previousWidth: 0
    property real leadingSpacing: 0
    readonly property real bend: Math.max(0, Math.min(13 * unitScale, width / 4, height / 2))
    readonly property real cap: Math.max(0, Math.min(7 * unitScale, bend / 2))
    // Continue the preceding tab's right edge in reverse. The fractional
    // overlap avoids a hairline of the strip showing between antialiased paths.
    readonly property real leadingBend: joinPrevious ? Math.max(0, Math.min(13 * unitScale, previousWidth / 4, height / 2)) : 0
    readonly property real leadingCap: Math.max(0, Math.min(7 * unitScale, leadingBend / 2))
    readonly property real leadingBottom: joinPrevious ? -leadingSpacing - 0.75 * unitScale : 0
    readonly property real leadingShoulder: leadingBottom - leadingBend
    preferredRendererType: Shape.CurveRenderer
    ShapePath {
        fillColor: outline.surfaceColor
        strokeWidth: -1
        strokeColor: "transparent"
        startX: outline.leadingBottom
        startY: outline.height
        PathCubic {
            x: outline.leadingShoulder
            y: outline.height - outline.leadingBend
            control1X: outline.leadingBottom - outline.leadingBend * 0.552285
            control1Y: outline.height
            control2X: outline.leadingShoulder
            control2Y: outline.height - outline.leadingBend * 0.447715
        }
        PathLine {
            x: outline.leadingShoulder
            y: outline.joinPrevious ? outline.leadingCap : outline.cap
        }
        PathQuad {
            x: outline.joinPrevious ? outline.leadingShoulder - outline.leadingCap : outline.cap
            y: 0
            controlX: outline.leadingShoulder
            controlY: 0
        }
        PathLine {
            x: outline.width - outline.bend - outline.cap
            y: 0
        }
        PathQuad {
            x: outline.width - outline.bend
            y: outline.cap
            controlX: outline.width - outline.bend
            controlY: 0
        }
        PathLine {
            x: outline.width - outline.bend
            y: outline.height - outline.bend
        }
        PathCubic {
            x: outline.width
            y: outline.height
            control1X: outline.width - outline.bend
            control1Y: outline.height - outline.bend * 0.447715
            control2X: outline.width - outline.bend * 0.552285
            control2Y: outline.height
        }
        PathLine {
            x: outline.leadingBottom
            y: outline.height
        }
    }
}
