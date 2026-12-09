#include "oriel-desktop/include/platform.h"

#import <AppKit/AppKit.h>
#include <QCoreApplication>
#include <QFile>

namespace oriel::platform {

void play_ui_sound() {
    // One small sample, loaded on the first enabled user action. No player per
    // control, subprocess, timer or playback queue. AppKit plays asynchronously.
    static NSSound *sound = nil;
    static bool initialized = false;
    @autoreleasepool {
        if (!initialized) {
            initialized = true;
            QFile source(QStringLiteral(":/qt/qml/Oriel/Browser/assets/ui-feedback.wav"));
            if (!source.open(QIODevice::ReadOnly))
                return;
            const QByteArray data = source.readAll();
            sound = [[NSSound alloc] initWithData:[NSData dataWithBytes:data.constData()
                                                              length:data.size()]];
            if (!sound)
                return;
            [sound setVolume:0.35f];
            QObject::connect(QCoreApplication::instance(), &QCoreApplication::aboutToQuit, [] {
                [sound stop];
                [sound release];
                sound = nil;
            });
        }
        if (sound && ![sound isPlaying])
            [sound play];
    }
}

} // namespace oriel::platform
