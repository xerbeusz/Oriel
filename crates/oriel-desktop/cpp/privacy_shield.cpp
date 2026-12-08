#include "oriel-desktop/include/privacy_shield.h"
#include "oriel-desktop/include/privacy_rules.h"
#include <QCoreApplication>
#include <QQuickWebEngineProfile>
#include <QWebEngineUrlRequestInterceptor>
#include <QWebEngineUrlRequestInfo>
#include <QQmlEngine>
#include <qqml.h>
#include <QUrl>
#include <QtGlobal>
#include <cstddef>
#include <atomic>
#include <string_view>

namespace oriel::platform {
namespace {
class DomainInterceptor final : public QWebEngineUrlRequestInterceptor {
  public:
    explicit DomainInterceptor(QObject *parent) : QWebEngineUrlRequestInterceptor(parent) {
        // Initialize immutable hash tables before entering the network callback.
        (void)oriel::privacy::ad_hosts();
        (void)oriel::privacy::tracker_hosts();
    }
    void configure(bool ads, bool trackers) {
        mask_.store((ads ? 1u : 0u) | (trackers ? 2u : 0u), std::memory_order_relaxed);
    }
    void interceptRequest(QWebEngineUrlRequestInfo &info) override {
        const auto mask = mask_.load(std::memory_order_relaxed);
        if (!mask || info.resourceType() == QWebEngineUrlRequestInfo::ResourceTypeMainFrame)
            return;
#if QT_VERSION >= QT_VERSION_CHECK(6, 9, 0)
        if (info.isDownload())
            return;
#endif
        // Keep page layout and text usable when a listed host also serves styles or fonts.
        const auto type = info.resourceType();
        if (type == QWebEngineUrlRequestInfo::ResourceTypeStylesheet ||
            type == QWebEngineUrlRequestInfo::ResourceTypeFontResource)
            return;
        const auto url = info.requestUrl();
        const auto firstUrl = info.firstPartyUrl();
        if ((url.scheme() != QStringLiteral("http") && url.scheme() != QStringLiteral("https")) ||
            (firstUrl.scheme() != QStringLiteral("http") &&
             firstUrl.scheme() != QStringLiteral("https")))
            return;
        // QUrl normalizes domain names; ACE provides a canonical ASCII DNS representation.
        const auto host = QUrl::toAce(url.host()).toLower();
        const auto first = QUrl::toAce(firstUrl.host()).toLower();
        if (oriel::privacy::block(
                std::string_view(host.constData(), static_cast<std::size_t>(host.size())),
                std::string_view(first.constData(), static_cast<std::size_t>(first.size())),
                mask & 1u, mask & 2u, false))
            info.block(true);
    }

  private:
    std::atomic<unsigned> mask_{3};
};
} // namespace
PrivacyShield::PrivacyShield(QObject *parent)
    : QObject(parent), interceptor_(new DomainInterceptor(this)) {}
void PrivacyShield::attach(QObject *object) {
    if (auto *profile = qobject_cast<QQuickWebEngineProfile *>(object))
        profile->setUrlRequestInterceptor(interceptor_);
}
void PrivacyShield::configure(bool ads, bool trackers) {
    static_cast<DomainInterceptor *>(interceptor_)->configure(ads, trackers);
}
void register_privacy_shield() {
    // App-owned singleton outlives all profiles created by the QML engine.
    qmlRegisterSingletonInstance("Oriel.Privacy", 1, 0, "PrivacyShield",
                                 new PrivacyShield(QCoreApplication::instance()));
}
} // namespace oriel::platform
