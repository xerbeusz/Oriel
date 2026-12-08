use crate::{model::Document, validation::validate_document};
use std::{
    fs::{self, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{mpsc, Arc, Mutex},
    thread::{self, JoinHandle},
    time::{Duration, Instant, SystemTime},
};
use uuid::Uuid;

const MAX_STATE_BYTES: u64 = 16 * 1024 * 1024;
pub(crate) const STATE_FILE: &str = "state-v1.json";
pub(crate) const BACKUP_FILE: &str = "state-v1.json.bak";

pub(crate) fn acquire_lock(directory: &Path) -> Result<fs::File, String> {
    if !directory.exists() {
        fs::create_dir_all(directory).map_err(|e| e.to_string())?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(directory, fs::Permissions::from_mode(0o700))
                .map_err(|e| e.to_string())?;
        }
    }
    let path = directory.join("state.lock");
    if let Ok(info) = fs::symlink_metadata(&path) {
        if !info.is_file() || info.file_type().is_symlink() {
            return Err("Nieprawidłowy plik blokady danych.".into());
        }
    }
    let mut options = OpenOptions::new();
    options.create(true).read(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let lock = options.open(path).map_err(|e| e.to_string())?;
    fs2::FileExt::try_lock_exclusive(&lock).map_err(|e| format!("Katalog danych jest już używany przez inną instancję albo nie można go zablokować: {e}"))?;
    Ok(lock)
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Stamp {
    length: u64,
    modified: Option<SystemTime>,
    hash: u64,
}

fn state_metadata(path: &Path) -> Result<Option<fs::Metadata>, String> {
    let metadata = match fs::symlink_metadata(path) {
        Ok(info) => info,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(format!("Nie można odczytać {}: {error}", path.display())),
    };
    if !metadata.is_file() || metadata.file_type().is_symlink() || metadata.len() > MAX_STATE_BYTES
    {
        return Err(format!("Nieprawidłowy plik stanu: {}", path.display()));
    }
    Ok(Some(metadata))
}

fn stamp(path: &Path) -> Result<Option<Stamp>, String> {
    let Some(metadata) = state_metadata(path)? else {
        return Ok(None);
    };
    let file = fs::File::open(path).map_err(|e| e.to_string())?;
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    file.take(MAX_STATE_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() as u64 > MAX_STATE_BYTES {
        return Err("Plik stanu jest zbyt duży.".into());
    }
    // A change detector, not a security checksum. Compare complete file contents via
    // a stable FNV-1a fingerprint, in addition to metadata, before every commit.
    let hash = bytes.iter().fold(0xcbf29ce484222325u64, |hash, byte| {
        (hash ^ u64::from(*byte)).wrapping_mul(0x100000001b3)
    });
    Ok(Some(Stamp {
        length: metadata.len(),
        modified: metadata.modified().ok(),
        hash,
    }))
}

fn read_document(path: &Path) -> Result<Option<Document>, String> {
    let Some(metadata) = state_metadata(path)? else {
        return Ok(None);
    };
    let file = fs::File::open(path).map_err(|e| e.to_string())?;
    let mut bytes = Vec::with_capacity(metadata.len() as usize);
    file.take(MAX_STATE_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() as u64 > MAX_STATE_BYTES {
        return Err("Plik stanu jest zbyt duży.".into());
    }
    let data: Document = serde_json::from_slice(&bytes)
        .map_err(|e| format!("Nieprawidłowy zapis {}: {e}", path.display()))?;
    validate_document(&data)?;
    Ok(Some(data))
}

pub(crate) fn load(directory: &Path) -> Result<(Document, String), String> {
    let main_path = directory.join(STATE_FILE);
    let backup_path = directory.join(BACKUP_FILE);
    let main = read_document(&main_path);
    let backup = read_document(&backup_path);
    let (data, recovered, preserve_corrupt) = match (main, backup) {
        (Ok(None), Ok(None)) => return Ok((Document::fresh(), String::new())),
        (Ok(Some(main)), Ok(Some(backup))) if backup.revision > main.revision => {
            (backup, true, false)
        }
        (Ok(Some(main)), _) => (main, false, false),
        (Ok(None), Ok(Some(backup))) => (backup, true, false),
        (Err(_), Ok(Some(backup))) => (backup, true, true),
        (main, backup) => {
            return Err(format!("Nie można bezpiecznie odczytać danych Oriel. Zachowano istniejące pliki bez zmian. Plik główny: {}. Kopia: {}.",
                main.err().unwrap_or_else(|| "brak".into()), backup.err().unwrap_or_else(|| "brak".into())));
        }
    };
    if preserve_corrupt {
        // Do not erase the damaged input during recovery. A copy allows manual recovery.
        let destination = directory.join(format!("state-damaged-{}.json", Uuid::new_v4()));
        fs::copy(&main_path, &destination)
            .map_err(|e| format!("Nie można zachować uszkodzonego pliku: {e}"))?;
    }
    Ok((
        data,
        if recovered {
            "Przywrócono stan z kopii odzyskiwania.".into()
        } else {
            String::new()
        },
    ))
}

fn atomic_write(path: &Path, data: &[u8]) -> Result<(), String> {
    let parent = path.parent().ok_or("Brak katalogu danych.")?;
    let temporary = parent.join(format!(".oriel-state-{}.tmp", Uuid::new_v4()));
    let result = (|| {
        let mut options = OpenOptions::new();
        options.create_new(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&temporary).map_err(|e| e.to_string())?;
        file.write_all(data).map_err(|e| e.to_string())?;
        file.sync_all().map_err(|e| e.to_string())?;
        drop(file);
        fs::rename(&temporary, path).map_err(|e| e.to_string())?;
        Ok(())
    })();
    let _ = fs::remove_file(&temporary);
    result
}

const QUIET_WINDOW: Duration = Duration::from_millis(35);

struct PendingSave {
    version: Document,
    saved_at: Instant,
}

impl PendingSave {
    fn remaining(&self, now: Instant) -> Duration {
        QUIET_WINDOW.saturating_sub(now.duration_since(self.saved_at))
    }
}

fn take_after_quiet(pending: &mut Option<PendingSave>, now: Instant) -> Option<PendingSave> {
    pending.take_if(|save| save.remaining(now).is_zero())
}

enum Command {
    Wake,
    Flush(mpsc::SyncSender<Result<(), String>>),
    Stop,
    #[cfg(test)]
    GateNextCommit(mpsc::SyncSender<()>, mpsc::Receiver<()>),
    #[cfg(test)]
    WaitForStop(mpsc::Receiver<()>),
}

type Stamps = (Option<Stamp>, Option<Stamp>);

fn commit(directory: &Path, stamps: &mut Stamps, version: Document) -> Result<(), String> {
    let main = directory.join(STATE_FILE);
    let backup = directory.join(BACKUP_FILE);
    if (stamp(&main)?, stamp(&backup)?) != *stamps {
        return Err(
            "Pliki danych zmieniły się poza aplikacją. Zapis wstrzymano, aby ich nie nadpisać."
                .into(),
        );
    }
    // Only the projected bytes may reach temporary files or either durable copy.
    let bytes = version.into_persistent_bytes().map_err(|e| e.to_string())?;
    if bytes.len() as u64 > MAX_STATE_BYTES {
        return Err("Stan przekroczył bezpieczny rozmiar pliku.".into());
    }
    // Newest revision wins during recovery. Deletions are committed to both
    // independently recoverable copies before Flush acknowledges.
    atomic_write(&backup, &bytes)?;
    atomic_write(&main, &bytes)?;
    #[cfg(unix)]
    fs::File::open(directory)
        .and_then(|dir| dir.sync_all())
        .map_err(|e| e.to_string())?;
    *stamps = (stamp(&main)?, stamp(&backup)?);
    Ok(())
}

pub(crate) struct Writer {
    sender: mpsc::SyncSender<Command>,
    pending: Arc<Mutex<Option<PendingSave>>>,
    error: Arc<Mutex<Option<String>>>,
    thread: Option<JoinHandle<()>>,
    #[cfg(test)]
    release_after_stop: Option<mpsc::Sender<()>>,
}

impl Writer {
    pub fn start(directory: PathBuf, lock: fs::File) -> Result<Self, String> {
        let mut stamps = (
            stamp(&directory.join(STATE_FILE))?,
            stamp(&directory.join(BACKUP_FILE))?,
        );
        let (sender, receiver) = mpsc::sync_channel(1);
        let pending: Arc<Mutex<Option<PendingSave>>> = Arc::default();
        let worker_pending = pending.clone();
        let error = Arc::new(Mutex::new(None));
        let worker_error = error.clone();
        let worker = thread::Builder::new()
            .name("oriel-storage".into())
            .spawn(move || {
                let _lock = lock;
                let mut blocked: Option<String> = None;
                #[cfg(test)]
                let mut gate = None;
                let slot = || worker_pending.lock().unwrap_or_else(|e| e.into_inner());
                loop {
                    let remaining = slot().as_ref().map(|save| save.remaining(Instant::now()));
                    let message = match remaining {
                        Some(delay) => receiver.recv_timeout(delay),
                        None => receiver
                            .recv()
                            .map_err(|_| mpsc::RecvTimeoutError::Disconnected),
                    };
                    let (save, reply, stop) = match message {
                        Ok(Command::Wake) => continue,
                        #[cfg(test)]
                        Ok(Command::GateNextCommit(reached, resume)) => {
                            gate = Some((reached, resume));
                            continue;
                        }
                        #[cfg(test)]
                        Ok(Command::WaitForStop(resume)) => {
                            resume
                                .recv_timeout(Duration::from_secs(5))
                                .expect("Drop did not queue Stop while a save was pending");
                            continue;
                        }
                        Ok(Command::Flush(reply)) => (slot().take(), Some(reply), false),
                        Ok(Command::Stop) | Err(mpsc::RecvTimeoutError::Disconnected) => {
                            (slot().take(), None, true)
                        }
                        // A producer can replace the slot after recv_timeout returns.
                        // Recheck the latest save time while holding the slot lock.
                        Err(mpsc::RecvTimeoutError::Timeout) => {
                            (take_after_quiet(&mut slot(), Instant::now()), None, false)
                        }
                    };
                    if let Some(save) = save {
                        #[cfg(test)]
                        if let Some((reached, resume)) = gate.take() {
                            let _ = reached.send(());
                            let _ = resume.recv();
                        }
                        if blocked.is_none() {
                            if let Err(message) = commit(&directory, &mut stamps, save.version) {
                                *worker_error.lock().unwrap_or_else(|e| e.into_inner()) =
                                    Some(message.clone());
                                blocked = Some(message);
                            }
                        }
                    }
                    if let Some(reply) = reply {
                        let _ = reply.send(blocked.clone().map_or(Ok(()), Err));
                    }
                    if stop {
                        break;
                    }
                }
            })
            .map_err(|e| e.to_string())?;
        Ok(Self {
            sender,
            pending,
            error,
            thread: Some(worker),
            #[cfg(test)]
            release_after_stop: None,
        })
    }

    pub fn error(&self) -> Option<String> {
        self.error.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    pub fn save(&mut self, data: &Document) -> Result<(), String> {
        if let Some(error) = self.error() {
            return Err(error);
        }
        let version = data.clone();
        let (obsolete, signal) = {
            let mut slot = self.pending.lock().unwrap_or_else(|e| e.into_inner());
            let obsolete = slot.replace(PendingSave {
                version,
                saved_at: Instant::now(),
            });
            (obsolete, self.sender.try_send(Command::Wake))
        };
        drop(obsolete);
        match signal {
            Ok(()) | Err(mpsc::TrySendError::Full(_)) => Ok(()),
            Err(mpsc::TrySendError::Disconnected(_)) => {
                Err("Wątek zapisu danych został zamknięty.".into())
            }
        }
    }

    #[cfg(test)]
    pub(crate) fn gate_next_commit(&mut self) -> (mpsc::Receiver<()>, mpsc::Sender<()>) {
        let (reached, at_gate) = mpsc::sync_channel(1);
        let (release, resume) = mpsc::channel();
        self.sender
            .send(Command::GateNextCommit(reached, resume))
            .unwrap();
        (at_gate, release)
    }

    #[cfg(test)]
    pub(crate) fn hold_pending_until_stop(&mut self) {
        let (release, resume) = mpsc::channel();
        self.sender.send(Command::WaitForStop(resume)).unwrap();
        self.release_after_stop = Some(release);
    }

    #[cfg(test)]
    pub(crate) fn pending_revision(&self) -> Option<u64> {
        self.pending
            .lock()
            .unwrap()
            .as_ref()
            .map(|save| save.version.revision)
    }

    fn request_flush(&mut self) -> Result<mpsc::Receiver<Result<(), String>>, String> {
        let (sender, receiver) = mpsc::sync_channel(1);
        self.sender
            .send(Command::Flush(sender))
            .map_err(|_| "Wątek zapisu danych został zamknięty.")?;
        Ok(receiver)
    }

    pub fn flush(&mut self) -> Result<(), String> {
        self.request_flush()?
            .recv()
            .map_err(|_| "Brak potwierdzenia zapisu danych.".to_string())?
    }
}

impl Drop for Writer {
    fn drop(&mut self) {
        let _ = self.sender.send(Command::Stop);
        #[cfg(test)]
        if let Some(release) = self.release_after_stop.take() {
            let _ = release.send(());
        }
        if let Some(worker) = self.thread.take() {
            let _ = worker.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn backup_only_external_edit_blocks_both_writes_and_subsequent_saves() {
        use crate::tests::TestDirectory;
        use serde_json::json;

        let directory = TestDirectory::new();
        let mut core = directory.core();
        core.flush().unwrap();
        let last_main = fs::read(directory.0.join(STATE_FILE)).unwrap();
        let backup = directory.0.join(BACKUP_FILE);
        let (at_gate, release) = core.writer.gate_next_commit();
        core.dispatch("new_tab", json!({})).unwrap();
        at_gate
            .recv_timeout(Duration::from_secs(5))
            .expect("writer did not reach the gated pre-edit commit");
        assert_eq!(core.writer.pending_revision(), None);
        let barrier = core.writer.request_flush().unwrap();
        assert_eq!(
            barrier.try_recv(),
            Err(std::sync::mpsc::TryRecvError::Empty)
        );
        fs::write(&backup, b"external backup").unwrap();
        release.send(()).unwrap();
        let error = barrier
            .recv_timeout(Duration::from_secs(5))
            .expect("flush did not acknowledge the failed backup commit")
            .unwrap_err();
        let rev = core.data.revision;
        let next = core.dispatch("new_tab", json!({})).unwrap();
        assert_eq!(next["revision"], rev + 1);
        assert!(next["notice"].as_str().unwrap().contains(&error));
        assert_eq!(core.flush().unwrap_err(), error);
        assert_eq!(fs::read(directory.0.join(STATE_FILE)).unwrap(), last_main);
        assert_eq!(fs::read(backup).unwrap(), b"external backup");
    }

    #[test]
    fn old_timeout_preserves_the_replacement_until_its_own_quiet_window_ends() {
        let start = Instant::now();
        let saved_at = start + Duration::from_millis(34);
        let mut pending = Some(PendingSave {
            version: Document::fresh(),
            saved_at,
        });
        let old_deadline = start + QUIET_WINDOW;
        assert!(take_after_quiet(&mut pending, old_deadline).is_none());
        assert_eq!(
            pending.as_ref().unwrap().remaining(old_deadline),
            Duration::from_millis(34)
        );
        assert!(take_after_quiet(&mut pending, saved_at + QUIET_WINDOW).is_some());
        assert!(pending.is_none());
    }
}
