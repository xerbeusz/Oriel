#pragma once

#include <QObject>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QImage>
#include <QColor>
#include <QImageReader>
#include <QImageWriter>
#include <QPainter>
#include <QPainterPath>
#include <QRegularExpression>
#include <QSaveFile>
#include <QTemporaryDir>
#include <QUrl>
#include <QUuid>
#include <QVariantMap>
#include <algorithm>
#include <cmath>
#include <utility>

namespace oriel::platform {

// Only the privileged browser UI imports this object. No renderer WebChannel
// exposes it. Profile IDs are stable and assets are stored below the backend's
// own data root, including the isolated package-test root.
class AppearanceImages final : public QObject {
    Q_OBJECT
    Q_PROPERTY(int revision READ revision NOTIFY changed)
  public:
    explicit AppearanceImages(QObject *parent = nullptr) : QObject(parent) {}
    int revision() const { return revision_; }

    Q_INVOKABLE QUrl asset(const QString &root, const QString &profile, const QString &kind,
                           int revision) const {
        Q_UNUSED(revision);
        const QString dir = profileDirectory(root, profile, false);
        if (dir.isEmpty() || !validKind(kind))
            return {};
        const QString name = manifestName(dir, kind);
        if (name.isEmpty())
            return {};
        const QFileInfo file(QDir(dir).filePath(name));
        if (!file.isFile() || file.isSymLink())
            return {};
        return QUrl::fromLocalFile(file.absoluteFilePath());
    }

    Q_INVOKABLE QVariantMap prepare(const QUrl &url, const QString &profile, const QString &kind) {
        clearPreview();
        if (!validProfile(profile) || !validKind(kind) || !url.isLocalFile() ||
            !url.host().isEmpty())
            return error(QStringLiteral("Wybierz lokalny plik obrazu."));
        const QFileInfo file(url.toLocalFile());
        if (!file.isFile() || file.size() <= 0 || file.size() > 40LL * 1024 * 1024 ||
            !previewDir_.isValid())
            return error(QStringLiteral("Nie można odczytać obrazu (limit 40 MB)."));
        QImageReader reader(file.absoluteFilePath());
        reader.setDecideFormatFromContent(true);
        reader.setAutoTransform(true);
        const QByteArray format = reader.format().toLower();
        if (format != "png" && format != "jpeg" && format != "jpg" && format != "webp")
            return error(QStringLiteral("Obsługiwane formaty: PNG, JPEG i WebP."));
        const QSize original = reader.size();
        if (!original.isValid() || original.width() < 1 || original.height() < 1 ||
            qint64(original.width()) * original.height() > 40000000LL)
            return error(QStringLiteral("Nieprawidłowe wymiary lub obraz większy niż 40 MP."));
        if (original.width() > 4096 || original.height() > 4096)
            reader.setScaledSize(original.scaled(4096, 4096, Qt::KeepAspectRatio));
        QImage image = reader.read();
        if (image.isNull() || image.width() < 1 || image.height() < 1 || image.width() > 4096 ||
            image.height() > 4096)
            return error(QStringLiteral("Nie udało się zdekodować obrazu."));
        // Retain a bounded, oriented image, not the original file path.
        image = image.convertToFormat(QImage::Format_ARGB32_Premultiplied);
        const QString token = QUuid::createUuid().toString(QUuid::Id128);
        const QString preview = QDir(previewDir_.path()).filePath(token + QStringLiteral(".png"));
        if (!writeImage(preview, image, "png", -1))
            return error(QStringLiteral("Nie udało się przygotować podglądu."));
        image_ = std::move(image);
        token_ = token;
        profile_ = profile;
        kind_ = kind;
        preview_ = preview;
        return {{QStringLiteral("ok"), true},
                {QStringLiteral("token"), token_},
                {QStringLiteral("url"), QUrl::fromLocalFile(preview_)},
                {QStringLiteral("width"), image_.width()},
                {QStringLiteral("height"), image_.height()}};
    }

    Q_INVOKABLE void cancel(const QString &token) {
        if (!token.isEmpty() && token == token_)
            clearPreview();
    }

