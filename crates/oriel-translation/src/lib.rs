//! Offline Bergamot translation assets and a strictly local model broker.
//!
//! `prepare` is blocking and belongs on a worker thread. It downloads only after
//! explicit pack consent, never accepts page text, and verifies every cached or
//! downloaded model. Actual inference runs in the trusted isolated WebEngine
//! page served by `endpoint`, never in the visited website's JavaScript realm.

mod cache;
mod registry;
mod server;

pub use registry::languages;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc, Mutex, TryLockError,
};
use std::thread::JoinHandle;

pub(crate) struct State {
    registry: registry::Registry,
    cache: cache::Cache,
    preparation: Mutex<()>,
}

pub(crate) fn check_cancelled(cancel: &AtomicBool) -> Result<(), String> {
    if cancel.load(Ordering::Acquire) {
        Err("translation_cancelled".into())
    } else {
        Ok(())
    }
}

impl State {
    fn new(root: PathBuf) -> Result<Self, String> {
        Ok(Self {
            registry: registry::Registry::load()?,
            cache: cache::Cache::new(root)?,
            preparation: Mutex::new(()),
        })
    }

    fn prepare(&self, from: &str, to: &str, allow_download: bool) -> Result<Value, String> {
        self.prepare_cancellable(from, to, allow_download, &AtomicBool::new(false))
    }

    fn prepare_cancellable(
        &self,
        from: &str,
        to: &str,
        allow_download: bool,
        cancel: &AtomicBool,
    ) -> Result<Value, String> {
        // A newer UI request may arrive while a cancelled download unwinds.
        // Waiting for that preparation must itself remain cancellable.
        let _guard = loop {
            check_cancelled(cancel)?;
            match self.preparation.try_lock() {
                Ok(guard) => break guard,
                Err(TryLockError::WouldBlock) => {
                    std::thread::sleep(std::time::Duration::from_millis(20))
                }
                Err(TryLockError::Poisoned(_)) => {
                    return Err("translation_preparation_failed".into())
                }
            }
        };
        let from = registry::language(from)?;
        let to = registry::language(to)?;
        let route = self.registry.route(&from, &to)?;
        let files = self.registry.selected_files(&route);
        let mut missing = Vec::new();
        for file in &files {
            check_cancelled(cancel)?;
            if !self.cache.verified_cancellable(file, cancel)? {
                missing.push(file);
            }
        }
        let total_bytes: u64 = files.iter().map(|file| file.size).sum();
        let download_bytes: u64 = missing.iter().map(|file| file.size).sum();
        let route: Vec<_> = route
            .iter()
            .map(|pair| json!({"from":&pair[..2], "to":&pair[2..]}))
            .collect();
        if !missing.is_empty() && !allow_download {
            return Ok(json!({
                "status":"permission_required", "from":from, "to":to, "route":route,
                "cached":false, "total_bytes":total_bytes, "download_bytes":download_bytes,
                "file_count":files.len(), "missing_file_count":missing.len()
            }));
        }
        if !missing.is_empty() {
            check_cancelled(cancel)?;
            let client = cache::DownloadClient::new()?;
            for file in &missing {
                check_cancelled(cancel)?;
                self.cache.download(file, &client, cancel)?;
            }
        }
        check_cancelled(cancel)?;
        Ok(json!({
            "status":"ready", "from":from, "to":to, "route":route, "cached":true,
            "downloaded":!missing.is_empty(), "total_bytes":total_bytes,
            "download_bytes":download_bytes, "file_count":files.len(), "missing_file_count":0
        }))
    }
}

pub struct TranslationService {
    state: Arc<State>,
    endpoint: String,
    stopping: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl TranslationService {
    /// Binds a random unprivileged IPv4-loopback port. Returns an explicit error
    /// if the host environment does not permit listeners; no bypass is attempted.
    pub fn start(cache_root: PathBuf) -> Result<Self, String> {
        let state = Arc::new(State::new(cache_root)?);
        let listener = std::net::TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, 0))
            .map_err(|error| format!("translation_loopback_unavailable: {error}"))?;
        let port = listener
            .local_addr()
            .map_err(|error| format!("translation_loopback_address: {error}"))?
            .port();
        listener
            .set_nonblocking(true)
            .map_err(|error| format!("translation_loopback_mode: {error}"))?;
        let token = format!(
            "{}{}",
            uuid::Uuid::new_v4().simple(),
            uuid::Uuid::new_v4().simple()
        );
        let host = format!("127.0.0.1:{port}");
        let endpoint = format!("http://{host}/{token}/");
        let stopping = Arc::new(AtomicBool::new(false));
        let thread_state = Arc::clone(&state);
        let thread_stopping = Arc::clone(&stopping);
        let thread = std::thread::Builder::new()
            .name("oriel-local-translation".into())
            .spawn(move || server::serve(listener, host, token, thread_state, thread_stopping))
            .map_err(|error| format!("translation_loopback_thread: {error}"))?;
        Ok(Self {
            state,
            endpoint,
            stopping,
            thread: Some(thread),
        })
    }

    pub fn endpoint(&self) -> String {
        self.endpoint.clone()
    }

    pub fn languages(&self) -> Value {
        languages()
    }

    /// Checks/downloads language packs without accepting or transmitting text.
    /// Missing models return `status: permission_required` when consent is false.
    pub fn prepare(&self, from: &str, to: &str, allow_download: bool) -> Result<Value, String> {
        self.state.prepare(from, to, allow_download)
    }

    /// Like `prepare`, but cancellation interrupts HTTP waits, checksum reads,
    /// pending preparation locks and writes. Returns `translation_cancelled`.
    /// Previously verified files remain reusable; incomplete downloads are removed.
    pub fn prepare_cancellable(
        &self,
        from: &str,
        to: &str,
        allow_download: bool,
        cancel: &AtomicBool,
    ) -> Result<Value, String> {
        self.state
            .prepare_cancellable(from, to, allow_download, cancel)
    }
}

impl Drop for TranslationService {
    fn drop(&mut self) {
        self.stopping.store(true, Ordering::Release);
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn offline_preparation_never_creates_a_client_or_partial_pack() {
        let temporary = tempfile::tempdir().unwrap();
        let state = State::new(temporary.path().join("models")).unwrap();
        let result = state.prepare("pl-PL", "de-DE", false).unwrap();
        assert_eq!(result["status"], "permission_required");
        assert_eq!(result["route"].as_array().unwrap().len(), 2);
        assert!(result["download_bytes"].as_u64().unwrap() > 0);
        assert_eq!(
            std::fs::read_dir(temporary.path().join("models"))
                .unwrap()
                .count(),
            0
        );
        assert!(state.prepare("auto", "pl", false).is_err());
    }

    #[test]
    fn same_language_needs_no_pack() {
        let temporary = tempfile::tempdir().unwrap();
        let state = State::new(temporary.path().join("models")).unwrap();
        let result = state.prepare("pl", "pl", false).unwrap();
        assert_eq!(result["status"], "ready");
        assert_eq!(result["total_bytes"], 0);
        assert_eq!(result["downloaded"], false);
    }

    #[test]
    fn cancelled_preparation_never_starts_a_download_or_leaves_files() {
        let temporary = tempfile::tempdir().unwrap();
        let state = State::new(temporary.path().join("models")).unwrap();
        let cancel = AtomicBool::new(true);
        assert_eq!(
            state
                .prepare_cancellable("en", "pl", true, &cancel)
                .unwrap_err(),
            "translation_cancelled"
        );
        assert_eq!(
            std::fs::read_dir(temporary.path().join("models"))
                .unwrap()
                .count(),
            0
        );
    }
}
