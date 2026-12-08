//! The privileged UI bridge is never registered in a website WebChannel.
//! Login offers use a separate isolated-world receiver with no access to the vault.
//! All authoritative browser state and persistence live in `oriel-core`.

#[cxx_qt::bridge(namespace = "oriel")]
pub mod ffi {
    #[namespace = ""]
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qproperty(QString, state_json, cxx_name = "stateJson")]
        #[qproperty(QString, error_message, cxx_name = "errorMessage")]
        #[qproperty(QString, storage_root, cxx_name = "storageRoot")]
        #[qproperty(bool, ready)]
        #[qproperty(bool, closing)]
        #[qproperty(QString, vault_status_json, cxx_name = "vaultStatusJson")]
        #[qproperty(QString, translation_endpoint, cxx_name = "translationEndpoint")]
        type BrowserBackend = super::BrowserBackendRust;

        #[qinvokable]
        fn initialize(self: Pin<&mut BrowserBackend>);

        #[qinvokable]
        fn dispatch(self: Pin<&mut BrowserBackend>, action: &QString, payload: &QString)
            -> QString;

        #[qinvokable]
        fn shutdown(self: Pin<&mut BrowserBackend>) -> bool;

        #[qinvokable]
        #[cxx_name = "dismissError"]
        fn dismiss_error(self: Pin<&mut BrowserBackend>);

        #[qinvokable]
        #[cxx_name = "localSuggestions"]
        fn local_suggestions(self: &BrowserBackend, query: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "canonicalOrigin"]
        fn canonical_origin(self: &BrowserBackend, url: &QString) -> QString;

        #[qinvokable]
        #[cxx_name = "sameDocumentUrl"]
        fn same_document_url(self: &BrowserBackend, left: &QString, right: &QString) -> bool;

        #[qinvokable]
        #[cxx_name = "translationCaptureScript"]
        fn translation_capture_script(self: &BrowserBackend) -> QString;

        #[qinvokable]
        #[cxx_name = "vaultCommand"]
        fn vault_command(self: Pin<&mut BrowserBackend>, action: &QString, payload: &QString);

        #[qinvokable]
        #[cxx_name = "lockSensitiveData"]
        fn lock_sensitive_data(self: Pin<&mut BrowserBackend>);

        #[qsignal]
        #[cxx_name = "vaultResult"]
        fn vault_result(self: Pin<&mut BrowserBackend>, request_id: QString, result: QString);

        #[qinvokable]
        #[cxx_name = "prepareTranslation"]
        fn prepare_translation(
            self: Pin<&mut BrowserBackend>,
            from: &QString,
            to: &QString,
            allow_download: bool,
            request_id: &QString,
        );

        #[qinvokable]
        #[cxx_name = "cancelTranslation"]
        fn cancel_translation(self: Pin<&mut BrowserBackend>, request_id: &QString);

        #[qsignal]
        #[cxx_name = "translationResult"]
        fn translation_result(self: Pin<&mut BrowserBackend>, request_id: QString, result: QString);
    }

    impl cxx_qt::Threading for BrowserBackend {}
}

mod context;
mod document;
mod translation;
mod vault;

use crate::services::VaultWorker;
use cxx_qt::{CxxQtType, Threading};
use cxx_qt_lib::QString;
use directories::ProjectDirs;
use document::same_page_url;
use oriel_core::Core;
use oriel_translation::TranslationService;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex,
};

pub struct BrowserBackendRust {
    state_json: QString,
    published_notice: String,
    error_message: QString,
    storage_root: QString,
    ready: bool,
    closing: bool,
    initializing: bool,
    core: Option<Core>,
    active_profile: String,
    vault_status_json: QString,
    translation_endpoint: QString,
    vault_worker: Option<VaultWorker>,
    vault_pending: usize,
    vault_epoch: u64,
    translator: Arc<Mutex<Option<Arc<TranslationService>>>>,
    translation_preparing: bool,
    translation_request_id: String,
    translation_cancel: Arc<AtomicBool>,
}

