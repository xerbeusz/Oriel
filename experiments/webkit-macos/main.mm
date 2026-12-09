#include "probe.h"
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#include <QDebug>
#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickStyle>
#include <QTimer>
#include <utility>

@interface ProbeNavigation : NSObject <WKNavigationDelegate>
@property(nonatomic, assign) ProbePage *owner;
@end

@implementation ProbeNavigation
- (void)webView:(WKWebView *)view didStartProvisionalNavigation:(WKNavigation *)navigation {
    self.owner->publish(true);
}
- (void)webView:(WKWebView *)view didCommitNavigation:(WKNavigation *)navigation {
    self.owner->publish(true);
}
- (void)webView:(WKWebView *)view didFinishNavigation:(WKNavigation *)navigation {
    self.owner->publish(false);
}
- (void)webView:(WKWebView *)view didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    self.owner->publish(false, QString::fromNSString(error.localizedDescription));
}
- (void)webView:(WKWebView *)view didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    self.owner->publish(false, error.code == NSURLErrorCancelled ? QString() :
                        QString::fromNSString(error.localizedDescription));
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)view {
    self.owner->publish(false, QStringLiteral("WebKit process ended; reload to recover."));
}
@end

struct ProbePage::Native {
    WKWebView *view = nil;
    ProbeNavigation *delegate = nil;
};

ProbePage::ProbePage(QObject *parent) : QObject(parent), native_(std::make_unique<Native>()) {
    @autoreleasepool {
        WKWebViewConfiguration *configuration = [[WKWebViewConfiguration alloc] init];
        // Never open the production browser profile, system default store or vault.
        configuration.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
        native_->view = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 640, 480)
                                         configuration:configuration];
        [configuration release];
        native_->delegate = [[ProbeNavigation alloc] init];
        native_->delegate.owner = this;
        native_->view.navigationDelegate = native_->delegate;
        native_->view.allowsBackForwardNavigationGestures = YES;
        window_ = QWindow::fromWinId(reinterpret_cast<WId>(native_->view));
        if (window_) {
            QQmlEngine::setObjectOwnership(window_.data(), QQmlEngine::CppOwnership);
            home();
        }
    }
}

ProbePage::~ProbePage() {
    native_->view.navigationDelegate = nil;
    [native_->view stopLoading];
    native_->delegate.owner = nullptr;
    delete window_.data();
    [native_->delegate release];
    [native_->view release];
}

QString ProbePage::title() const {
    return native_->view.title ? QString::fromNSString(native_->view.title) : QStringLiteral("New tab");
}
QString ProbePage::address() const {
    return native_->view.URL ? QString::fromNSString(native_->view.URL.absoluteString) : QString();
}
bool ProbePage::canGoBack() const { return native_->view.canGoBack; }
bool ProbePage::canGoForward() const { return native_->view.canGoForward; }

void ProbePage::publish(bool loading, const QString &error) {
    loading_ = loading;
    error_ = error;
    emit changed();
}

void ProbePage::navigate(const QString &input) {
    const QUrl url = QUrl::fromUserInput(input.trimmed());
    if (!url.isValid() || url.host().isEmpty() || !url.userInfo().isEmpty() ||
        (url.scheme() != QStringLiteral("https") && url.scheme() != QStringLiteral("http"))) {
        publish(false, QStringLiteral("Enter an HTTP or HTTPS address."));
        return;
    }
    @autoreleasepool {
        NSURL *target = [NSURL URLWithString:url.toString(QUrl::FullyEncoded).toNSString()];
        if (target)
            [native_->view loadRequest:[NSURLRequest requestWithURL:target]];
    }
}
void ProbePage::home() {
    [native_->view loadHTMLString:
        @"<!doctype html><meta charset=utf-8><title>WebKit test page</title>"
         @"<style>body{font:16px -apple-system;padding:48px;color:#213e35;background:#edf3ee}input{font:inherit;padding:12px;width:75%}a{color:#276452}</style>"
         @"<h1>Oriel / WebKit</h1><p>Native WebKit surface. Test typing and focus here using dummy text.</p>"
         @"<input autocomplete=off placeholder='Type a test phrase'><p><a href='https://example.com'>Open example.com</a></p>"
        baseURL:nil];
}
void ProbePage::back() { if (canGoBack()) [native_->view goBack]; }
void ProbePage::forward() { if (canGoForward()) [native_->view goForward]; }
void ProbePage::reloadOrStop() {
    if (loading_) {
        [native_->view stopLoading];
        publish(false);
    } else {
        [native_->view reload];
    }
}

