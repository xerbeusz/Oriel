#include <QColor>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QImage>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointer>
#include <QStandardPaths>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QtTest>
#include <QtWebEngineCore/QWebEngineExtensionBrowserDelegate>
#include <QtWebEngineCore/QWebEngineExtensionManager>
#include <QtWebEngineCore/QWebEnginePage>
#include <QtWebEngineCore/QWebEngineProfile>
#include <QtWebEngineCore/QWebEngineProfileBuilder>
#include <memory>

// A local browser host for the real engine APIs. One page is real and the
// second tab is intentionally lazy, like Oriel's unloaded TabSurface.
class BrowserHost final : public QWebEngineExtensionBrowserDelegate
{
public:
    struct Tab { QVariantMap fields; QPointer<QWebEnginePage> page; };
    QMap<int, Tab> rows;
    std::unique_ptr<QWebEngineProfile> profile;
    bool focused = true;
    bool notifyUpdates = true;
    int nextId = 100;

    explicit BrowserHost(const QString &path)
    {
        QWebEngineProfileBuilder builder;
        builder.setPersistentStoragePath(path + "/data");
        profile.reset(builder.createProfile(QFileInfo(path).fileName()));
        profile->setCachePath(path + "/cache");
        manager()->setBrowserDelegate(this);
    }
    ~BrowserHost() override
    {
        for (const auto &row : rows)
            delete row.page;
        profile.reset();
    }
    QWebEngineExtensionManager *manager() const { return profile->extensionManager(); }
    QWebEnginePage *add(int id, const QUrl &url, bool real, bool active = false)
    {
        rows.insert(id, { {{"id", id}, {"windowId", 1}, {"index", rows.size()},
                           {"url", url.toString()}, {"title", id == 11 ? "Bound tab" : "Lazy tab"},
                           {"active", active}, {"status", "complete"}, {"pinned", false},
                           {"autoDiscardable", true}}, nullptr });
        if (!real)
            return nullptr;
        auto *page = new QWebEnginePage(profile.get());
        rows[id].page = page;
        page->setVisible(active);
        connect(page, &QWebEnginePage::urlChanged, this, [this, id](const QUrl &url) {
            if (!rows.contains(id)) return;
            rows[id].fields["url"] = url.toString();
            if (notifyUpdates) manager()->notifyTabUpdated(id, {{"url", url.toString()}});
        });
        connect(page, &QWebEnginePage::titleChanged, this, [this, id](const QString &title) {
            if (!rows.contains(id)) return;
            rows[id].fields["title"] = title;
            if (notifyUpdates) manager()->notifyTabUpdated(id, {{"title", title}});
        });
        connect(page, &QWebEnginePage::loadingChanged, this, [this, id, page] {
            if (!rows.contains(id)) return;
            rows[id].fields["status"] = page->isLoading() ? "loading" : "complete";
            if (notifyUpdates) manager()->notifyTabUpdated(id, {{"status", rows[id].fields["status"]}});
        });
        return page;
    }
    QVariantList tabs() const override
    {
        QVariantList result;
        for (const auto &row : rows) result.append(row.fields);
        return result;
    }
    QVariantMap tab(int id) const override { return rows.value(id).fields; }
    QVariantMap createTab(const QVariantMap &properties, QString *error) override
    {
        if (properties.value("windowId").toInt() != 1) {
            *error = "Foreign window";
            return {};
        }
        const int id = nextId++;
        auto *page = add(id, QUrl(properties.value("url", "about:blank").toString()), true);
        rows[id].fields["pinned"] = properties.value("pinned", false);
        if (properties.value("active", properties.value("selected", true)).toBool())
            activate(id);
        manager()->notifyTabCreated(id);
        page->load(QUrl(rows[id].fields["url"].toString()));
        return tab(id);
    }
    bool updateTab(int id, const QVariantMap &properties, QString *error) override
    {
        if (!rows.contains(id)) { *error = "Foreign tab"; return false; }
        if (properties.value("active").toBool()) activate(id);
        if (properties.contains("pinned")) rows[id].fields["pinned"] = properties["pinned"];
        if (properties.contains("url")) {
            auto *page = rows[id].page.data();
            if (!page) { *error = "This fixture tab is lazy"; return false; }
            page->load(QUrl(properties["url"].toString()));
        }
        return true;
    }
    bool removeTab(int id, QString *error) override
    {
        if (!rows.contains(id)) { *error = "Foreign tab"; return false; }
        manager()->notifyTabRemoved(id);
        const auto row = rows.take(id);
        delete row.page;
        int index = 0;
        for (auto it = rows.begin(); it != rows.end(); ++it) it->fields["index"] = index++;
        return true;
    }
    void activate(int id)
    {
        for (auto it = rows.begin(); it != rows.end(); ++it) {
            const bool active = it.key() == id;
            it->fields["active"] = active;
            if (it->page) it->page->setVisible(active);
        }
        manager()->notifyTabActivated(id);
    }
    QVariantList windows() const override
    {
        return { QVariantMap{{"id", 1}, {"focused", focused}, {"type", "normal"},
                             {"state", "normal"}, {"left", 0}, {"top", 0},
                             {"width", 800}, {"height", 600}} };
    }
    int currentWindowId() const override { return 1; }
    int tabIdForView(const QObject *view) const override
    {
        for (auto it = rows.cbegin(); it != rows.cend(); ++it)
            if (it->page && it->page == view) return it.key();
        return -1;
    }
};