impl Default for BrowserBackendRust {
    fn default() -> Self {
        Self {
            state_json: QString::from(
                r#"{"revision":0,"tabs":[],"panes":[],"profiles":[],"spaces":[],"bookmarks":[],"history":[],"settings":{},"route":"browser","mode":"single","active_id":"","active_profile":"","active_space":"","notice":""}"#,
            ),
            published_notice: String::new(),
            error_message: QString::default(),
            storage_root: QString::default(),
            ready: false,
            closing: false,
            initializing: false,
            core: None,
            active_profile: String::new(),
            vault_status_json: QString::from(
                r#"{"unlocked":false,"exists":false,"busy":false,"profile_id":""}"#,
            ),
            translation_endpoint: QString::default(),
            vault_worker: None,
            vault_pending: 0,
            vault_epoch: 0,
            translator: Arc::new(Mutex::new(None)),
            translation_preparing: false,
            translation_request_id: String::new(),
            translation_cancel: Arc::new(AtomicBool::new(false)),
        }
    }
}

fn data_directory() -> Result<PathBuf, String> {
    // Explicit package smoke mode uses a new, empty profile. Never fall back
    // to the real profile if the test configuration is incomplete.
    if std::env::args_os().any(|arg| arg == "--oriel-package-smoke-test") {
        return std::env::var_os("ORIEL_PACKAGE_SMOKE_DATA_DIR")
            .map(PathBuf::from)
            .filter(|path| path.is_absolute() && path.is_dir())
            .ok_or_else(|| "Missing isolated package smoke profile".to_owned());
    }
    // A separate directory protects the Electron profile and its encrypted
    // session format. Import must be explicit and format-aware.
    if let Some(path) = std::env::var_os("ORIEL_TEST_DATA_DIR") {
        if cfg!(debug_assertions) {
            return Ok(PathBuf::from(path));
        }
    }
    ProjectDirs::from("org", "Oriel", "Oriel Browser Rust")
        .map(|dirs| dirs.data_local_dir().to_path_buf())
        .ok_or_else(|| "Nie można ustalić katalogu danych użytkownika.".to_owned())
}

fn failure(message: &str) -> QString {
    QString::from(json!({"ok": false, "error": message}).to_string())
}

impl ffi::BrowserBackend {
    pub fn initialize(mut self: Pin<&mut Self>) {
        if self.rust().initializing || self.rust().core.is_some() {
            return;
        }
        let path = match data_directory() {
            Ok(path) => path,
            Err(error) => {
                self.as_mut().set_error_message(QString::from(error));
                return;
            }
        };
        self.as_mut()
            .set_storage_root(QString::from(path.to_string_lossy().as_ref()));
        self.as_mut().rust_mut().initializing = true;
        let qt_thread = self.qt_thread();
        let spawn = std::thread::Builder::new()
            .name("oriel-profile-loader".to_owned())
            .spawn(move || {
                let loaded = Core::load(path);
                let _ = qt_thread.queue(move |mut backend| {
                    backend.as_mut().rust_mut().initializing = false;
                    if *backend.closing() {
                        return;
                    }
                    match loaded {
                        Ok(core) => {
                            let snapshot = core.snapshot();
                            let state = snapshot.to_string();
                            backend.as_mut().rust_mut().active_profile =
                                snapshot["active_profile"].as_str().unwrap_or("").to_owned();
                            backend.as_mut().rust_mut().published_notice =
                                snapshot["notice"].as_str().unwrap_or("").to_owned();
                            backend.as_mut().rust_mut().core = Some(core);
                            backend.as_mut().set_state_json(QString::from(state));
                            backend.as_mut().set_ready(true);
                        }
                        Err(message) => {
                            backend.as_mut().set_error_message(QString::from(message));
                        }
                    }
                });
            });
        if let Err(error) = spawn {
            self.as_mut().rust_mut().initializing = false;
            self.as_mut().set_error_message(QString::from(format!(
                "Nie można uruchomić odczytu profilu: {error}"
            )));
        }
    }

