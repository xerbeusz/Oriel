#pragma once

#include <QQmlApplicationEngine>
#include "rust/cxx.h"

namespace oriel::platform {
void prepare_application();
bool remember_master_password(rust::Str profile, rust::Str password);
rust::String read_master_password(rust::Str profile);
bool forget_master_password(rust::Str profile);
void configure_application();
void play_ui_sound();
bool has_root_objects(const QQmlApplicationEngine &engine);
void install_lifecycle_hooks(const QQmlApplicationEngine &engine);
} // namespace oriel::platform