    Q_INVOKABLE QVariantMap commit(const QString &root, const QString &profile, const QString &kind,
                                   const QString &token, double cx, double cy, double zoom) {
        if (token.isEmpty() || token != token_ || profile != profile_ || kind != kind_ ||
            image_.isNull() || !std::isfinite(cx) || !std::isfinite(cy) || !std::isfinite(zoom) ||
            zoom < 1 || zoom > 4)
            return error(QStringLiteral("Podgląd jest nieaktualny. Wybierz obraz ponownie."));
        const QString dir = profileDirectory(root, profile, true);
        if (dir.isEmpty())
            return error(QStringLiteral("Katalog danych profilu jest niedostępny."));
        const bool avatar = kind == QStringLiteral("avatar");
        const QSize target = avatar ? QSize(256, 256) : QSize(2560, 1440);
        const QRectF source = cropRect(image_.size(), target, cx, cy, zoom);
        QImage result(target, QImage::Format_ARGB32_Premultiplied);
        result.fill(avatar ? Qt::transparent : Qt::black);
        {
            QPainter painter(&result);
            painter.setRenderHint(QPainter::SmoothPixmapTransform, true);
            painter.drawImage(QRectF(QPointF(0, 0), QSizeF(target)), image_, source);
        }
        if (avatar) {
            QImage mask(target, QImage::Format_ARGB32_Premultiplied);
            mask.fill(Qt::transparent);
            {
                QPainter painter(&mask);
                painter.setRenderHint(QPainter::Antialiasing, true);
                painter.setPen(Qt::NoPen);
                painter.setBrush(Qt::white);
                painter.drawEllipse(QRectF(0, 0, target.width(), target.height()));
            }
            QPainter painter(&result);
            painter.setCompositionMode(QPainter::CompositionMode_DestinationIn);
            painter.drawImage(0, 0, mask);
        }
        const QString previous = manifestName(dir, kind);
        const QString name = kind + QStringLiteral("-") +
                             QUuid::createUuid().toString(QUuid::Id128) +
                             (avatar ? QStringLiteral(".png") : QStringLiteral(".jpg"));
        const QString output = QDir(dir).filePath(name);
        if (!writeImage(output, result, avatar ? "png" : "jpeg", avatar ? -1 : 92))
            return error(QStringLiteral("Nie udało się zapisać obrazu."));
        const QString manifestPath = QDir(dir).filePath(kind + QStringLiteral(".current"));
        if (QFileInfo(manifestPath).isSymLink() || !writeBytes(manifestPath, name.toUtf8())) {
            QFile::remove(output);
            return error(QStringLiteral("Nie udało się zachować ustawienia obrazu."));
        }
        if (!previous.isEmpty() && previous != name) {
            const QString old = QDir(dir).filePath(previous);
            if (!QFileInfo(old).isSymLink())
                QFile::remove(old);
        }
        clearPreview();
        ++revision_;
        emit changed();
        return {{QStringLiteral("ok"), true}, {QStringLiteral("url"), QUrl::fromLocalFile(output)}};
    }

    Q_INVOKABLE bool reset(const QString &root, const QString &profile, const QString &kind) {
        if (!validKind(kind) || !validProfile(profile))
            return false;
        const QString dir = profileDirectory(root, profile, false);
        if (dir.isEmpty())
            return false;
        const QString manifest = QDir(dir).filePath(kind + QStringLiteral(".current"));
        const QFileInfo info(manifest);
        if (info.isSymLink())
            return false;
        const QString previous = manifestName(dir, kind);
        if (info.exists() && !QFile::remove(manifest))
            return false;
        if (!previous.isEmpty()) {
            const QString old = QDir(dir).filePath(previous);
            if (!QFileInfo(old).isSymLink())
                QFile::remove(old);
        }
        ++revision_;
        emit changed();
        return true;
    }

    // Called only by the isolated packaging test, using synthetic images.
    Q_INVOKABLE bool selfTest() {
        QTemporaryDir scratch;
        if (!scratch.isValid())
            return false;
        QImage original(120, 80, QImage::Format_ARGB32_Premultiplied);
        original.fill(Qt::red);
        {
            QPainter painter(&original);
            painter.fillRect(QRect(60, 0, 60, 80), Qt::blue);
        }
        const QString input = QDir(scratch.path()).filePath(QStringLiteral("input.png"));
        if (!writeImage(input, original, "png", -1))
            return false;
        const QString one = QStringLiteral("test-profile-one"),
                      two = QStringLiteral("test-profile-two");
        const QString avatar = QStringLiteral("avatar"), wallpaper = QStringLiteral("wallpaper");
        auto prepared = prepare(QUrl::fromLocalFile(input), one, avatar);
        if (!prepared.value(QStringLiteral("ok")).toBool())
            return false;
        auto token = prepared.value(QStringLiteral("token")).toString();
        if (commit(scratch.path(), two, avatar, token, .5, .5, 1)
                .value(QStringLiteral("ok"))
                .toBool())
            return false;
        if (!commit(scratch.path(), one, avatar, token, .5, .5, 1)
                 .value(QStringLiteral("ok"))
                 .toBool())
            return false;
        const QImage a(asset(scratch.path(), one, avatar, revision()).toLocalFile());
        if (a.size() != QSize(256, 256) || a.pixelColor(0, 0).alpha() != 0 ||
            a.pixelColor(128, 128).alpha() != 255 ||
            !asset(scratch.path(), two, avatar, revision()).isEmpty())
            return false;
        prepared = prepare(QUrl::fromLocalFile(input), one, wallpaper);
        if (!prepared.value(QStringLiteral("ok")).toBool())
            return false;
        token = prepared.value(QStringLiteral("token")).toString();
        if (!commit(scratch.path(), one, wallpaper, token, 0, 0, 2)
                 .value(QStringLiteral("ok"))
                 .toBool())
            return false;
        const QImage w(asset(scratch.path(), one, wallpaper, revision()).toLocalFile());
        if (w.size() != QSize(2560, 1440) || w.pixelColor(1280, 720).red() < 200)
            return false;
        return reset(scratch.path(), one, avatar) &&
               asset(scratch.path(), one, avatar, revision()).isEmpty() &&
               !asset(scratch.path(), one, wallpaper, revision()).isEmpty();
    }

