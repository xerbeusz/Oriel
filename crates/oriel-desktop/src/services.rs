use crate::backend::ffi::BrowserBackend;
use cxx_qt::CxxQtThread;
use oriel_vault::Vault;
use serde_json::{json, Value};
use std::{
    path::PathBuf,
    sync::{
        atomic::{AtomicU64, Ordering},
        mpsc, Arc,
    },
    thread,
    time::{Duration, Instant},
};
use zeroize::Zeroize;

mod fill;
mod operations;

#[cfg(test)]
use fill::frame_fill_script;
use operations::run_vault;

pub struct VaultRequest {
    pub request_id: String,
    pub profile: String,
    pub epoch: u64,
    pub action: String,
    pub payload: Value,
}

impl Drop for VaultRequest {
    fn drop(&mut self) {
        erase_secrets(&mut self.payload);
    }
}

pub(crate) fn erase_secrets(value: &mut Value) {
    match value {
        Value::String(text) => text.zeroize(),
        Value::Array(values) => values.iter_mut().for_each(erase_secrets),
        Value::Object(values) => values.values_mut().for_each(erase_secrets),
        _ => {}
    }
}

const IDLE_TIMEOUT: Duration = Duration::from_secs(900);
const WORKER_POLL: Duration = Duration::from_secs(15);

/// Tracks the deadline independently from channel traffic. Polling for status or
/// TOTP codes must neither refresh the deadline nor prevent its enforcement.
struct SessionGuard {
    epoch: u64,
    last_used: Instant,
}

impl SessionGuard {
    fn observe(&mut self, epoch: u64, now: Instant) -> bool {
        let changed = self.epoch != epoch;
        self.epoch = epoch;
        changed || now.saturating_duration_since(self.last_used) >= IDLE_TIMEOUT
    }

    fn activity(&mut self, action: &str, now: Instant) {
        // Automatic inspection never extends the unlocked session.
        if matches!(
            action,
            "login_inspect" | "frame_login_inspect" | "frame_accounts" | "frame_autofill"
        ) {
            return;
        }
        if !["status", "code", "codes"].contains(&action) {
            self.last_used = now;
        }
    }
}

fn stale_reply() -> Value {
    json!({"ok":false,"error":"Sejf został zablokowany lub profil zmieniony; wynik operacji odrzucono."})
}

/// A queued Qt closure may be discarded when its QObject is destroyed. Ensure
/// its password/script is erased even when that callback is never executed.
struct SecretReply(Value);

impl Drop for SecretReply {
    fn drop(&mut self) {
        erase_secrets(&mut self.0);
    }
}

fn queue_reply(
    qt_thread: &CxxQtThread<BrowserBackend>,
    shared_epoch: &Arc<AtomicU64>,
    request_id: String,
    profile: String,
    epoch: u64,
    result: Value,
    mut status: Value,
) {
    let shared_epoch = Arc::clone(shared_epoch);
    let mut result = SecretReply(result);
    let _ = qt_thread.queue(move |backend| {
        // The epoch can advance after the worker's completion check while the
        // callback waits for the GUI thread. Never deliver its old secrets.
        if shared_epoch.load(Ordering::Acquire) != epoch {
            erase_secrets(&mut result.0);
            result.0 = stale_reply();
            status["unlocked"] = Value::Bool(false);
        }
        backend.accept_vault_reply(request_id, profile, epoch, result.0.take(), status);
    });
}

fn enforce_session(
    current: &mut Option<(String, Vault)>,
    guard: &mut SessionGuard,
    shared_epoch: &Arc<AtomicU64>,
    qt_thread: &CxxQtThread<BrowserBackend>,
) -> u64 {
    let epoch = shared_epoch.load(Ordering::Acquire);
    if guard.observe(epoch, Instant::now()) {
        if let Some((profile, vault)) = current.as_mut() {
            let was_unlocked = vault.status()["unlocked"].as_bool() == Some(true);
            vault.lock();
            if was_unlocked {
                queue_reply(
                    qt_thread,
                    shared_epoch,
                    String::new(),
                    profile.clone(),
                    epoch,
                    json!({"ok":true}),
                    vault.status(),
                );
            }
        }
    }
    epoch
}

pub struct VaultWorker {
    sender: Option<mpsc::SyncSender<VaultRequest>>,
    worker: Option<thread::JoinHandle<()>>,
    epoch: Arc<AtomicU64>,
}

