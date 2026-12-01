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

fn stamp(path: &Path) -> Result<Stamp, String> {
    Ok(bytes(path)?.map(|data| Sha256::digest(data).into()))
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
        let expected = (
            stamp(&directory.join(MAIN))?,
            stamp(&directory.join(BACKUP))?,
        );
        let files = Self {
            directory,
            _lock: lock,
            expected,
        };
        let (main, backup) = files.read()?;
        if main.as_ref().is_some_and(Result::is_err) && !backup.as_ref().is_some_and(Result::is_ok)
            || main.is_none() && backup.as_ref().is_some_and(Result::is_err)
        {
            return Err("Pliki sejfu są uszkodzone. Zachowano je bez zmian.".into());
        }
        Ok(files)
    }
    pub fn exists(&self) -> bool {
        self.expected.0.is_some() || self.expected.1.is_some()
    }
    pub fn check(&self) -> Result<(), String> {
        if (
            stamp(&self.directory.join(MAIN))?,
            stamp(&self.directory.join(BACKUP))?,
        ) != self.expected
        {
            return Err("Pliki sejfu zmieniono poza aplikacją. Ponownie otwórz sejf; istniejące dane nie zostały nadpisane.".into());
        }
        Ok(())
    }
    pub fn read(
        &self,
    ) -> Result<
        (
            Option<Result<Envelope, String>>,
            Option<Result<Envelope, String>>,
        ),
        String,
    > {
        self.check()?;
        let parse = |name: &str| -> Result<_, String> {
            Ok(bytes(&self.directory.join(name))?
                .map(|bytes| Envelope::parse(&bytes, FORMAT, false)))
        };
        Ok((parse(MAIN)?, parse(BACKUP)?))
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
        self.expected = (
            Some(Sha256::digest(&bytes).into()),
            Some(Sha256::digest(&bytes).into()),
        );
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