TypingFeedback::TypingFeedback(QString path) : path_(std::move(path)) {}
TypingFeedback::~TypingFeedback() {
    NSSound *sound = static_cast<NSSound *>(sound_);
    [sound stop];
    [sound release];
}
void TypingFeedback::play() {
    @autoreleasepool {
        if (!initialized_) {
            initialized_ = true;
            NSSound *sound = [[NSSound alloc] initWithContentsOfFile:path_.toNSString() byReference:NO];
            [sound setVolume:0.22f];
            sound_ = sound;
        }
        NSSound *sound = static_cast<NSSound *>(sound_);
        if (sound && ![sound isPlaying])
            [sound play];
    }
}

// Real WebKit cookie-store API; two independent ephemeral stores, no network.
static void testIsolation() {
    WKWebsiteDataStore *first = [[WKWebsiteDataStore nonPersistentDataStore] retain];
    WKWebsiteDataStore *second = [[WKWebsiteDataStore nonPersistentDataStore] retain];
    NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:@{
        NSHTTPCookieName: @"oriel_probe", NSHTTPCookieValue: @"fixture",
        NSHTTPCookieDomain: @"oriel-probe.invalid", NSHTTPCookiePath: @"/"
    }];
    if (!cookie || first.isPersistent || second.isPersistent || first == second) {
        [first release]; [second release];
        QCoreApplication::exit(1);
        return;
    }
    [first.httpCookieStore setCookie:cookie completionHandler:^{
        [first.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
            bool found = false;
            for (NSHTTPCookie *c in cookies)
                if ([c.name isEqualToString:@"oriel_probe"]) found = true;
            [second.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *other) {
                bool leaked = false;
                for (NSHTTPCookie *c in other)
                    if ([c.name isEqualToString:@"oriel_probe"]) leaked = true;
                [first release]; [second release];
                if (found && !leaked)
                    qInfo("PASS — isolated WebKit cookie stores");
                else
                    qCritical("FAIL — WebKit cookie isolation");
                QCoreApplication::exit(found && !leaked ? 0 : 1);
            }];
        }];
    }];
}

int main(int argc, char **argv) {
    QGuiApplication app(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("OrielWebKitProbe"));
    QCoreApplication::setApplicationName(QStringLiteral("OrielWebKitProbe"));
    const QStringList args = app.arguments();
    if (args.size() == 2 && args.at(1) == QStringLiteral("--self-test")) {
        QTimer::singleShot(0, &app, testIsolation);
        QTimer::singleShot(15000, &app, [] {
            qCritical("FAIL — WebKit cookie test timeout");
            QCoreApplication::exit(1);
        });
        return app.exec();
    }
    if (args.size() != 3)
        return 2;
    QQuickStyle::setStyle(QStringLiteral("Basic"));
    ProbePage first, second;
    if (!first.nativeWindow() || !second.nativeWindow()) {
        qCritical("FAIL — Qt could not wrap the native WKWebView");
        return 1;
    }
    TypingFeedback feedback(args.at(2));
    QQmlApplicationEngine engine;
    engine.rootContext()->setContextProperty(QStringLiteral("firstPage"), &first);
    engine.rootContext()->setContextProperty(QStringLiteral("secondPage"), &second);
    engine.rootContext()->setContextProperty(QStringLiteral("typingFeedback"), &feedback);
    engine.load(QUrl::fromLocalFile(args.at(1)));
    if (engine.rootObjects().isEmpty())
        return 1;
    return app.exec();
}