class ExtensionEngineTest final : public QObject
{
    Q_OBJECT
public:
    int completed = 0;
private:
    std::unique_ptr<QTemporaryDir> temporary;
    std::unique_ptr<BrowserHost> host, foreign;
    std::unique_ptr<QWebEnginePage> control;
    QTcpServer serverA, serverB;
    QString caseRoot, extensionPath;
    QWebEngineExtensionInfo extension;
    int sequence = 0;

    static void serve(QTcpServer &server)
    {
        connect(&server, &QTcpServer::newConnection, &server, [&server] {
            while (auto *socket = server.nextPendingConnection()) {
                connect(socket, &QTcpSocket::readyRead, socket, [socket] {
                    if (!socket->canReadLine()) return;
                    socket->readAll();
                    const QByteArray body = "<!doctype html><title>Bound tab</title><p>Local engine fixture</p>";
                    socket->write("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: "
                                  + QByteArray::number(body.size()) + "\r\nConnection: close\r\n\r\n" + body);
                    socket->disconnectFromHost();
                });
                connect(socket, &QTcpSocket::disconnected, socket, &QObject::deleteLater);
            }
        });
    }
    QUrl address(const QTcpServer &server, const QString &path = "/bound") const
    { return QUrl(QString("http://127.0.0.1:%1%2").arg(server.serverPort()).arg(path)); }
    QVariant evaluate(QWebEnginePage *page, const QString &source)
    {
        struct Evaluation { QVariant value; bool done = false; };
        auto result = std::make_shared<Evaluation>();
        page->runJavaScript(source, [result](const QVariant &value) { result->value = value; result->done = true; });
        QElapsedTimer timer;
        timer.start();
        while (!result->done && timer.elapsed() < 15000) QTest::qWait(10);
        return result->done ? result->value : QVariant{};
    }
    QVariantMap result(QWebEnginePage *page, const QString &name = "result")
    {
        return QJsonDocument::fromJson(evaluate(page, "document.documentElement.dataset."
                                                     + name + " || ''").toString().toUtf8())
                .toVariant().toMap();
    }
    QVariantMap commandOn(QWebEnginePage *page, const QString &kind, const QVariantMap &values = {})
    {
        auto message = values;
        message.insert("kind", kind);
        message.insert("targetUrl", address(serverA, "/changed").toString());
        const auto json = QString::fromUtf8(QJsonDocument::fromVariant(message).toJson(QJsonDocument::Compact));
        evaluate(page, "document.documentElement.dataset.result='';"
                "chrome.runtime.sendMessage(" + json + ").then(r=>document.documentElement.dataset.result=JSON.stringify(r),"
                "e=>document.documentElement.dataset.result=JSON.stringify({ok:false,error:String(e)}));");
        QElapsedTimer timer;
        timer.start();
        QVariantMap value;
        while ((value = result(page)).isEmpty() && timer.elapsed() < 15000) QTest::qWait(20);
        return value;
    }
    QVariantMap command(const QString &kind, const QVariantMap &values = {})
    { return commandOn(control.get(), kind, values); }
    bool loadFixture(const QStringList &permissions, bool contentScript)
    {
        extensionPath = caseRoot + "/extension";
        if (!QDir().mkpath(extensionPath)) return false;
        QDir source(QStringLiteral(ORIEL_EXTENSION_FIXTURE_DIR));
        for (const auto &entry : source.entryList(QDir::Files)) {
            if (!QFile::copy(source.filePath(entry), extensionPath + "/" + entry)) return false;
        }
        QFile manifest(extensionPath + "/manifest.json");
        if (!manifest.open(QIODevice::ReadOnly)) return false;
        auto object = QJsonDocument::fromJson(manifest.readAll()).object();
        manifest.close();
        object["permissions"] = QJsonArray::fromStringList(permissions);
        if (!contentScript) object.remove("content_scripts");
        if (!manifest.open(QIODevice::WriteOnly | QIODevice::Truncate)) return false;
        manifest.write(QJsonDocument(object).toJson());
        manifest.close();
        QImage icon(2, 2, QImage::Format_ARGB32);
        icon.fill(Qt::blue);
        if (!icon.save(extensionPath + "/icon.png")) return false;
        return enableFixture();
    }
    QWebEngineExtensionInfo loadInto(BrowserHost &target)
    {
        QSignalSpy spy(target.manager(), &QWebEngineExtensionManager::loadFinished);
        target.manager()->loadExtension(extensionPath);
        if (spy.isEmpty() && !spy.wait(15000)) return {};
        const auto info = spy.first().first().value<QWebEngineExtensionInfo>();
        if (!info.isLoaded()) { qWarning() << info.error(); return {}; }
        target.manager()->setExtensionEnabled(info, true);
        return info;
    }
    bool openControl()
    {
        control = std::make_unique<QWebEnginePage>(host->profile.get());
        return load(control.get(), QUrl("chrome-extension://" + extension.id() + "/control.html"));
    }
    bool enableFixture()
    {
        extension = loadInto(*host);
        return extension.isLoaded() && openControl();
    }
    bool load(QWebEnginePage *page, const QUrl &url)
    {
        QSignalSpy loaded(page, &QWebEnginePage::loadFinished);
        page->load(url);
        return (loaded.size() || loaded.wait(15000)) && loaded.first().first().toBool();
    }
private slots:
    void initTestCase()
    {
        const auto root = qEnvironmentVariable("ORIEL_EXTENSION_TEST_ROOT");
        QVERIFY2(!root.isEmpty(), "ORIEL_EXTENSION_TEST_ROOT is required for isolated test data");
        QVERIFY(QDir().mkpath(root));
        temporary = std::make_unique<QTemporaryDir>(root + "/native-XXXXXX");
        QVERIFY(temporary->isValid());
        serve(serverA);
        serve(serverB);
        QVERIFY(serverA.listen(QHostAddress::LocalHost));
        QVERIFY(serverB.listen(QHostAddress::LocalHost));
    }
    void init()
    {
        caseRoot = temporary->path() + QString("/case-%1").arg(++sequence);
        host = std::make_unique<BrowserHost>(caseRoot + "/profile");
        foreign = std::make_unique<BrowserHost>(caseRoot + "/foreign");
        QCOMPARE(host->manager()->browserApiVersion(), 1);
        host->add(11, address(serverA), true, true);
        host->add(12, address(serverA, "/lazy"), false);
        foreign->add(900, address(serverB), true, true);
    }
    void cleanup()
    {
        control.reset();
        host.reset();
        foreign.reset();
        extension = QWebEngineExtensionInfo{};
    }
    void browserApi()
    {
        QVERIFY(loadFixture({"tabs", "storage"}, true));
        auto *page = host->rows[11].page.data();
        QVERIFY(load(page, address(serverA)));
        QTRY_VERIFY_WITH_TIMEOUT(!result(page).isEmpty(), 15000);
        const auto probe = result(page);
        QVERIFY2(probe.value("ok").toBool(), qPrintable(probe.value("error").toString()));
        QCOMPARE(probe.value("senderId").toInt(), 11);
        QVERIFY(!host->rows[12].page); // Query did not allocate the lazy page.
        const auto foreignExtension = loadInto(*foreign);
        QVERIFY(foreignExtension.isLoaded());
        QCOMPARE(foreignExtension.id(), extension.id());
        QWebEnginePage foreignControl(foreign->profile.get());
        QVERIFY(load(&foreignControl, QUrl("chrome-extension://" + foreignExtension.id() + "/control.html")));
        QVERIFY(commandOn(&foreignControl, "events").contains("events"));
        foreign->manager()->notifyTabActivated(900);
        QVariantMap foreignObserved;
        QTRY_VERIFY_WITH_TIMEOUT(!(foreignObserved = commandOn(&foreignControl, "events")).value("events").toList().isEmpty(), 15000);
        QCOMPARE(foreignObserved.value("events").toList().first().toMap().value("tabId").toInt(), 900);
        host->manager()->notifyTabActivated(11);
        host->manager()->notifyWindowFocusChanged(1);
        host->manager()->notifyTabUpdated(11, {{"status", "complete"}});
        QVariantMap observed;
        QTRY_VERIFY_WITH_TIMEOUT((observed = command("events")).value("events").toList().size() >= 3, 15000);
        bool activated = false, updated = false, focused = false;
        for (const auto &item : observed.value("events").toList()) {
            const auto event = item.toMap();
            QVERIFY(event.value("tabId").toInt() != 900);
            activated |= event.value("type") == "active" && event.value("tabId").toInt() == 11;
            updated |= event.value("type") == "updated" && event.value("tabId").toInt() == 11;
            focused |= event.value("type") == "focus" && event.value("windowId").toInt() == 1;
        }
        QVERIFY(activated && updated && focused);
        const auto stale = extension;
        host->manager()->unloadExtension(extension);
        QVERIFY(!stale.isInstalled());
        QSignalSpy uninstall(host->manager(), &QWebEngineExtensionManager::uninstallFinished);
        host->manager()->uninstallExtension(stale);
        QTRY_COMPARE(uninstall.size(), 1);
        QVERIFY(!uninstall.first().first().value<QWebEngineExtensionInfo>().error().isEmpty());
        ++completed;
    }
    void profileAndPermissions()
    {
        QVERIFY(loadFixture({}, false));
        const auto probe = command("scrub");
        QVERIFY2(probe.value("ok").toBool(), qPrintable(probe.value("error").toString()));
        host->manager()->notifyTabUpdated(11, {{"url", address(serverA).toString()}, {"status", "complete"}});
        QVariantMap observed;
        QTRY_VERIFY_WITH_TIMEOUT(!(observed = command("events")).value("events").toList().isEmpty(), 15000);
        for (const auto &item : observed.value("events").toList()) {
            const auto event = item.toMap();
            if (event.value("type") != "updated") continue;
            QVERIFY(!event.value("tab").toMap().contains("url"));
            QVERIFY(!event.value("tab").toMap().contains("title"));
            QVERIFY(!event.value("info").toMap().contains("url"));
        }
        ++completed;
    }
    void actionsAndStorage();
    void activeTabLifecycle();
    void signedCrx();
};

