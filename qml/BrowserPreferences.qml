import QtCore as Core

Core.Settings {
    category: "BrowserAppearance"
    property real interfaceScale: 1.0
    property bool autoFillEnabled: false
    property bool offerPasswordsEnabled: true
    property bool uiSoundsEnabled: true
    property bool immersiveWebFullscreen: false
    property string keychainProfiles: "[]"
    property string colorTheme: "light"
    property string homeWallpaper: "follow"
    property bool blockAds: true
    property bool blockTrackers: true
    // Keep the stored key for the WebRTC public-interface preference.
    property bool limitFingerprint: false
    property bool smartSleep: true
    property bool deepSleep: false
    property bool adaptiveMemory: true
    property bool siteMediaSaver: false
    property string frameColorOverride: ""
    property string orielColorPreset: ""
    property string orielGradientLocation: "frame"
    property real orielGradientStrength: 0.70
    property string orielGradientAreas: ""
    property string orielStudioColors: ""
    property string orielTabsOverride: ""
    property string orielActiveTabOverride: ""
    property string orielToolbarOverride: ""
    property string orielAddressOverride: ""
    property string orielHomeOverride: ""
    property string orielAccentOverride: ""
    property string orielTabTextOverride: ""
    property string orielShadeOverride: ""
    property bool orielShadeEnabled: true
    property real orielShadeOpacity: 180 / 255
    property bool orielIndependentColorsMigrated: false
}
