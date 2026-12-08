import QtQuick
import QtQuick.Shapes
import "IconPaths.js" as Glyphs

Item {
    id: root
    property string name: "globe"
    property color tint: "#37473e"
    implicitWidth: 16
    implicitHeight: 16

    Item {
        width: 24
        height: 24
        scale: Math.min(root.width, root.height) / 24
        transformOrigin: Item.TopLeft
        Shape {
            preferredRendererType: Shape.CurveRenderer
            anchors.fill: parent
            ShapePath {
                fillColor: root.name === "bookmarkFilled" ? root.tint : "transparent"
                strokeColor: root.tint
                strokeWidth: 1.65
                capStyle: ShapePath.RoundCap
                joinStyle: ShapePath.RoundJoin
                PathSvg {
                    path: Glyphs.pathFor(root.name)
                }
            }
        }
    }
}