void ExtensionEngineTest::actionsAndStorage()
{
    QVERIFY(loadFixture({"tabs", "storage"}, false));
    QVERIFY(load(host->rows[11].page, address(serverA)));
    const auto action = command("action");
    QVERIFY2(action.value("ok").toBool(), qPrintable(action.value("error").toString()));
    const auto state = host->manager()->actionState(extension, 11);
    QCOMPARE(state.value("title").toString(), QString("tab"));
    QCOMPARE(state.value("badgeText").toString(), QString("7"));
    QCOMPARE(state.value("badgeBackgroundColor").value<QColor>(), QColor(1, 2, 3, 200));
    QCOMPARE(state.value("badgeTextColor").value<QColor>(), QColor(Qt::white));
    QVERIFY(state.value("iconUrl").toUrl().toString().startsWith("data:image/png;"));
    QVERIFY(command("disable").value("ok").toBool());
    QVERIFY(!host->manager()->triggerAction(extension, 11));
    QVERIFY(command("enable").value("ok").toBool());
    QVERIFY(host->manager()->triggerAction(extension, 11));
    QTRY_VERIFY_WITH_TIMEOUT(!command("actionEvents").value("clicks").toList().isEmpty(), 15000);
    qInfo("ORIEL_EXTENSION_ACTION_OK_v1");

    const auto storage = command("storage");
    QVERIFY2(storage.value("ok").toBool(), qPrintable(storage.value("error").toString()));
    const auto id = extension.id();
    control.reset();
    host.reset();
    host = std::make_unique<BrowserHost>(caseRoot + "/profile");
    host->add(11, address(serverA), false, true);
    QVERIFY(enableFixture());
    QCOMPARE(extension.id(), id);
    const auto persisted = command("storageRead");
    QVERIFY(persisted.value("ok").toBool());
    QCOMPARE(persisted.value("sync").toMap().value("same").toString(), QString("sync"));
    QCOMPARE(persisted.value("local").toMap().value("same").toString(), QString("local"));
    control.reset();
    host.swap(foreign);
    QVERIFY(enableFixture());
    QCOMPARE(extension.id(), id); // Same extension ID, different browser profile.
    const auto isolated = command("storageRead");
    QVERIFY(isolated.value("ok").toBool());
    QVERIFY(isolated.value("sync").toMap().isEmpty());
    QVERIFY(isolated.value("local").toMap().isEmpty());
    qInfo("ORIEL_EXTENSION_STORAGE_SYNC_OK_v1");
    ++completed;
}

