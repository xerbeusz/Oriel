#pragma once
#include <QObject>
class QWebEngineUrlRequestInterceptor;
namespace oriel::platform {
class PrivacyShield : public QObject {
    Q_OBJECT
  public:
    explicit PrivacyShield(QObject *parent = nullptr);
    Q_INVOKABLE void attach(QObject *profile);
    Q_INVOKABLE void configure(bool ads, bool trackers);

  private:
    QWebEngineUrlRequestInterceptor *interceptor_;
};
void register_privacy_shield();
} // namespace oriel::platform
