mod backend;
mod platform;
mod security_launch;
mod services;

use cxx_qt_lib::{QGuiApplication, QQmlApplicationEngine, QUrl};
use std::process::ExitCode;

fn main() -> ExitCode {
    // Do this before initializing Qt/Chromium, including isolated smoke runs.
    if security_launch::unsafe_startup() {
        eprintln!(
            "Oriel Browser: refused external WebEngine configuration or unsafe startup flags."
        );
        return ExitCode::FAILURE;
    }
    // Reject malformed smoke invocations before Qt or real user settings load.
    if std::env::args_os().any(|arg| arg == "--oriel-package-smoke-test") {
        let id_ok = std::env::var("ORIEL_PACKAGE_SMOKE_ID")
            .ok()
            .is_some_and(|id| id.len() == 32 && id.bytes().all(|b| b.is_ascii_hexdigit()));
        let data_ok = std::env::var_os("ORIEL_PACKAGE_SMOKE_DATA_DIR")
            .map(std::path::PathBuf::from)
            .is_some_and(|path| {
                path.is_absolute()
                    && path.is_dir()
                    && std::fs::read_dir(path).is_ok_and(|mut items| items.next().is_none())
            });
        if !id_ok || !data_ok {
            eprintln!("ORIEL_PACKAGE_SMOKE_FAILED: invalid isolated test configuration");
            return ExitCode::FAILURE;
        }
    }
    platform::ffi::prepare_application();
    let mut application = QGuiApplication::new();
    if application.is_null() {
        eprintln!("Oriel Browser: could not create the application.");
        return ExitCode::FAILURE;
    }
    platform::ffi::configure_application();
    let mut engine = QQmlApplicationEngine::new();
    let Some(mut qml) = engine.as_mut() else {
        eprintln!("Oriel Browser: could not create the QML engine.");
        return ExitCode::FAILURE;
    };
    qml.as_mut()
        .load(&QUrl::from("qrc:/qt/qml/Oriel/Browser/qml/Main.qml"));
    if !platform::ffi::has_root_objects(&engine) {
        eprintln!("Oriel Browser: the interface could not be loaded; see the QML errors above.");
        return ExitCode::FAILURE;
    }
    platform::ffi::install_lifecycle_hooks(&engine);
    let code = application.as_mut().unwrap().exec();
    // Drop the QML objects (and browser profiles) before the Qt application.
    drop(engine);
    drop(application);
    if code == 0 {
        ExitCode::SUCCESS
    } else {
        ExitCode::FAILURE
    }
}