void ExtensionEngineTest::activeTabLifecycle()
{
    QVERIFY(loadFixture({"activeTab"}, false));
    auto *page = host->rows[11].page.data();
    QVERIFY(load(page, address(serverA)));
    auto metadata = command("metadata");
    QVERIFY(metadata.value("ok").toBool());
    QVERIFY(!metadata.value("tab").toMap().contains("url"));
    QVERIFY(!metadata.value("tab").toMap().contains("title"));
    QSignalSpy popup(host->manager(), &QWebEngineExtensionManager::actionPopupRequested);
    const auto opened = command("programmaticPopup");
    QVERIFY2(opened.value("ok").toBool(), qPrintable(opened.value("error").toString()));
    QCOMPARE(popup.size(), 1);
    QCOMPARE(popup.first().at(0).toString(), extension.id());
    QCOMPARE(popup.first().at(1).toInt(), 11);
    QVERIFY(!opened.value("tab").toMap().contains("url"));
    QVERIFY(!opened.value("tab").toMap().contains("title"));

    // A lazy tab still dispatches the action without creating a page or a grant.
    host->activate(12);
    QVERIFY(!host->rows[12].page);
    QVERIFY(!page->isVisible());
    QVERIFY(host->manager()->triggerAction(extension, 12));
    QVariantList clicks;
    QTRY_COMPARE_WITH_TIMEOUT((clicks = command("actionEvents").value("clicks").toList()).size(), 1, 15000);
    QCOMPARE(clicks.last().toMap().value("id").toInt(), 12);
    QVERIFY(!clicks.last().toMap().contains("url"));
    QVERIFY(!clicks.last().toMap().contains("title"));
    QVERIFY(!host->rows[12].page);

    // Settings can hide the real view while its canonical tab stays active.
    host->activate(11);
    page->setVisible(false);
    QVERIFY(host->rows[11].fields["active"].toBool());
    QVERIFY(host->manager()->triggerAction(extension, 11));
    QTRY_COMPARE_WITH_TIMEOUT((clicks = command("actionEvents").value("clicks").toList()).size(), 2, 15000);
    QCOMPARE(clicks.last().toMap().value("id").toInt(), 11);
    QVERIFY(!clicks.last().toMap().contains("url"));
    QVERIFY(!clicks.last().toMap().contains("title"));
    QVERIFY(!command("metadata").value("tab").toMap().contains("url"));

    page->setVisible(true);
    QVERIFY(host->manager()->triggerAction(extension, 11));
    QTRY_COMPARE_WITH_TIMEOUT((clicks = command("actionEvents").value("clicks").toList()).size(), 3, 15000);
    QCOMPARE(clicks.last().toMap().value("url").toString(), address(serverA).toString());
    QVERIFY(command("metadata").value("tab").toMap().contains("url"));

    // Keep the canonical tab record current but suppress all frontend events:
    // revocation must also follow real Chromium navigation, independently.
    host->notifyUpdates = false;
    QVERIFY(load(page, address(serverA, "/same-origin")));
    QCOMPARE(command("metadata").value("tab").toMap().value("url").toString(), address(serverA, "/same-origin").toString());
    QVERIFY(load(page, address(serverB, "/other-origin")));
    metadata = command("metadata");
    QVERIFY(metadata.value("ok").toBool());
    QVERIFY(!metadata.value("tab").toMap().contains("url"));
    QVERIFY(!metadata.value("tab").toMap().contains("title"));

    const auto before = clicks.size();
    QVERIFY(host->manager()->triggerAction(extension, 11));
    QTRY_VERIFY_WITH_TIMEOUT(command("actionEvents").value("clicks").toList().size() > before, 15000);
    control.reset();
    host->manager()->setExtensionEnabled(extension, false);
    QVERIFY(!host->manager()->triggerAction(extension, 11));
    host->manager()->setExtensionEnabled(extension, true);
    QVERIFY(openControl());
    metadata = command("metadata");
    QVERIFY(metadata.value("ok").toBool());
    QVERIFY(!metadata.value("tab").toMap().contains("url"));

    QVERIFY(host->manager()->triggerAction(extension, 11));
    QTRY_VERIFY_WITH_TIMEOUT(!command("actionEvents").value("clicks").toList().isEmpty(), 15000);
    control.reset();
    const auto stale = extension;
    host->manager()->unloadExtension(extension);
    QVERIFY(!host->manager()->triggerAction(stale, 11));
    QVERIFY(enableFixture());
    metadata = command("metadata");
    QVERIFY(metadata.value("ok").toBool());
    QVERIFY(!metadata.value("tab").toMap().contains("url"));

    QVERIFY(host->manager()->triggerAction(extension, 11));
    QTRY_VERIFY_WITH_TIMEOUT(!command("actionEvents").value("clicks").toList().isEmpty(), 15000);
    QString error;
    QVERIFY(host->removeTab(11, &error));
    QVERIFY(error.isEmpty());
    QVERIFY(!host->manager()->triggerAction(extension, 11));
    QVERIFY(!command("metadata").value("ok").toBool());
    // Reusing an ID in this fixture also proves that the removed page's grant
    // does not survive in PermissionsData (Oriel itself uses monotonic IDs).
    page = host->add(11, address(serverB), true, true);
    QVERIFY(load(page, address(serverB)));
    metadata = command("metadata");
    QVERIFY(metadata.value("ok").toBool());
    QVERIFY(!metadata.value("tab").toMap().contains("url"));
    ++completed;
}

