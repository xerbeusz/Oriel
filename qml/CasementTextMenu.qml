// Copyright (C) 2025 The Qt Company Ltd.
// SPDX-License-Identifier: LicenseRef-Qt-Commercial OR LGPL-3.0-only OR GPL-2.0-only OR GPL-3.0-only
// Modified for Oriel, 2026-12-01: use the active Casement menu style.
import QtQuick
import QtQuick.Controls
import QtQuick.Controls.impl

Menu {
    id: editingMenu
    required property Item editor
    popupType: Popup.Item
    UndoAction {
        editor: editingMenu.editor
    }
    RedoAction {
        editor: editingMenu.editor
    }
    MenuSeparator {}
    CutAction {
        editor: editingMenu.editor
    }
    CopyAction {
        editor: editingMenu.editor
    }
    PasteAction {
        editor: editingMenu.editor
    }
    DeleteAction {
        editor: editingMenu.editor
    }
    MenuSeparator {}
    SelectAllAction {
        editor: editingMenu.editor
    }
}