impl VaultWorker {
    pub fn start(
        root: PathBuf,
        qt_thread: CxxQtThread<BrowserBackend>,
        epoch: u64,
    ) -> Result<Self, String> {
        let (sender, receiver) = mpsc::sync_channel::<VaultRequest>(8);
        let shared_epoch = Arc::new(AtomicU64::new(epoch));
        let worker_epoch = Arc::clone(&shared_epoch);
        let worker = thread::Builder::new()
            .name("oriel-password-vault".into())
            .spawn(move || {
                let mut current: Option<(String, Vault)> = None;
                let mut guard = SessionGuard {
                    epoch,
                    last_used: Instant::now(),
                };
                loop {
                    let received = receiver.recv_timeout(WORKER_POLL);
                    // This runs for *every* received message, including status/TOTP
                    // polling, and for timeouts if no message can be enqueued.
                    let epoch =
                        enforce_session(&mut current, &mut guard, &worker_epoch, &qt_thread);
                    let mut request = match received {
                        Ok(request) => request,
                        Err(mpsc::RecvTimeoutError::Timeout) => continue,
                        Err(mpsc::RecvTimeoutError::Disconnected) => break,
                    };
                    let profile = request.profile.clone();
                    let request_id = request.request_id.clone();
                    let request_epoch = request.epoch;
                    let result = (|| {
                        if request_epoch != epoch {
                            return Ok(stale_reply());
                        }
                        if uuid::Uuid::parse_str(&profile).is_err() {
                            return Err("Nieprawidłowy profil.".into());
                        }
                        if current.as_ref().map(|(id, _)| id.as_str()) != Some(profile.as_str()) {
                            if let Some((_, vault)) = current.as_mut() {
                                vault.lock();
                            }
                            current = None;
                            let vault =
                                Vault::open(root.join("profiles").join(&profile).join("vault"))?;
                            current = Some((profile.clone(), vault));
                        }
                        // Opening storage may take time; check again immediately
                        // before any operation that can unlock or disclose data.
                        if request_epoch != worker_epoch.load(Ordering::Acquire) {
                            return Ok(stale_reply());
                        }
                        let vault = &mut current.as_mut().unwrap().1;
                        guard.activity(&request.action, Instant::now());
                        run_vault(vault, &request.action, &mut request.payload)
                    })();
                    let mut result = match result {
                        Ok(value) => value,
                        Err(error) => json!({"ok":false,"error":error}),
                    };
                    let epoch =
                        enforce_session(&mut current, &mut guard, &worker_epoch, &qt_thread);
                    if request_epoch != epoch {
                        if let Some((_, vault)) = current.as_mut() {
                            vault.lock();
                        }
                        erase_secrets(&mut result);
                        result = stale_reply();
                    }
                    let status = current
                        .as_ref()
                        .map(|(_, vault)| vault.status())
                        .unwrap_or_else(|| json!({"unlocked":false,"exists":false}));
                    queue_reply(
                        &qt_thread,
                        &worker_epoch,
                        request_id,
                        profile,
                        request_epoch,
                        result,
                        status,
                    );
                }
                if let Some((_, vault)) = current.as_mut() {
                    vault.lock();
                }
            })
            .map_err(|error| format!("Nie można uruchomić sejfu: {error}"))?;
        Ok(Self {
            sender: Some(sender),
            worker: Some(worker),
            epoch: shared_epoch,
        })
    }

    pub fn advance_epoch(&self, epoch: u64) {
        self.epoch.store(epoch, Ordering::Release);
    }

    pub fn send(&self, request: VaultRequest) -> Result<(), String> {
        self.sender
            .as_ref()
            .ok_or("Sejf jest zamykany.")?
            .try_send(request)
            .map_err(|error| match error {
                mpsc::TrySendError::Full(_) => {
                    "Sejf kończy poprzednie operacje. Spróbuj ponownie.".into()
                }
                mpsc::TrySendError::Disconnected(_) => "Wątek sejfu został zamknięty.".into(),
            })
    }
}

