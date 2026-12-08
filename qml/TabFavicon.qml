pragma ComponentBehavior: Bound
import QtQuick

Item {
    id: tile
    property var presentation: null
    property string loadedScope: ""
    property int front: -1
    property int pending: -1
    property string failedSource: ""
    readonly property string scope: presentation ? presentation.key : ""
    readonly property string requestedSource: presentation ? presentation.source : ""
    readonly property bool ready: !!scope && loadedScope === scope && (front === 0 ? imageA.status
                                                                                     === Image.Ready :
                                                                                     front === 1
                                                                                     && imageB.status
                                                                                     === Image.Ready)
    function imageAt(index) {
        return index === 0 ? imageA : imageB
    }
    function clearImages(key) {
        front = -1
        pending = -1
        failedSource = ""
        loadedScope = key
        imageA.source = ""
        imageB.source = ""
    }
    function refresh() {
        const current = presentation
        const nextScope = current ? current.key : ""
        const next = current ? current.source : ""
        if (loadedScope !== nextScope)
            clearImages(nextScope)
        if (!nextScope || !next || !next.startsWith("image://favicon/"))
            return
        if (front >= 0 && imageAt(front).source.toString() === next)
            return
        if (pending >= 0 && imageAt(pending).source.toString() === next)
            return
        if (failedSource === next)
            return
        failedSource = ""
        pending = front === 0 ? 1 : 0
        const target = imageAt(pending)
        target.source = next
        settle(pending)
    }
    function settle(index) {
        const current = presentation
        if (index < 0 || pending !== index || !current || loadedScope !== current.key)
            return
        const target = imageAt(index)
        if (target.source.toString() !== current.source)
            return
        if (target.status === Image.Ready) {
            const old = front
            front = index
            pending = -1
            failedSource = ""
            if (old >= 0 && old !== front)
                imageAt(old).source = ""
        } else if (target.status === Image.Error) {
            failedSource = target.source.toString()
            pending = -1
            target.source = ""
        }
    }
    property bool initialized: false
    onPresentationChanged: if (initialized)
                               refresh()
    Component.onCompleted: {
        initialized = true
        refresh()
    }
    Image {
        id: imageA
        anchors.fill: parent
        visible: tile.ready && tile.front === 0
        fillMode: Image.PreserveAspectFit
        smooth: true
        cache: false
        sourceSize: Qt.size(48, 48)
        onStatusChanged: if (tile.initialized)
                             tile.settle(0)
    }
    Image {
        id: imageB
        anchors.fill: parent
        visible: tile.ready && tile.front === 1
        fillMode: Image.PreserveAspectFit
        smooth: true
        cache: false
        sourceSize: Qt.size(48, 48)
        onStatusChanged: if (tile.initialized)
                             tile.settle(1)
    }
}
