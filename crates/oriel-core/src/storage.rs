use crate::{model::Document, validation::validate_document};
use std::{
    fs::{self, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
    sync::{mpsc, Arc, Mutex},
    thread::{self, JoinHandle},
    time::{Duration, SystemTime},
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

enum Command {
    Save(Document),
    Flush(mpsc::SyncSender<Result<(), String>>),
    Stop,
}

pub(crate) struct Writer {
    sender: mpsc::Sender<Command>,
    error: Arc<Mutex<Option<String>>>,
    thread: Option<JoinHandle<()>>,
}

impl Writer {
    pub fn start(directory: PathBuf, lock: fs::File) -> Result<Self, String> {
        let mut stamps = (
            stamp(&directory.join(STATE_FILE))?,
            stamp(&directory.join(BACKUP_FILE))?,
        );
        let (sender, receiver) = mpsc::channel();
        let error = Arc::new(Mutex::new(None));
        let worker_error = error.clone();
        let worker = thread::Builder::new().name("oriel-storage".into()).spawn(move || {
            let _lock = lock;
            let mut pending: Option<Document> = None;
            let mut blocked: Option<String> = None;
            loop {
                let message = if pending.is_some() { receiver.recv_timeout(Duration::from_millis(35)) }
                    else { receiver.recv().map_err(|_| mpsc::RecvTimeoutError::Disconnected) };
                let mut flush_reply = None;
                let mut stop = false;
                match message {
                    Ok(Command::Save(data)) => { pending = Some(data); continue; }
                    Ok(Command::Flush(reply)) => flush_reply = Some(reply),
                    Ok(Command::Stop) | Err(mpsc::RecvTimeoutError::Disconnected) => stop = true,
                    Err(mpsc::RecvTimeoutError::Timeout) => {}
                }
                if blocked.is_none() {
                    if let Some(data) = pending.take() {
                        let result: Result<(), String> = (|| {
                            let main = directory.join(STATE_FILE);
                            let backup = directory.join(BACKUP_FILE);
                            if (stamp(&main)?, stamp(&backup)?) != stamps {
                                return Err("Pliki danych zmieniły się poza aplikacją. Zapis wstrzymano, aby ich nie nadpisać.".into());
                            }
                            let bytes = serde_json::to_vec(&data).map_err(|e| e.to_string())?;
                            if bytes.len() as u64 > MAX_STATE_BYTES { return Err("Stan przekroczył bezpieczny rozmiar pliku.".into()); }
                            // Newest revision wins during recovery. Deletions are committed to
                            // both independently recoverable copies before Flush acknowledges.
                            atomic_write(&backup, &bytes)?;
                            atomic_write(&main, &bytes)?;
                            #[cfg(unix)] fs::File::open(&directory).and_then(|dir| dir.sync_all()).map_err(|e| e.to_string())?;
                            stamps = (stamp(&main)?, stamp(&backup)?);
                            Ok(())
                        })();
                        if let Err(message) = result {
                            *worker_error.lock().unwrap_or_else(|e| e.into_inner()) = Some(message.clone());
                            blocked = Some(message);
                        }
                    }
                } else { pending = None; }
                if let Some(reply) = flush_reply { let _ = reply.send(blocked.clone().map_or(Ok(()), Err)); }
                if stop { break; }
            }
        }).map_err(|e| e.to_string())?;
        Ok(Self {
            sender,
            error,
            thread: Some(worker),
        })
    }

    pub fn error(&self) -> Option<String> {
        self.error.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }
    pub fn save(&self, data: Document) -> Result<(), String> {
        if let Some(error) = self.error() {
            return Err(error);
        }
        self.sender
            .send(Command::Save(data))
            .map_err(|_| "Wątek zapisu danych został zamknięty.".into())
    }
    pub fn flush(&self) -> Result<(), String> {
        let (sender, receiver) = mpsc::sync_channel(1);
        self.sender
            .send(Command::Flush(sender))
            .map_err(|_| "Wątek zapisu danych został zamknięty.")?;
        receiver
            .recv()
            .map_err(|_| "Brak potwierdzenia zapisu danych.".to_string())?
    }
}

impl Drop for Writer {
    fn drop(&mut self) {
        let _ = self.sender.send(Command::Stop);
        if let Some(worker) = self.thread.take() {
            let _ = worker.join();
        }
    }
}