impl Drop for VaultWorker {
    fn drop(&mut self) {
        self.sender.take();
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn polling_cannot_extend_the_idle_deadline() {
        let started = Instant::now();
        let mut guard = SessionGuard {
            epoch: 7,
            last_used: started,
        };
        for second in (15..900).step_by(15) {
            let now = started + Duration::from_secs(second);
            for action in ["status", "code", "codes"] {
                guard.activity(action, now);
                assert!(!guard.observe(7, now));
            }
        }
        let deadline = started + IDLE_TIMEOUT;
        guard.activity("code", deadline);
        assert!(guard.observe(7, deadline));
        // A new explicit unlock starts a fresh idle period.
        guard.activity("unlock", deadline);
        assert!(!guard.observe(7, deadline));
    }

    #[test]
    fn epoch_change_requires_lock_even_with_recent_activity() {
        let now = Instant::now();
        let mut guard = SessionGuard {
            epoch: 3,
            last_used: now,
        };
        assert!(!guard.observe(3, now));
        assert!(guard.observe(4, now));
        assert_eq!(guard.epoch, 4);
        assert!(!guard.observe(4, now));
        // The same decision covers an epoch change during an operation: its
        // completion must lock before considering the result for delivery.
        guard.activity("unlock", now);
        assert!(guard.observe(5, now));
    }

    #[test]
    fn automatic_fill_does_not_extend_unlock_session() {
        let started = Instant::now();
        let mut guard = SessionGuard {
            epoch: 1,
            last_used: started,
        };
        let deadline = started + IDLE_TIMEOUT;
        guard.activity("frame_autofill", deadline);
        assert!(guard.observe(1, deadline));
    }

    #[test]
    fn password_frame_actions_do_not_refresh_idle_without_consent() {
        let started = Instant::now();
        for action in ["frame_accounts", "frame_login_inspect", "frame_autofill"] {
            let mut guard = SessionGuard {
                epoch: 1,
                last_used: started,
            };
            guard.activity(action, started + IDLE_TIMEOUT);
            assert!(guard.observe(1, started + IDLE_TIMEOUT));
        }
    }

    #[test]
    fn password_frame_fill_script_binds_document_and_escapes_values() {
        let payload = json!({"origin":"https://example.com","token":"ticket","document_id":"doc","form_key":"p1:2"});
        let script = frame_fill_script(
            &payload,
            &json!({"username":"alice","password":"quote\"\nsecret"}),
            false,
        );
        assert!(script.starts_with("globalThis.__orielPasswordAgent?.fill("));
        assert!(script.contains("\"document_id\":\"doc\""));
        assert!(script.contains("\"form_key\":\"p1:2\""));
        assert!(script.contains("quote\\\"\\nsecret"));
        assert!(!script.contains(".submit("));
    }

    #[test]
    fn automatic_fill_uses_the_same_agent_with_automatic_permission() {
        let payload = json!({"origin":"https://example.com","token":"ticket","document_id":"doc","form_key":"p1:2"});
        let script = frame_fill_script(
            &payload,
            &json!({"username":"alice","password":"secret"}),
            true,
        );
        assert!(script.contains("\"automatic\":true"));
        assert!(script.starts_with("globalThis.__orielPasswordAgent?.fill("));
        assert!(script.contains("\"document_id\":\"doc\""));
        assert!(script.contains("\"token\":\"ticket\""));
        assert!(!script.contains(".submit("));
    }

    #[test]
    fn generated_fill_escapes_data_and_guards_origin() {
        let payload = json!({"origin":"https://example.com","token":"ticket","document_id":"doc","form_key":"p1:2"});
        let script = frame_fill_script(
            &payload,
            &json!({"username":"';alert(1)//","password":"\"</script>\nsecret"}),
            false,
        );
        assert!(script.contains("\"origin\":\"https://example.com\""));
        assert!(script.contains("\"automatic\":false"));
        assert!(script.contains("\\\"</script>\\nsecret"));
        assert!(!script.contains(".submit("));
    }
}

#[cfg(test)]
mod login_offer_idle_tests {
    use super::*;

    #[test]
    fn automatic_login_inspection_does_not_extend_idle_timeout() {
        let started = Instant::now();
        let deadline = started + IDLE_TIMEOUT;
        let mut guard = SessionGuard {
            epoch: 7,
            last_used: started,
        };
        guard.activity("login_inspect", deadline);
        assert!(guard.observe(7, deadline));
        guard.activity("login_save", deadline);
        assert!(!guard.observe(7, deadline));
    }
}
