use crate::crypto::{Envelope, FORMAT, MAX_FILE};
use sha2::{Digest, Sha256};
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
};
use uuid::Uuid;

pub(crate) const MAIN: &str = "password-vault.json";
pub(crate) const BACKUP: &str = "password-vault.json.bak";
type Stamp = Option<[u8; 32]>;
type StoredEnvelope = Option<Result<Envelope, String>>;

pub(crate) fn bytes(path: &Path) -> Result<Option<Vec<u8>>, String> {
    let metadata = match fs::symlink_metadata(path) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error.to_string()),
    };
    if !metadata.is_file() || metadata.file_type().is_symlink() || metadata.len() > MAX_FILE as u64
    {
        return Err("Nieprawidłowy plik sejfu.".into());
    }
    let mut bytes = Vec::new();
    File::open(path)
        .map_err(|e| e.to_string())?
        .take((MAX_FILE + 1) as u64)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() > MAX_FILE {
        return Err("Plik sejfu jest zbyt duży.".into());
    }
    Ok(Some(bytes))
}

struct VaultCopy {
    bytes: Option<Vec<u8>>,
    stamp: Stamp,
}

impl VaultCopy {
    fn read(path: &Path) -> Result<Self, String> {
        let bytes = bytes(path)?;
        let stamp = bytes.as_ref().map(|data| Sha256::digest(data).into());
        Ok(Self { bytes, stamp })
    }

    fn parse(self) -> StoredEnvelope {
        self.bytes.map(|data| Envelope::parse(&data, FORMAT, false))
    }
}

fn read_copies(directory: &Path) -> Result<(VaultCopy, VaultCopy), String> {
    Ok((
        VaultCopy::read(&directory.join(MAIN))?,
        VaultCopy::read(&directory.join(BACKUP))?,
    ))
}

pub(crate) struct Files {
    pub directory: PathBuf,
    _lock: File,
    expected: (Stamp, Stamp),
}

impl Files {
    pub fn open(directory: PathBuf) -> Result<Self, String> {
        if !directory.is_absolute() {
            return Err("Katalog sejfu wymaga ścieżki bezwzględnej.".into());
        }
        if !directory.exists() {
            fs::create_dir_all(&directory).map_err(|e| e.to_string())?;
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                fs::set_permissions(&directory, fs::Permissions::from_mode(0o700))
                    .map_err(|e| e.to_string())?;
            }
        }
        let lock_path = directory.join("vault.lock");
        if let Ok(info) = fs::symlink_metadata(&lock_path) {
            if !info.is_file() || info.file_type().is_symlink() {
                return Err("Nieprawidłowa blokada sejfu.".into());
            }
        }
        let mut options = OpenOptions::new();
        options.create(true).read(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let lock = options.open(lock_path).map_err(|e| e.to_string())?;
        fs2::FileExt::try_lock_exclusive(&lock)
            .map_err(|_| "Ten sejf jest już otwarty w innej instancji.")?;
        let (main, backup) = read_copies(&directory)?;
        let expected = (main.stamp, backup.stamp);
        let (main, backup) = (main.parse(), backup.parse());
        if main.as_ref().is_some_and(Result::is_err) && !backup.as_ref().is_some_and(Result::is_ok)
            || main.is_none() && backup.as_ref().is_some_and(Result::is_err)
        {
            return Err("Pliki sejfu są uszkodzone. Zachowano je bez zmian.".into());
        }
        Ok(Self {
            directory,
            _lock: lock,
            expected,
        })
    }
    pub fn exists(&self) -> bool {
        self.expected.0.is_some() || self.expected.1.is_some()
    }
    fn check(&self) -> Result<(), String> {
        let main = VaultCopy::read(&self.directory.join(MAIN))?.stamp;
        let backup = VaultCopy::read(&self.directory.join(BACKUP))?.stamp;
        self.check_stamps(main, backup)
    }
    fn check_stamps(&self, main: Stamp, backup: Stamp) -> Result<(), String> {
        if (main, backup) != self.expected {
            return Err("Pliki sejfu zmieniono poza aplikacją. Ponownie otwórz sejf; istniejące dane nie zostały nadpisane.".into());
        }
        Ok(())
    }
    pub fn read(&self) -> Result<(StoredEnvelope, StoredEnvelope), String> {
        let (main, backup) = read_copies(&self.directory)?;
        self.check_stamps(main.stamp, backup.stamp)?;
        Ok((main.parse(), backup.parse()))
    }
    pub fn preserve_damaged_main(&self) -> Result<(), String> {
        if let Some(data) = bytes(&self.directory.join(MAIN))? {
            atomic(
                &self
                    .directory
                    .join(format!("vault-damaged-{}.json", Uuid::new_v4())),
                &data,
            )?;
        }
        Ok(())
    }
    pub fn write(&mut self, envelope: &Envelope) -> Result<(), String> {
        self.check()?;
        let bytes = serde_json::to_vec(envelope).map_err(|e| e.to_string())?;
        // Acknowledgement occurs only after both recoverable copies contain the
        // new encrypted revision. Deleted secrets are not left in the backup.
        atomic(&self.directory.join(BACKUP), &bytes)?;
        atomic(&self.directory.join(MAIN), &bytes)?;
        #[cfg(unix)]
        File::open(&self.directory)
            .and_then(|directory| directory.sync_all())
            .map_err(|e| e.to_string())?;
        let stamp = Some(Sha256::digest(&bytes).into());
        self.expected = (stamp, stamp);
        Ok(())
    }
}

fn atomic(path: &Path, data: &[u8]) -> Result<(), String> {
    let parent = path.parent().ok_or("Brak katalogu sejfu.")?;
    let temporary = parent.join(format!(".vault-{}.tmp", Uuid::new_v4()));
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
    let _ = fs::remove_file(temporary);
    result
}