    pub fn dispatch(mut self: Pin<&mut Self>, action: &QString, payload: &QString) -> QString {
        if !*self.ready() || *self.closing() {
            return failure("Profil nie jest jeszcze gotowy.");
        }
        let action = action.to_string();
        let payload = payload.to_string();
        if payload.len() > 2 * 1024 * 1024 || action.len() > 80 {
            return failure("Przekroczono dozwolony rozmiar polecenia.");
        }
        let value: Value = match serde_json::from_str(&payload) {
            Ok(Value::Object(value)) => Value::Object(value),
            Ok(_) => return failure("Polecenie wymaga obiektu danych."),
            Err(_) => return failure("Nieprawidłowe dane polecenia."),
        };
        let result = {
            let backend = self.as_mut().rust_mut().get_mut();
            let Some(core) = &mut backend.core else {
                return failure("Profil jest niedostępny.");
            };
            core.dispatch_if_changed(&action, value, &backend.published_notice)
        };
        let state = match result {
            Ok(Some(state)) => state,
            Ok(None) => return self.state_json().clone(),
            Err(message) => {
                self.as_mut().set_error_message(QString::from(&message));
                return failure(&message);
            }
        };

        let encoded = QString::from(state.to_string());
        let profile = state["active_profile"].as_str().unwrap_or("");
        let profile_changed = profile != self.rust().active_profile;
        let state_changed = self.state_json() != &encoded;
        // Vault invalidation can emit a synchronous signal before stateJsonChanged.
        // Stage both values so a command from either signal sees the published state.
        self.as_mut().rust_mut().published_notice =
            state["notice"].as_str().unwrap_or("").to_owned();
        if state_changed {
            self.as_mut().rust_mut().state_json = encoded.clone();
        }
        if profile_changed {
            self.as_mut().rust_mut().active_profile = profile.to_owned();
            self.rust()
                .translation_cancel
                .store(true, Ordering::Release);
            self.as_mut().invalidate_vault(profile);
        }
        if state_changed && self.state_json() == &encoded {
            self.as_mut().state_json_changed();
        }
        if profile_changed
            && self.rust().vault_worker.is_some()
            && self.rust().active_profile == profile
        {
            self.as_mut()
                .vault_command(&QString::from("status"), &QString::from("{}"));
        }
        // A reentrant command may have replaced stateJson since this command ran.
        encoded
    }

    pub fn shutdown(mut self: Pin<&mut Self>) -> bool {
        if *self.closing() {
            return true;
        }
        if self.rust().vault_pending > 0 {
            self.as_mut().set_error_message(QString::from(
                "Poczekaj na zakończenie operacji sejfu przed zamknięciem aplikacji.",
            ));
            return false;
        }
        // Only the explicit close path waits for durability. Navigation and
        // animation handlers never perform disk I/O or wait for a flush.
        let result = match self.as_mut().rust_mut().core.as_mut() {
            Some(core) => core.flush(),
            None => Ok(()),
        };
        match result {
            Ok(()) => {
                self.rust()
                    .translation_cancel
                    .store(true, Ordering::Release);
                self.as_mut().rust_mut().vault_worker.take();
                self.as_mut().set_closing(true);
                true
            }
            Err(message) => {
                self.as_mut().set_error_message(QString::from(format!(
                    "Nie udało się dokończyć zapisu. Okno pozostaje otwarte: {message}"
                )));
                false
            }
        }
    }

    pub fn dismiss_error(self: Pin<&mut Self>) {
        self.set_error_message(QString::default());
    }

    pub fn local_suggestions(&self, query: &QString) -> QString {
        let result = self
            .rust()
            .core
            .as_ref()
            .map(|core| core.suggestions(&query.to_string()))
            .unwrap_or_else(|| json!([]));
        QString::from(result.to_string())
    }

    pub fn canonical_origin(&self, url: &QString) -> QString {
        QString::from(oriel_vault::canonical_origin(&url.to_string()).unwrap_or_default())
    }

    pub fn same_document_url(&self, left: &QString, right: &QString) -> bool {
        same_page_url(&left.to_string(), &right.to_string())
    }
}