  signals:
    void changed();

  private:
    int revision_ = 0;
    QTemporaryDir previewDir_;
    QImage image_;
    QString token_, profile_, kind_, preview_;

    static QVariantMap error(const QString &message) {
        return {{QStringLiteral("ok"), false}, {QStringLiteral("error"), message}};
    }
    static bool validProfile(const QString &profile) {
        static const QRegularExpression valid(QStringLiteral("^[A-Za-z0-9_-]{1,80}$"));
        return valid.match(profile).hasMatch();
    }
    static bool validKind(const QString &kind) {
        return kind == QStringLiteral("avatar") || kind == QStringLiteral("wallpaper");
    }
    static QString profileDirectory(const QString &root, const QString &profile, bool create) {
        const QFileInfo rootInfo(root);
        if (!validProfile(profile) || !rootInfo.isAbsolute() || !rootInfo.isDir() ||
            rootInfo.isSymLink())
            return {};
        const QString base = rootInfo.canonicalFilePath();
        if (base.isEmpty())
            return {};
        QString path = QDir(base).filePath(QStringLiteral("appearance"));
        for (const QString &next : {path, QDir(path).filePath(profile)}) {
            const QFileInfo info(next);
            if (info.isSymLink() || (info.exists() && !info.isDir()))
                return {};
            if (!info.exists() && (!create || !QDir().mkdir(next)))
                return {};
            path = next;
        }
        return path;
    }
    static QString manifestName(const QString &dir, const QString &kind) {
        const QString path = QDir(dir).filePath(kind + QStringLiteral(".current"));
        const QFileInfo info(path);
        if (!info.isFile() || info.isSymLink() || info.size() > 128)
            return {};
        QFile f(path);
        if (!f.open(QIODevice::ReadOnly))
            return {};
        const QString name = QString::fromUtf8(f.readAll()).trimmed();
        const QString suffix =
            kind == QStringLiteral("avatar") ? QStringLiteral("png") : QStringLiteral("jpg");
        const QRegularExpression valid(QStringLiteral("^") + kind +
                                       QStringLiteral("-[0-9a-f]{32}\\.") + suffix +
                                       QStringLiteral("$"));
        return valid.match(name).hasMatch() ? name : QString();
    }
    static QRectF cropRect(const QSize &original, const QSize &target, double cx, double cy,
                           double zoom) {
        const double ratio = double(target.width()) / target.height();
        const double cw = std::min(double(original.width()), original.height() * ratio) / zoom;
        const double ch = cw / ratio;
        const double x =
            std::clamp(cx * original.width() - cw / 2, 0.0, std::max(0.0, original.width() - cw));
        const double y =
            std::clamp(cy * original.height() - ch / 2, 0.0, std::max(0.0, original.height() - ch));
        return QRectF(x, y, cw, ch);
    }
    static bool writeBytes(const QString &path, const QByteArray &bytes) {
        QSaveFile f(path);
        f.setDirectWriteFallback(false);
        if (!f.open(QIODevice::WriteOnly) || f.write(bytes) != bytes.size())
            return false;
        return f.commit();
    }
    static bool writeImage(const QString &path, const QImage &image, const QByteArray &format,
                           int quality) {
        if (image.isNull())
            return false;
        QSaveFile f(path);
        f.setDirectWriteFallback(false);
        if (!f.open(QIODevice::WriteOnly))
            return false;
        QImageWriter writer(&f, format);
        if (quality >= 0)
            writer.setQuality(quality);
        if (!writer.write(image))
            return false;
        return f.commit();
    }
    void clearPreview() {
        if (!preview_.isEmpty())
            QFile::remove(preview_);
        preview_.clear();
        token_.clear();
        profile_.clear();
        kind_.clear();
        image_ = QImage();
    }
};
} // namespace oriel::platform
