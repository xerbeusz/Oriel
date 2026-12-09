#pragma once
#include <QObject>
#include <QPointer>
#include <QUrl>
#include <QWindow>
#include <memory>

class ProbePage final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QWindow *nativeWindow READ nativeWindow CONSTANT)
    Q_PROPERTY(QString title READ title NOTIFY changed)
    Q_PROPERTY(QString address READ address NOTIFY changed)
    Q_PROPERTY(bool loading READ loading NOTIFY changed)
    Q_PROPERTY(bool canGoBack READ canGoBack NOTIFY changed)
    Q_PROPERTY(bool canGoForward READ canGoForward NOTIFY changed)
    Q_PROPERTY(QString error READ error NOTIFY changed)
public:
    explicit ProbePage(QObject *parent = nullptr);
    ~ProbePage() override;
    QWindow *nativeWindow() const { return window_.data(); }
    QString title() const;
    QString address() const;
    bool loading() const { return loading_; }
    bool canGoBack() const;
    bool canGoForward() const;
    QString error() const { return error_; }
    Q_INVOKABLE void navigate(const QString &input);
    Q_INVOKABLE void home();
    Q_INVOKABLE void back();
    Q_INVOKABLE void forward();
    Q_INVOKABLE void reloadOrStop();
    void publish(bool loading, const QString &error = {});
signals:
    void changed();
private:
    struct Native;
    std::unique_ptr<Native> native_;
    QPointer<QWindow> window_;
    bool loading_ = false;
    QString error_;
};

class TypingFeedback final : public QObject {
    Q_OBJECT
public:
    explicit TypingFeedback(QString path);
    ~TypingFeedback() override;
    Q_INVOKABLE void play();
private:
    QString path_;
    void *sound_ = nullptr;
    bool initialized_ = false;
};
