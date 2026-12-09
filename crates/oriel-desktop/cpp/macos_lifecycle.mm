#include "oriel-desktop/include/macos_lifecycle.h"

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

#include <QMetaObject>
#include <QGuiApplication>
#include <QWindow>
#include <QPointer>
#include <QPixmapCache>
#include <QQuickWindow>
#include <QQmlEngine>
#include <QtQml/qqml.h>
#include <QVariant>
#include <dispatch/dispatch.h>

// This file uses explicit ownership and is compiled only for macOS. Enabling
// ARC on the shared CXX-Qt builder would also affect ordinary generated C++.
@interface OrielSensitiveStateObserver : NSObject {
    QPointer<QObject> guardedRoot_;
}
- (instancetype)initWithRoot:(QObject *)root;
- (void)lockSensitiveState:(NSNotification *)notification;
- (void)invalidate;
@end

@implementation OrielSensitiveStateObserver

- (instancetype)initWithRoot:(QObject *)root {
    self = [super init];
    if (self) {
        guardedRoot_ = root;
        NSNotificationCenter *workspace = [[NSWorkspace sharedWorkspace] notificationCenter];
        [workspace addObserver:self
                      selector:@selector(lockSensitiveState:)
                          name:NSWorkspaceWillSleepNotification
                        object:nil];
        [workspace addObserver:self
                      selector:@selector(lockSensitiveState:)
                          name:NSWorkspaceSessionDidResignActiveNotification
                        object:nil];
        // Screen lock has a distributed system notification rather than a
        // public NSWorkspace constant. Ignore its payload; it only requests a lock.
        [[NSDistributedNotificationCenter defaultCenter]
                   addObserver:self
                      selector:@selector(lockSensitiveState:)
                          name:@"com.apple.screenIsLocked"
                        object:nil
            suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    }
    return self;
}

- (void)lockSensitiveState:(NSNotification *)notification {
    (void)notification;
    if (guardedRoot_) {
        // Qt drops a queued invocation when its target is destroyed. Never hold
        // a raw QML pointer across an AppKit notification or call QML off-thread.
        QMetaObject::invokeMethod(guardedRoot_.data(), "lockSensitiveState", Qt::QueuedConnection);
    }
}

- (void)invalidate {
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
    [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
    guardedRoot_.clear();
}

- (void)dealloc {
    [self invalidate];
    [super dealloc];
}

@end

// The native material is a background, never an input or accessibility target.
@interface OrielFrameGlassView : NSVisualEffectView
@end

@implementation OrielFrameGlassView
- (NSView *)hitTest:(NSPoint)point {
    (void)point;
    return nil;
}
@end

namespace oriel::platform {

QStringList macos_preferred_localizations() {
    QStringList result;
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];
        // Bundle matching honors macOS preferred languages, including the
        // language override for this application. For an unpackaged dev run,
        // let Qt supply the system preference list instead.
        if (![bundle objectForInfoDictionaryKey:@"CFBundleLocalizations"])
            return result;
        for (NSString *language in [bundle preferredLocalizations]) {
            if (const char *utf8 = [language UTF8String])
                result.append(QString::fromUtf8(utf8));
        }
    }
    return result;
}

namespace {

// Keep the real window title for accessibility and window management;
// only its native title-bar presentation is hidden.
void hideUnifiedWindowTitle(QWindow *window) {
    if (!window || !window->isVisible() ||
        QGuiApplication::platformName() != QStringLiteral("cocoa") ||
        !window->flags().testFlag(Qt::ExpandedClientAreaHint)) {
        return;
    }
    @autoreleasepool {
        NSView *view = reinterpret_cast<NSView *>(window->winId());
        NSWindow *nativeWindow = [view window];
        if (nativeWindow) {
            [nativeWindow setTitleVisibility:NSWindowTitleHidden];
        }
    }
}

class MacLifecycleMonitor final : public QObject {
  public:
    explicit MacLifecycleMonitor(QObject *root) : QObject(root) {
        @autoreleasepool {
            observer_ = [[OrielSensitiveStateObserver alloc] initWithRoot:root];
        }
        installMemoryPressureMonitor(root);
        if (auto *window = qobject_cast<QWindow *>(root)) {
            hideUnifiedWindowTitle(window);
            QObject::connect(window, &QWindow::visibilityChanged, this,
                             [window](QWindow::Visibility) { hideUnifiedWindowTitle(window); });
        }
        if (auto *window = qobject_cast<QQuickWindow *>(root)) {
            glassWindow_ = window;
            QObject::connect(window, &QWindow::visibilityChanged, this,
                             [this](QWindow::Visibility) { syncFrameGlass(); });
            QObject::connect(window, &QQuickWindow::colorChanged, this,
                             [this](const QColor &) { syncFrameGlass(); });
            const QPointer<MacLifecycleMonitor> guarded(this);
            @autoreleasepool {
                transparencyObserver_ = [[[[NSWorkspace sharedWorkspace] notificationCenter]
                    addObserverForName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification
                                object:nil
                                 queue:[NSOperationQueue mainQueue]
                            usingBlock:^(NSNotification *) {
                              if (guarded)
                                  guarded->syncFrameGlass();
                            }] retain];
            }
            syncFrameGlass();
        }
    }

    ~MacLifecycleMonitor() override {
        if (memoryPressure_) {
            dispatch_source_cancel(memoryPressure_);
            dispatch_release(memoryPressure_);
        }
        @autoreleasepool {
            if (transparencyObserver_) {
                [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:transparencyObserver_];
                [transparencyObserver_ release];
            }
            [glass_ removeFromSuperview];
            [glass_ release];
            [observer_ invalidate];
            [observer_ release];
            observer_ = nil;
        }
    }

  private:
    void syncFrameGlass() {
        auto *window = glassWindow_.data();
        if (!window)
            return;
        @autoreleasepool {
            const bool nativeVisible = window->isVisible() &&
                QGuiApplication::platformName() == QStringLiteral("cocoa") &&
                window->flags().testFlag(Qt::ExpandedClientAreaHint);
            NSView *view = nativeVisible ? reinterpret_cast<NSView *>(window->winId()) : nil;
            NSView *host = [view superview];
            NSWindow *nativeWindow = [view window];
            bool available = host && nativeWindow &&
                ![[NSWorkspace sharedWorkspace] accessibilityDisplayShouldReduceTransparency];
            if (available) {
                if (!glass_) {
                    glass_ = [[OrielFrameGlassView alloc] initWithFrame:[view frame]];
                    if (!glass_)
                        return;
                    [glass_ setMaterial:NSVisualEffectMaterialUnderWindowBackground];
                    [glass_ setBlendingMode:NSVisualEffectBlendingModeBehindWindow];
                    [glass_ setState:NSVisualEffectStateFollowsWindowActiveState];
                    [glass_ setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
                    [glass_ setAccessibilityElement:NO];
                }
                // A sibling below the Qt view keeps the material behind Qt's
                // rendered scene. A child of that view would cover its content.
                if ([glass_ superview] != host) {
                    [glass_ removeFromSuperview];
                    [host addSubview:glass_ positioned:NSWindowBelow relativeTo:view];
                }
                if (!NSEqualRects([glass_ frame], [view frame]))
                    [glass_ setFrame:[view frame]];
                available = glass_ && [glass_ superview] == host;
            }
            if (window->property("nativeFrameGlassAvailable").toBool() != available)
                window->setProperty("nativeFrameGlassAvailable", available);
            // QML keeps the website opaque and only opens the frame's alpha.
            // Fullscreen and Reduce Transparency restore the solid QML fill.
            const bool active = available && window->color().alpha() < 255;
            if (glass_ && [glass_ isHidden] != !active)
                [glass_ setHidden:!active];
            if (nativeWindow) {
                if ([nativeWindow isOpaque] != !active)
                    [nativeWindow setOpaque:!active];
                NSColor *background = active ? [NSColor clearColor] : [NSColor windowBackgroundColor];
                if (![[nativeWindow backgroundColor] isEqual:background])
                    [nativeWindow setBackgroundColor:background];
            }
        }
    }

    void installMemoryPressureMonitor(QObject *root) {
        memoryPressure_ =
            dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
                                   DISPATCH_MEMORYPRESSURE_NORMAL | DISPATCH_MEMORYPRESSURE_WARN |
                                       DISPATCH_MEMORYPRESSURE_CRITICAL,
                                   dispatch_get_main_queue());
        if (!memoryPressure_)
            return;

        const QPointer<QObject> guardedRoot(root);
        const dispatch_source_t source = memoryPressure_;
        dispatch_source_set_event_handler(source, ^{
          if (!guardedRoot)
              return;
          const unsigned long event = dispatch_source_get_data(source);
          const int level = (event & DISPATCH_MEMORYPRESSURE_CRITICAL) ? 2
                            : (event & DISPATCH_MEMORYPRESSURE_WARN)   ? 1
                                                                       : 0;
          guardedRoot->setProperty("memoryPressureLevel", QVariant(level));
          if (!level || !guardedRoot->property("adaptiveMemory").toBool())
              return;
          // Only disposable UI caches, never the active document, disk cache,
          // cookies, passwords, or live QML objects.
          QPixmapCache::clear();
          if (auto *engine = qmlEngine(guardedRoot.data()))
              engine->trimComponentCache();
        });
        dispatch_resume(memoryPressure_);
    }

    OrielSensitiveStateObserver *observer_ = nil;
    QPointer<QQuickWindow> glassWindow_;
    OrielFrameGlassView *glass_ = nil;
    id transparencyObserver_ = nil;
    dispatch_source_t memoryPressure_ = nullptr;
};

} // namespace

void install_macos_lifecycle_monitor(QObject *qmlRoot) {
    if (qmlRoot) {
        new MacLifecycleMonitor(qmlRoot);
    }
}

} // namespace oriel::platform
