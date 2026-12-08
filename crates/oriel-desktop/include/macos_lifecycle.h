#pragma once

#include <QObject>
#include <QStringList>

namespace oriel::platform {
QStringList macos_preferred_localizations();
// The QObject parent owns the monitor and unregisters notifications on teardown.
void install_macos_lifecycle_monitor(QObject *qmlRoot);
} // namespace oriel::platform
