mod backend;
mod platform;
mod security_launch;
mod services;

use cxx_qt_lib::{QGuiApplication, QQmlApplicationEngine, QUrl};
use std::process::ExitCode;

const PACKAGE: &str = "--oriel-package-smoke-test";
const PERFORMANCE: &str = "--oriel-performance-check";

fn valid_performance_args(args: &[std::ffi::OsString], data: Option<&std::ffi::OsStr>) -> bool {
    if !args
        .iter()
        .any(|arg| arg.to_string_lossy().starts_with(PERFORMANCE))
    {
        return true;
    }
    let [_, package, origin, downloads, mode, seconds] = args else {
        return false;
    };
    if package != PACKAGE || mode != PERFORMANCE {
        return false;
    }
    let Some(port) = origin
        .to_str()
        .and_then(|s| s.strip_prefix("http://127.0.0.1:"))
        .and_then(|s| s.strip_suffix('/'))
        .filter(|s| s.bytes().all(|b| b.is_ascii_digit()))
        .and_then(|s| s.parse::<u16>().ok())
    else {
        return false;
    };
    let seconds_ok = seconds
        .to_str()
        .filter(|s| s.bytes().all(|b| b.is_ascii_digit()))
        .and_then(|s| s.parse::<u32>().ok())
        .is_some_and(|s| (1..=7200).contains(&s));
    let path = std::path::Path::new(downloads);
    let distinct =
        path.canonicalize().ok() != data.and_then(|d| std::path::Path::new(d).canonicalize().ok());
    port != 0
        && seconds_ok
        && distinct
        && path.is_absolute()
        && std::fs::read_dir(path).is_ok_and(|mut items| items.next().is_none())
}

fn main() -> ExitCode {
    // Do this before initializing Qt/Chromium, including isolated smoke runs.
    if security_launch::unsafe_startup() {
        eprintln!(
            "Oriel Browser: refused external WebEngine configuration or unsafe startup flags."
        );
        return ExitCode::FAILURE;
    }
    // Reject malformed smoke invocations before Qt or real user settings load.
    let args: Vec<_> = std::env::args_os().collect();
    if !valid_performance_args(
        &args,
        std::env::var_os("ORIEL_PACKAGE_SMOKE_DATA_DIR").as_deref(),
    ) {
        eprintln!("ORIEL_PERFORMANCE_ARGUMENT_ERROR");
        return ExitCode::FAILURE;
    }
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

#[cfg(test)]
mod performance_arguments_tests {
    use super::{valid_performance_args, PACKAGE, PERFORMANCE};
    use std::ffi::OsString;

    #[test]
    fn performance_requires_isolated_empty_downloads_and_exact_nested_arguments() {
        let root = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        let data = root.join("data");
        let downloads = root.join("downloads");
        std::fs::create_dir_all(&data).unwrap();
        std::fs::create_dir(&downloads).unwrap();
        let args = [
            OsString::from("oriel-browser"),
            PACKAGE.into(),
            "http://127.0.0.1:1234/".into(),
            downloads.clone().into_os_string(),
            PERFORMANCE.into(),
            "7200".into(),
        ];
        let valid = |args: &[OsString]| valid_performance_args(args, Some(data.as_os_str()));
        assert!(valid(&args));
        assert!(valid(&[PACKAGE.into(), "--oriel-auth-debug".into()]));
        assert!(!valid(&[PERFORMANCE.into()]));
        assert!(!valid(&args[..5]));
        for (index, malformed) in [
            (1, "--other-mode"),
            (2, "https://127.0.0.1:443/"),
            (2, "http://127.0.0.1:0/"),
            (2, "http://127.0.0.1:1234/extra"),
            (3, "relative"),
            (4, "--oriel-performance-check=yes"),
            (5, "7201"),
            (5, "0"),
        ] {
            let mut copy = args.clone();
            copy[index] = malformed.into();
            assert!(!valid(&copy));
        }
        let mut same = args.clone();
        same[3] = data.as_os_str().to_owned();
        assert!(!valid(&same));
        std::fs::write(downloads.join("existing"), b"x").unwrap();
        assert!(!valid(&args));
        std::fs::remove_dir_all(root).unwrap();
    }
}
