#include "oriel-desktop/include/platform.h"
#include "oriel-desktop/include/ui_localization.h"
#include "oriel-desktop/include/privacy_shield.h"
#include "oriel-desktop/include/extensions.h"

#include <QCoreApplication>
#include <QtQml/qqml.h>
#include "oriel-desktop/include/appearance_images.h"
#include <QStandardPaths>
#include <QGuiApplication>
#include <QIcon>
#include <QQuickStyle>
#include <QtWebEngineQuick/qtwebenginequickglobal.h>

#if defined(Q_OS_MACOS)
#include "oriel-desktop/include/macos_lifecycle.h"
#include <QQuickWindow>
#endif

namespace oriel::platform {

void prepare_application() {
    // Qt WebEngine must be initialized before QGuiApplication creates a graphics
    // context. No Chromium sandbox flags or certificate bypasses are added.
    QCoreApplication::setAttribute(Qt::AA_ShareOpenGLContexts);
#if defined(Q_OS_MACOS)
    QQuickWindow::setDefaultAlphaBuffer(true);
#endif
    QtWebEngineQuick::initialize();
}

void configure_application() {
    QQuickStyle::setStyle(QStringLiteral("OrielCasement"));
    QQuickStyle::setFallbackStyle(QStringLiteral("Basic"));
    qmlRegisterSingletonType<AppearanceImages>(
        "Oriel.Appearance", 1, 0, "AppearanceImages",
        [](QQmlEngine *, QJSEngine *) -> QObject * { return new AppearanceImages; });
    register_privacy_shield();
    register_extensions();
    QCoreApplication::setOrganizationName(QStringLiteral("Oriel"));
    QCoreApplication::setOrganizationDomain(QStringLiteral("oriel.local"));
    QCoreApplication::setApplicationName(QStringLiteral("Oriel Browser Rust"));
    if (QCoreApplication::arguments().contains(QStringLiteral("--oriel-package-smoke-test"))) {
        const QString smokeId = qEnvironmentVariable("ORIEL_PACKAGE_SMOKE_ID");
        QCoreApplication::setOrganizationName(QStringLiteral("OrielPackageSmoke"));
        QCoreApplication::setOrganizationDomain(QStringLiteral("smoke-") + smokeId +
                                                QStringLiteral(".oriel.local"));
        QCoreApplication::setApplicationName(QStringLiteral("OrielSmoke-") + smokeId);
        QStandardPaths::setTestModeEnabled(true);
    }
    QCoreApplication::setApplicationVersion(QStringLiteral("0.1.1"));
    QGuiApplication::setApplicationDisplayName(QStringLiteral("Oriel Browser"));
    configure_ui_language();
#if !defined(Q_OS_MACOS)
    QGuiApplication::setWindowIcon(
        QIcon(QStringLiteral(":/qt/qml/Oriel/Browser/assets/oriel-icon.png")));
#endif
}

bool has_root_objects(const QQmlApplicationEngine &engine) {
    return !engine.rootObjects().isEmpty();
}

#if !defined(Q_OS_MACOS)
// The current delivered application uses AppKit for interface audio.
void play_ui_sound() {}
#endif

void install_lifecycle_hooks(const QQmlApplicationEngine &engine) {
#if defined(Q_OS_MACOS)
    if (engine.rootObjects().isEmpty()) {
        return;
    }
    install_macos_lifecycle_monitor(engine.rootObjects().first());
#else
    (void)engine;
#endif
}

} // namespace oriel::platform
