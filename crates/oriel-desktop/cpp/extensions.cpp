#include "oriel-desktop/include/extensions.h"

#include <QFile>
#include <QFileInfo>
#include <QJSValue>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QSettings>
#include <QTemporaryDir>
#include <QTimer>
#include <QUrlQuery>
#include <QtQml/qqml.h>
#include <QtWebEngineCore/QWebEngineExtensionManager>
#include <QtWebEngineCore/qtwebenginecoreglobal.h>
#include <QtWebEngineQuick/QQuickWebEngineProfile>

namespace oriel::platform {
namespace {
#if ORIEL_EXTENSION_API
bool validId(const QString &id) {
    if (id.size() != 32)
        return false;
    for (QChar c : id)
        if (c < u'a' || c > u'p')
            return false;
    return true;
}
#endif
QVariant plain(QVariant value) {
    return value.metaType() == QMetaType::fromType<QJSValue>()
               ? value.value<QJSValue>().toVariant() : value;
}
} // namespace

ExtensionBrowser::ExtensionBrowser(QObject *parent) : OrielExtensionDelegate(parent) {}
ExtensionBrowser::~ExtensionBrowser() {
#if ORIEL_EXTENSION_API
    if (manager_)
        manager_->setBrowserDelegate(nullptr);
#endif
}

void ExtensionBrowser::attach(QObject *profile, QObject *host) {
    if (!available() || profile_ || !host)
        return;
    auto *candidate = qobject_cast<QQuickWebEngineProfile *>(profile);
    if (!candidate || candidate->isOffTheRecord())
        return;
    profile_ = candidate;
    host_ = host;
    manager_ = candidate->extensionManager();
    connect(candidate, &QObject::destroyed, this, [this] {
        profile_ = nullptr;
        manager_ = nullptr;
        host_ = nullptr;
        finish(tr("The extension profile was closed."));
        if (!entries_.isEmpty()) {
            entries_.clear();
            emit entriesChanged();
        }
    });
    settingsKey_ = QStringLiteral("extensions/") + candidate->storageName() + "/enabled";
    enabled_ = QSettings().value(settingsKey_).toStringList();
#if ORIEL_EXTENSION_API
    manager_->setBrowserDelegate(this);
    connect(manager_, &QWebEngineExtensionManager::actionChanged, this, &ExtensionBrowser::actionChanged);
    connect(manager_, &QWebEngineExtensionManager::actionPopupRequested, this, &ExtensionBrowser::popupRequested);
#endif
    connect(manager_, &QWebEngineExtensionManager::loadFinished, this, [this](const auto &info) {
        if (info.error().isEmpty() && enabled_.contains(info.id()))
            manager_->setExtensionEnabled(info, true);
        refresh();
    });
    connect(manager_, &QWebEngineExtensionManager::installFinished, this, [this](const auto &info) {
        const QString error = info.error(), id = info.id();
        finish(error);
        refresh();
        if (error.isEmpty() && !id.isEmpty())
            emit installed(id); // Approval is requested before enabling a new install.
    });
    connect(manager_, &QWebEngineExtensionManager::uninstallFinished, this, [this](const auto &info) {
        if (info.error().isEmpty() && enabled_.removeAll(info.id()))
            rememberEnabled();
        finish(info.error());
        refresh();
    });
    connect(manager_, &QWebEngineExtensionManager::unloadFinished, this, [this] { refresh(); });
    for (const auto &info : manager_->extensions())
        if (enabled_.contains(info.id()))
            manager_->setExtensionEnabled(info, true);
    refresh();
}

void ExtensionBrowser::refresh() {
    QVariantList next;
    if (manager_)
        for (const auto &info : manager_->extensions())
            next.append(QVariantMap{{"id", info.id()}, {"name", info.name()},
                                    {"description", info.description()}, {"enabled", info.isEnabled()}});
    if (entries_ == next)
        return;
    entries_ = std::move(next);
    emit entriesChanged();
}

void ExtensionBrowser::finish(const QString &message) {
    if (reply_) {
        auto *reply = reply_.data();
        reply_ = nullptr;
        reply->abort();
        reply->deleteLater();
    }
    file_.reset();
    download_.reset();
    if (busy_) {
        busy_ = false;
        emit busyChanged();
    }
    if (status_ != message) {
        status_ = message;
        emit statusChanged();
    }
}

void ExtensionBrowser::installFromStore(const QString &address) {
#if ORIEL_EXTENSION_API
    if (!manager_ || busy_)
        return;
    QString id = address.trimmed();
    if (!validId(id)) {
        const QUrl url(id);
        if (url.scheme() != "https" || url.host() != "chromewebstore.google.com"
            || !url.userInfo().isEmpty() || url.port() != -1 || !url.path().startsWith("/detail/")) {
            finish(tr("Paste a Chrome Web Store link or extension ID."));
            return;
        }
        id = url.path().section('/', -1);
    }
    if (!validId(id)) {
        finish(tr("Invalid Chrome Web Store extension ID."));
        return;
    }
    download_ = std::make_unique<QTemporaryDir>();
    file_ = std::make_unique<QFile>(download_->filePath(id + ".crx"));
    if (!download_->isValid() || !file_->open(QIODevice::WriteOnly | QIODevice::NewOnly)) {
        finish(tr("Cannot create a temporary extension file."));
        return;
    }
    file_->setPermissions(QFile::ReadOwner | QFile::WriteOwner);
    QUrl url(QStringLiteral("https://clients2.google.com/service/update2/crx"));
    QUrlQuery query;
    query.addQueryItem("response", "redirect");
    query.addQueryItem("prodversion", QString::fromLatin1(qWebEngineChromiumVersion()));
    query.addQueryItem("acceptformat", "crx3");
    query.addQueryItem("x", "id=" + id + "&uc");
    url.setQuery(query);
    QNetworkRequest request(url);
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setMaximumRedirectsAllowed(8);
    request.setTransferTimeout(60000);
    if (!network_)
        network_ = new QNetworkAccessManager(this);
    auto *reply = network_->get(request);
    reply_ = reply;
    reply->setReadBufferSize(64 * 1024);
    busy_ = true;
    status_.clear();
    emit busyChanged();
    emit statusChanged();
    connect(reply, &QNetworkReply::readyRead, this, [this, reply] {
        constexpr qint64 limit = 64 * 1024 * 1024;
        if (reply_ != reply || !file_)
            return;
        if (reply->bytesAvailable() > limit - file_->size()) {
            reply->abort();
            return;
        }
        const auto bytes = reply->readAll();
        if (file_->write(bytes) != bytes.size())
            reply->abort();
    });
    connect(reply, &QNetworkReply::finished, this, [this, reply, id] {
        reply->deleteLater();
        if (reply_ != reply)
            return;
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        reply_ = nullptr;
        if (reply->error() != QNetworkReply::NoError || status < 200 || status >= 300
            || !manager_ || !file_ || !file_->size() || !file_->flush()) {
            finish(tr("The extension download failed: ") + reply->errorString());
            return;
        }
        file_->close();
        // Chromium verifies the publisher proof and requested ID before unpacking.
        manager_->installFromStore(file_->fileName(), id);
    });
    QTimer::singleShot(60000, reply, [this, reply] {
        if (reply_ == reply)
            reply->abort();
    });
#else
    Q_UNUSED(address);
#endif
}

void ExtensionBrowser::installFile(const QUrl &file) {
    if (!manager_ || busy_ || !file.isLocalFile())
        return;
    const QFileInfo source(file.toLocalFile());
    if (!source.isFile() || (source.suffix().toLower() != "crx" && source.suffix().toLower() != "zip")) {
        finish(tr("Choose a CRX or ZIP extension package."));
        return;
    }
    busy_ = true;
    emit busyChanged();
    manager_->installExtension(source.absoluteFilePath());
}

QVariantMap ExtensionBrowser::details(const QString &id) const {
    if (!manager_)
        return {};
    for (const auto &info : manager_->extensions()) {
        if (info.id() != id)
            continue;
        QFile manifest(info.path() + "/manifest.json");
        if (!manifest.open(QIODevice::ReadOnly) || manifest.size() > 1024 * 1024)
            return {};
        const auto data = QJsonDocument::fromJson(manifest.readAll()).object();
        auto hosts = data.value("host_permissions").toArray().toVariantList();
        for (const auto &script : data.value("content_scripts").toArray())
            for (const auto &match : script.toObject().value("matches").toArray())
                if (match.isString() && !hosts.contains(match.toVariant()))
                    hosts.append(match.toVariant());
        return {{"id", id}, {"name", info.name()}, {"version", data.value("version").toString()},
                {"permissions", data.value("permissions").toArray().toVariantList()},
                {"hosts", hosts}};
    }
    return {};
}

void ExtensionBrowser::rememberEnabled() {
    QSettings().setValue(settingsKey_, enabled_);
}

void ExtensionBrowser::setEnabled(const QString &id, bool enabled) {
    if (!manager_ || busy_)
        return;
    for (const auto &info : manager_->extensions()) {
        if (info.id() != id || info.isEnabled() == enabled)
            continue;
        manager_->setExtensionEnabled(info, enabled);
        if (info.isEnabled() != enabled) {
            finish(tr("The extension could not be enabled."));
            return;
        }
        if (enabled && !enabled_.contains(id))
            enabled_.append(id);
        else if (!enabled)
            enabled_.removeAll(id);
        rememberEnabled();
        refresh();
        return;
    }
}

void ExtensionBrowser::uninstall(const QString &id) {
    if (!manager_ || busy_)
        return;
    for (const auto &info : manager_->extensions())
        if (info.id() == id) {
            busy_ = true;
            emit busyChanged();
            manager_->uninstallExtension(info);
            return;
        }
}

void ExtensionBrowser::trigger(const QString &id, int tabId) {
#if ORIEL_EXTENSION_API
    if (manager_)
        for (const auto &info : manager_->extensions())
            if (info.id() == id) {
                manager_->triggerAction(info, tabId);
                return;
            }
#else
    Q_UNUSED(id); Q_UNUSED(tabId);
#endif
}

QVariantMap ExtensionBrowser::action(const QString &id, int tabId) const {
#if ORIEL_EXTENSION_API
    if (manager_)
        for (const auto &info : manager_->extensions())
            if (info.id() == id)
                return manager_->actionState(info, tabId);
#else
    Q_UNUSED(id); Q_UNUSED(tabId);
#endif
    return {};
}

QVariant ExtensionBrowser::call(const char *method) const {
    QVariant result;
    if (host_)
        QMetaObject::invokeMethod(host_, method, Qt::DirectConnection, Q_RETURN_ARG(QVariant, result));
    return plain(result);
}
QVariant ExtensionBrowser::call(const char *method, const QVariant &argument) const {
    QVariant result;
    if (host_)
        QMetaObject::invokeMethod(host_, method, Qt::DirectConnection, Q_RETURN_ARG(QVariant, result), Q_ARG(QVariant, argument));
    return plain(result);
}
QVariant ExtensionBrowser::call(const char *method, const QVariant &first, const QVariant &second) const {
    QVariant result;
    if (host_)
        QMetaObject::invokeMethod(host_, method, Qt::DirectConnection, Q_RETURN_ARG(QVariant, result), Q_ARG(QVariant, first), Q_ARG(QVariant, second));
    return plain(result);
}

#if ORIEL_EXTENSION_API
QVariantList ExtensionBrowser::tabs() const { return call("extensionTabs").toList(); }
QVariantMap ExtensionBrowser::tab(int id) const { return call("extensionTab", id).toMap(); }
QVariantList ExtensionBrowser::windows() const { return call("extensionWindows").toList(); }
int ExtensionBrowser::currentWindowId() const { return 1; }
int ExtensionBrowser::tabIdForView(const QObject *view) const {
    return call("extensionTabForView", QVariant::fromValue(const_cast<QObject *>(view))).toInt();
}
QVariantMap ExtensionBrowser::createTab(const QVariantMap &properties, QString *error) {
    const auto result = call("extensionCreateTab", properties).toMap();
    *error = result.value("error").toString();
    return result.value("tab").toMap();
}
bool ExtensionBrowser::updateTab(int id, const QVariantMap &properties, QString *error) {
    const auto result = call("extensionUpdateTab", id, properties).toMap();
    *error = result.value("error").toString();
    return result.value("ok").toBool();
}
bool ExtensionBrowser::removeTab(int id, QString *error) {
    const auto result = call("extensionRemoveTab", id).toMap();
    *error = result.value("error").toString();
    return result.value("ok").toBool();
}
#endif

void ExtensionBrowser::tabCreated(int id) {
#if ORIEL_EXTENSION_API
    if (manager_) manager_->notifyTabCreated(id);
#else
    Q_UNUSED(id);
#endif
}
void ExtensionBrowser::tabUpdated(int id, const QVariantMap &changes) {
#if ORIEL_EXTENSION_API
    if (manager_ && !changes.isEmpty()) manager_->notifyTabUpdated(id, changes);
#else
    Q_UNUSED(id); Q_UNUSED(changes);
#endif
}
void ExtensionBrowser::tabActivated(int id) {
#if ORIEL_EXTENSION_API
    if (manager_) manager_->notifyTabActivated(id);
#else
    Q_UNUSED(id);
#endif
}
void ExtensionBrowser::tabRemoved(int id) {
#if ORIEL_EXTENSION_API
    if (manager_) manager_->notifyTabRemoved(id);
#else
    Q_UNUSED(id);
#endif
}
void ExtensionBrowser::windowFocusChanged(int id) {
#if ORIEL_EXTENSION_API
    if (manager_) manager_->notifyWindowFocusChanged(id);
#else
    Q_UNUSED(id);
#endif
}

void register_extensions() {
    qmlRegisterType<ExtensionBrowser>("Oriel.Extensions", 1, 0, "ExtensionBrowser");
}
} // namespace oriel::platform
