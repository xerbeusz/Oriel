#pragma once

#include <QObject>
#include <QPointer>
#include <QUrl>
#include <QVariant>
#include <memory>

#if __has_include(<QtWebEngineCore/QWebEngineExtensionBrowserDelegate>)
#include <QtWebEngineCore/QWebEngineExtensionBrowserDelegate>
#define ORIEL_EXTENSION_API 1
using OrielExtensionDelegate = QWebEngineExtensionBrowserDelegate;
#else
#define ORIEL_EXTENSION_API 0
using OrielExtensionDelegate = QObject;
#endif

class QFile;
class QNetworkAccessManager;
class QNetworkReply;
class QQuickWebEngineProfile;
class QTemporaryDir;
class QWebEngineExtensionManager;

namespace oriel::platform {

// One adapter per persistent profile. The existing QML tab registry owns tabs;
// Chromium owns extension state, permissions, workers and storage.
class ExtensionBrowser : public OrielExtensionDelegate {
    Q_OBJECT
    Q_PROPERTY(bool available READ available CONSTANT)
    Q_PROPERTY(QVariantList entries READ entries NOTIFY entriesChanged)
    Q_PROPERTY(bool busy READ busy NOTIFY busyChanged)
    Q_PROPERTY(QString status READ status NOTIFY statusChanged)
  public:
    explicit ExtensionBrowser(QObject *parent = nullptr);
    ~ExtensionBrowser() override;
    bool available() const { return ORIEL_EXTENSION_API; }
    QVariantList entries() const { return entries_; }
    bool busy() const { return busy_; }
    QString status() const { return status_; }

    Q_INVOKABLE void attach(QObject *profile, QObject *host);
    Q_INVOKABLE void installFromStore(const QString &address);
    Q_INVOKABLE void installFile(const QUrl &file);
    Q_INVOKABLE QVariantMap details(const QString &id) const;
    Q_INVOKABLE void setEnabled(const QString &id, bool enabled);
    Q_INVOKABLE void uninstall(const QString &id);
    Q_INVOKABLE void trigger(const QString &id, int tabId);
    Q_INVOKABLE QVariantMap action(const QString &id, int tabId) const;
    Q_INVOKABLE void tabCreated(int id);
    Q_INVOKABLE void tabUpdated(int id, const QVariantMap &changes);
    Q_INVOKABLE void tabActivated(int id);
    Q_INVOKABLE void tabRemoved(int id);
    Q_INVOKABLE void windowFocusChanged(int id);

#if ORIEL_EXTENSION_API
    QVariantList tabs() const override;
    QVariantMap tab(int id) const override;
    QVariantMap createTab(const QVariantMap &properties, QString *error) override;
    bool updateTab(int id, const QVariantMap &properties, QString *error) override;
    bool removeTab(int id, QString *error) override;
    QVariantList windows() const override;
    int currentWindowId() const override;
    int tabIdForView(const QObject *view) const override;
#endif

  signals:
    void entriesChanged();
    void busyChanged();
    void statusChanged();
    void installed(const QString &id);
    void actionChanged(const QString &id, int tabId);
    void popupRequested(const QString &id, int tabId, const QUrl &url);

  private:
    QVariant call(const char *method) const;
    QVariant call(const char *method, const QVariant &argument) const;
    QVariant call(const char *method, const QVariant &first, const QVariant &second) const;
    void refresh();
    void finish(const QString &message);
    void rememberEnabled();
    QPointer<QQuickWebEngineProfile> profile_;
    QPointer<QWebEngineExtensionManager> manager_;
    QPointer<QObject> host_;
    QVariantList entries_;
    QStringList enabled_;
    QString settingsKey_;
    QString status_;
    bool busy_ = false;
    QNetworkAccessManager *network_ = nullptr;
    QPointer<QNetworkReply> reply_;
    std::unique_ptr<QTemporaryDir> download_;
    std::unique_ptr<QFile> file_;
};

void register_extensions();
} // namespace oriel::platform
