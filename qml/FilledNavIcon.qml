import QtQuick
import QtQuick.Shapes

Item {
    id: root
    property string name: "home"
    property color tint: "#dce0d7"
    implicitWidth: 16
    implicitHeight: 16
    readonly property var silhouettes: ({
            home: "M2.8 10.5 Q2 9.6 3 8.8 L10.6 2.8 Q12 1.7 13.4 2.8 L21 8.8 Q22 9.6 21.2 10.5 L19.5 10.5 V19.5 Q19.5 21 18 21 H14 V15.5 Q14 14.5 13 14.5 H11 Q10 14.5 10 15.5 V21 H6 Q4.5 21 4.5 19.5 V10.5 Z",
            bookmark: "M7 2.5 H17 Q19 2.5 19 4.5 V20 Q19 21.5 17.7 20.7 L12 17 L6.3 20.7 Q5 21.5 5 20 V4.5 Q5 2.5 7 2.5 Z",
            history: "M12 2.2 A9.8 9.8 0 1 1 12 21.8 A9.8 9.8 0 1 1 12 2.2 Z M10.9 6.1 Q10.9 5.2 12 5.2 Q13.1 5.2 13.1 6.1 V11.3 L16.7 13.5 Q17.6 14.1 17 15 Q16.4 16 15.4 15.4 L11.4 12.9 Q10.9 12.6 10.9 11.8 Z",
            download: "M10 3.7 Q10 2.5 11.2 2.5 H12.8 Q14 2.5 14 3.7 V11 L16.5 8.5 Q17.2 7.8 18 8.6 L19 9.6 Q19.7 10.3 19 11 L12.9 17.1 Q12 18 11.1 17.1 L5 11 Q4.3 10.3 5 9.6 L6 8.6 Q6.8 7.8 7.5 8.5 L10 11 Z M3.5 15 Q4.5 15 4.5 16 V19 H19.5 V16 Q19.5 15 20.5 15 Q21.5 15 21.5 16 V20 Q21.5 21.5 20 21.5 H4 Q2.5 21.5 2.5 20 V16 Q2.5 15 3.5 15 Z",
            key: "M8.1 2.5 A6 6 0 0 1 13.5 11 L21.1 18.6 Q22.1 19.6 21.1 20.6 L20.1 21.6 Q19.4 22.3 18.6 21.5 L16.9 19.8 L15.5 21.1 L13.1 18.7 L14.5 17.3 L11 13.8 A6 6 0 1 1 8.1 2.5 Z M8 5.7 A2.7 2.7 0 1 0 8 11.1 A2.7 2.7 0 1 0 8 5.7 Z",
            folder: "M4 4 H9 Q10 4 10.7 4.8 L12.5 7 H20 Q22 7 22 9 V19 Q22 21 20 21 H4 Q2 21 2 19 V6 Q2 4 4 4 Z",
            plus: "M10.5 3.8 Q10.5 2.5 12 2.5 Q13.5 2.5 13.5 3.8 V10.5 H20.2 Q21.5 10.5 21.5 12 Q21.5 13.5 20.2 13.5 H13.5 V20.2 Q13.5 21.5 12 21.5 Q10.5 21.5 10.5 20.2 V13.5 H3.8 Q2.5 13.5 2.5 12 Q2.5 10.5 3.8 10.5 H10.5 Z",
            star: "M11.1 3.2 Q12 1.4 12.9 3.2 L15.6 8.6 L21.5 9.5 Q23.2 9.8 21.9 11 L17.5 15.3 L18.5 21 Q18.8 22.8 17.2 21.9 L12 19.1 L6.8 21.9 Q5.2 22.8 5.5 21 L6.5 15.3 L2.1 11 Q0.8 9.8 2.5 9.5 L8.4 8.6 Z",
            settings: "M3 4.7 H6 V3.4 Q6 2.5 7.5 2.5 Q9 2.5 9 3.4 V4.7 H21 Q22 4.7 22 6 Q22 7.3 21 7.3 H9 V8.6 Q9 9.5 7.5 9.5 Q6 9.5 6 8.6 V7.3 H3 Q2 7.3 2 6 Q2 4.7 3 4.7 Z M3 11 H15 V9.7 Q15 8.8 16.5 8.8 Q18 8.8 18 9.7 V11 H21 Q22 11 22 12.3 Q22 13.6 21 13.6 H18 V14.9 Q18 15.8 16.5 15.8 Q15 15.8 15 14.9 V13.6 H3 Q2 13.6 2 12.3 Q2 11 3 11 Z M3 17.3 H8 V16 Q8 15.1 9.5 15.1 Q11 15.1 11 16 V17.3 H21 Q22 17.3 22 18.6 Q22 19.9 21 19.9 H11 V21.2 Q11 22.1 9.5 22.1 Q8 22.1 8 21.2 V19.9 H3 Q2 19.9 2 18.6 Q2 17.3 3 17.3 Z"
        })
    Item {
        width: 24
        height: 24
        scale: Math.min(root.width, root.height) / 24
        transformOrigin: Item.TopLeft
        Shape {
            preferredRendererType: Shape.CurveRenderer
            anchors.fill: parent
            visible: !!root.silhouettes[root.name]
            ShapePath {
                fillColor: root.tint
                strokeWidth: -1
                fillRule: ShapePath.OddEvenFill
                PathSvg {
                    path: root.silhouettes[root.name] || ""
                }
            }
        }
        Icon {
            anchors.fill: parent
            visible: !root.silhouettes[root.name]
            name: root.name
            tint: root.tint
        }
    }
}
