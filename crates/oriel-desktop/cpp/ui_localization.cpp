#include "oriel-desktop/include/ui_localization.h"
#include <QtGlobal>
#if defined(Q_OS_MACOS)
#include "oriel-desktop/include/macos_lifecycle.h"
#endif

#include <QCoreApplication>
#include <QDir>
#include <QDebug>
#include <QFile>
#include <QGuiApplication>
#include <QHash>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocale>
#include <QTranslator>
#include <QStringList>
#include <cstring>
#include <memory>

namespace oriel::platform {
namespace {
const QString resourcePath = QStringLiteral(":/qt/qml/Oriel/Browser/qml/i18n");

// The catalogs are immutable, embedded build resources. No runtime network,
// user-writable translation paths or executable content is involved.
class UiCatalog final : public QTranslator {
  public:
    explicit UiCatalog(const QJsonObject &messages) {
        for (auto it = messages.constBegin(); it != messages.constEnd(); ++it) {
            if (it.value().isString())
                messages_.insert(it.key(), it.value().toString());
        }
    }
    bool isEmpty() const override { return messages_.isEmpty(); }
    QString translate(const char *context, const char *sourceText, const char * = nullptr,
                      int = -1) const override {
        if (!context || !sourceText || std::strcmp(context, "OrielUI") != 0)
            return {};
        return messages_.value(QString::fromUtf8(sourceText));
    }

  private:
    QHash<QString, QString> messages_;
};

QJsonObject read_catalog(const QString &language) {
    QFile file(resourcePath + QLatin1Char('/') + language + QStringLiteral(".json"));
    if (!file.open(QIODevice::ReadOnly))
        return {};
    QJsonParseError error;
    const auto doc = QJsonDocument::fromJson(file.readAll(), &error);
    if (error.error != QJsonParseError::NoError || !doc.isObject())
        return {};
    return doc.object();
}

QStringList available_languages() {
    QStringList result;
    const auto files = QDir(resourcePath).entryList({QStringLiteral("*.json")}, QDir::Files);
    for (const auto &file : files)
        result.append(file.chopped(5));
    return result;
}

QString select_language(const QStringList &preferred, const QStringList &available) {
    // Qt 6.12's uiLanguages() already includes ordered equivalent tags and
    // fallback tags; Apple returns the bundle's matched localizations.
    for (auto tag : preferred) {
        tag.replace(QLatin1Char('_'), QLatin1Char('-'));
        for (const auto &language : available) {
            if (tag.compare(language, Qt::CaseInsensitive) == 0)
                return language;
        }
    }
    return QStringLiteral("en");
}

bool install_catalog(const QString &language) {
    const auto messages = read_catalog(language);
    if (messages.isEmpty())
        return false;
    auto translator = std::make_unique<UiCatalog>(messages);
    if (!QCoreApplication::installTranslator(translator.get()))
        return false;
    translator->setParent(QCoreApplication::instance());
    translator.release();
    return true;
}

void install_qt_catalogs(const QString &language) {
    if (language == QStringLiteral("en"))
        return;
    const QString folder =
        QDir(QCoreApplication::applicationDirPath())
            .absoluteFilePath(QStringLiteral("../Resources/OrielQtTranslations"));
    // These are copied from the build's selected Qt SDK and signed with the app.
    for (const auto &module : {QStringLiteral("qtbase"), QStringLiteral("qtdeclarative"),
                               QStringLiteral("qtwebengine")}) {
        auto translator = std::make_unique<QTranslator>();
        if (translator->load(QLocale(language), module, QStringLiteral("_"), folder) &&
            QCoreApplication::installTranslator(translator.get())) {
            translator->setParent(QCoreApplication::instance());
            translator.release();
        }
    }
}
} // namespace

void configure_ui_language() {
    const auto available = available_languages();
    QStringList preferred;
#if defined(Q_OS_MACOS)
    preferred = macos_preferred_localizations();
#endif
    if (preferred.isEmpty())
        preferred = QLocale::system().uiLanguages();
    QString selected = select_language(preferred, available);
    // Install English first. An incomplete/corrupt selected catalog must not
    // cause missing keys to fall back to the original Polish source strings.
    if (!install_catalog(QStringLiteral("en"))) {
        qWarning("Oriel UI: embedded English catalog is missing or invalid");
    }
    if (selected != QStringLiteral("en") && !install_catalog(selected)) {
        selected = QStringLiteral("en");
    }
    install_qt_catalogs(selected);
    QGuiApplication::setLayoutDirection(QLocale(selected).textDirection());
    qInfo("ORIEL_UI_LOCALE=%s", qPrintable(selected));
}
} // namespace oriel::platform