void ExtensionEngineTest::signedCrx()
{
    const QDir fixtures(QStringLiteral(ORIEL_EXTENSION_CRX_FIXTURE_DIR));
    QFile metadataFile(fixtures.filePath("metadata.json"));
    QVERIFY(metadataFile.open(QIODevice::ReadOnly));
    const auto metadata = QJsonDocument::fromJson(metadataFile.readAll()).object();
    const auto expected = metadata.value("expectedId").toString();
    QCOMPARE(expected.size(), 32);
    const auto install = [&](const QString &file, const QString &storeId = QString()) {
        QSignalSpy spy(host->manager(), &QWebEngineExtensionManager::installFinished);
        if (storeId.isEmpty()) host->manager()->installExtension(fixtures.filePath(file));
        else host->manager()->installFromStore(fixtures.filePath(file), storeId);
        if (spy.isEmpty() && !spy.wait(15000)) return QWebEngineExtensionInfo{};
        return spy.first().first().value<QWebEngineExtensionInfo>();
    };
    const auto installed = install("valid.crx");
    QVERIFY2(installed.error().isEmpty(), qPrintable(installed.error()));
    QVERIFY(installed.isInstalled());
    QVERIFY(installed.isLoaded());
    QCOMPARE(installed.id(), expected);
    QFile installedManifest(installed.path() + "/manifest.json");
    QVERIFY(installedManifest.open(QIODevice::ReadOnly));
    const auto manifest = QJsonDocument::fromJson(installedManifest.readAll()).object();
    QCOMPARE(manifest.value("key").toString(), metadata.value("publicKeyDerBase64").toString());
    host->manager()->setExtensionEnabled(installed, true);
    QWebEnginePage page(host->profile.get());
    QVERIFY(load(&page, QUrl("chrome-extension://" + expected + "/page.html")));
    QCOMPARE(evaluate(&page, "document.body.textContent.trim()").toString(), QString("synthetic fixture only"));
    const auto installedCount = host->manager()->extensions().size();
    QCOMPARE(installedCount, 1);
    for (const auto &file : { "valid.crx", "claimed-key.zip" }) {
        const auto rejected = install(QString::fromLatin1(file));
        QVERIFY2(rejected.error().contains("already installed"), qPrintable(rejected.error()));
        QVERIFY(!rejected.isInstalled());
        const auto originals = host->manager()->extensions();
        QCOMPARE(originals.size(), installedCount);
        QCOMPARE(originals.first().id(), expected);
        QCOMPARE(originals.first().path(), installed.path());
        QVERIFY(originals.first().isEnabled());
        QVERIFY(QFile::exists(installed.path() + "/page.html"));
        QVERIFY(load(&page, QUrl("chrome-extension://" + expected + "/page.html")));
        QCOMPARE(evaluate(&page, "document.body.textContent.trim()").toString(), QString("synthetic fixture only"));
    }
    for (const auto &file : { "tampered.crx", "wrong-id.crx" }) {
        const auto rejected = install(QString::fromLatin1(file));
        QVERIFY2(rejected.error().contains("signature"), qPrintable(rejected.error()));
        QVERIFY(!rejected.isInstalled());
        QCOMPARE(host->manager()->extensions().size(), installedCount);
    }
    // This synthetic CRX has a developer proof, not a Google publisher proof.
    // Both IDs therefore fail before the post-verification store-ID comparison.
    for (const auto &id : { expected, metadata.value("wrongExpectedId").toString() }) {
        const auto rejected = install("valid.crx", id);
        QVERIFY2(rejected.error().contains("signature"), qPrintable(rejected.error()));
        QVERIFY(!rejected.isInstalled());
    }
    const auto unsignedStore = install("plain.zip", expected);
    QVERIFY2(unsignedStore.error().contains("signed CRX3"), qPrintable(unsignedStore.error()));
    QVERIFY(!unsignedStore.isInstalled());
    QCOMPARE(host->manager()->extensions().size(), installedCount);
    qInfo("ORIEL_EXTENSION_CRX_OK_v1");
    ++completed;
}

int main(int argc, char **argv)
{
    QStandardPaths::setTestModeEnabled(true);
    QCoreApplication::setOrganizationName("OrielExtensionEngineVerification");
    QCoreApplication::setApplicationName("isolated-engine-test");
    QGuiApplication app(argc, argv);
    ExtensionEngineTest test;
    const int status = QTest::qExec(&test, argc, argv);
    if (status == 0 && test.completed == 5) {
        qInfo("ORIEL_EXTENSION_ENGINE_OK_v1");
        return 0;
    }
    return status ? status : 1;
}

#include "extension_engine_test.moc"
