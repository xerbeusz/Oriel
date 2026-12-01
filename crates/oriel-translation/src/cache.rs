use crate::check_cancelled;
use crate::registry::{ModelFile, MAX_MODEL_BYTES};
use sha2::{Digest, Sha256};
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;
use std::time::Duration;

pub(crate) struct Cache {
    root: PathBuf,
}

fn open_readonly(path: &Path) -> std::io::Result<File> {
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC);
    }
    options.open(path)
}

impl Cache {
    pub fn new(root: PathBuf) -> Result<Self, String> {
        let mut builder = fs::DirBuilder::new();
        builder.recursive(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        builder
            .create(&root)
            .map_err(|error| format!("model_cache_directory: {error}"))?;
        let metadata = fs::symlink_metadata(&root)
            .map_err(|error| format!("model_cache_metadata: {error}"))?;
        if !metadata.is_dir() || metadata.file_type().is_symlink() {
            return Err("model_cache_must_be_a_real_directory".into());
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            fs::set_permissions(&root, fs::Permissions::from_mode(0o700))
                .map_err(|error| format!("model_cache_permissions: {error}"))?;
        }
        Ok(Self { root })
    }

    fn path(&self, model: &ModelFile) -> PathBuf {
        self.root.join(format!("{}.bin", model.sha256))
    }

    #[cfg(test)]
    pub fn verified(&self, model: &ModelFile) -> Result<bool, String> {
        self.verified_cancellable(model, &AtomicBool::new(false))
    }

    pub fn verified_cancellable(
        &self,
        model: &ModelFile,
        cancel: &AtomicBool,
    ) -> Result<bool, String> {
        check_cancelled(cancel)?;
        let mut file = match open_readonly(&self.path(model)) {
            Ok(file) => file,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(false),
            Err(error) => return Err(format!("model_cache_open: {error}")),
        };
        let metadata = file
            .metadata()
            .map_err(|error| format!("model_cache_metadata: {error}"))?;
        if !metadata.is_file() || metadata.len() != model.size || metadata.len() > MAX_MODEL_BYTES {
            return Ok(false);
        }
        let mut hasher = Sha256::new();
        let mut buffer = [0_u8; 65536];
        let mut total = 0_u64;
        loop {
            check_cancelled(cancel)?;
            let read = file
                .read(&mut buffer)
                .map_err(|error| format!("model_cache_read: {error}"))?;
            if read == 0 {
                break;
            }
            total += read as u64;
            if total > model.size {
                return Ok(false);
            }
            hasher.update(&buffer[..read]);
        }
        Ok(total == model.size && format!("{:x}", hasher.finalize()) == model.sha256)
    }

    pub fn read_verified(&self, model: &ModelFile) -> Result<Option<Vec<u8>>, String> {
        let mut file = match open_readonly(&self.path(model)) {
            Ok(file) => file,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(error) => return Err(format!("model_cache_open: {error}")),
        };
        let metadata = file
            .metadata()
            .map_err(|error| format!("model_cache_metadata: {error}"))?;
        if !metadata.is_file() || metadata.len() != model.size || metadata.len() > MAX_MODEL_BYTES {
            return Ok(None);
        }
        let mut bytes = Vec::with_capacity(model.size as usize);
        (&mut file)
            .take(model.size + 1)
            .read_to_end(&mut bytes)
            .map_err(|error| format!("model_cache_read: {error}"))?;
        if bytes.len() as u64 != model.size
            || format!("{:x}", Sha256::digest(&bytes)) != model.sha256
        {
            return Ok(None);
        }
        Ok(Some(bytes))
    }

    pub fn download(
        &self,
        model: &ModelFile,
        client: &DownloadClient,
        cancel: &AtomicBool,
    ) -> Result<(), String> {
        client
            .runtime
            .block_on(self.download_async(model, &client.client, cancel))
    }

    async fn download_async(
        &self,
        model: &ModelFile,
        client: &reqwest::Client,
        cancel: &AtomicBool,
    ) -> Result<(), String> {
        // Only immutable ModelFile values from the embedded, validated registry
        // reach this method. Redirects are disabled on the client by its creator.
        check_cancelled(cancel)?;
        let mut response = cancellable(cancel, client.get(&model.url).send())
            .await?
            .map_err(|error| format!("model_download_failed: {error}"))?;
        check_cancelled(cancel)?;
        if response.status() != reqwest::StatusCode::OK {
            return Err(format!("model_download_http_status: {}", response.status()));
        }
        if response
            .content_length()
            .is_some_and(|length| length != model.size)
        {
            return Err("model_download_size_mismatch".into());
        }
        let temporary = self.root.join(format!(
            ".{}.{}.tmp",
            model.sha256,
            uuid::Uuid::new_v4().simple()
        ));
        let _cleanup = TemporaryDownload(temporary.clone());
        let result = async {
            check_cancelled(cancel)?;
            let mut options = OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options
                    .mode(0o600)
                    .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC);
            }
            let mut output = options
                .open(&temporary)
                .map_err(|error| format!("model_cache_create: {error}"))?;
            let mut hasher = Sha256::new();
            let mut total = 0_u64;
            loop {
                check_cancelled(cancel)?;
                let Some(chunk) = cancellable(cancel, response.chunk())
                    .await?
                    .map_err(|error| format!("model_download_read: {error}"))?
                else {
                    break;
                };
                check_cancelled(cancel)?;
                total += chunk.len() as u64;
                if total > model.size || total > MAX_MODEL_BYTES {
                    return Err("model_download_size_limit".into());
                }
                hasher.update(&chunk);
                check_cancelled(cancel)?;
                output
                    .write_all(&chunk)
                    .map_err(|error| format!("model_cache_write: {error}"))?;
            }
            if total != model.size || format!("{:x}", hasher.finalize()) != model.sha256 {
                return Err("model_download_integrity_failed".into());
            }
            check_cancelled(cancel)?;
            output
                .sync_all()
                .map_err(|error| format!("model_cache_sync: {error}"))?;
            drop(output);
            check_cancelled(cancel)?;
            fs::rename(&temporary, self.path(model))
                .map_err(|error| format!("model_cache_commit: {error}"))?;
            #[cfg(unix)]
            File::open(&self.root)
                .and_then(|directory| directory.sync_all())
                .map_err(|error| format!("model_cache_sync: {error}"))?;
            Ok(())
        }
        .await;
        result
    }
}

struct TemporaryDownload(PathBuf);

impl Drop for TemporaryDownload {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}

pub(crate) struct DownloadClient {
    client: reqwest::Client,
    runtime: tokio::runtime::Runtime,
}

impl DownloadClient {
    pub fn new() -> Result<Self, String> {
        let client = reqwest::Client::builder()
            .https_only(true)
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(Duration::from_secs(15))
            .timeout(Duration::from_secs(180))
            .user_agent("OrielBrowser/0.1 offline-language-pack")
            .build()
            .map_err(|error| format!("model_download_client: {error}"))?;
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|error| format!("model_download_runtime: {error}"))?;
        Ok(Self { client, runtime })
    }
}

async fn cancellable<F: std::future::Future>(
    cancel: &AtomicBool,
    future: F,
) -> Result<F::Output, String> {
    check_cancelled(cancel)?;
    tokio::pin!(future);
    loop {
        tokio::select! {
            result = &mut future => return Ok(result),
            _ = tokio::time::sleep(Duration::from_millis(100)) => check_cancelled(cancel)?,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture() -> ModelFile {
        ModelFile {
            url: "https://storage.googleapis.com/bergamot-models-sandbox/0.3.4/test.bin".into(),
            sha256: format!("{:x}", Sha256::digest(b"known model")),
            size: 11,
        }
    }

    #[test]
    fn cancellation_interrupts_a_stalled_io_future_without_waiting_for_http_timeout() {
        use std::sync::{atomic::Ordering, Arc};
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_time()
            .build()
            .unwrap();
        let cancel = Arc::new(AtomicBool::new(false));
        let worker_cancel = Arc::clone(&cancel);
        let setter = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(20));
            worker_cancel.store(true, Ordering::Release);
        });
        let started = std::time::Instant::now();
        let result = runtime.block_on(cancellable(&cancel, std::future::pending::<()>()));
        setter.join().unwrap();
        assert_eq!(result.unwrap_err(), "translation_cancelled");
        assert!(started.elapsed() < Duration::from_secs(2));
    }

    #[test]
    fn cancelled_cache_verification_and_temporary_cleanup_preserve_completed_model() {
        let temporary = tempfile::tempdir().unwrap();
        let cache = Cache::new(temporary.path().join("models")).unwrap();
        let model = fixture();
        fs::write(cache.path(&model), b"known model").unwrap();
        let unfinished = cache.root.join("partial.tmp");
        fs::write(&unfinished, b"incomplete").unwrap();
        {
            let _cleanup = TemporaryDownload(unfinished.clone());
            assert_eq!(
                cache
                    .verified_cancellable(&model, &AtomicBool::new(true))
                    .unwrap_err(),
                "translation_cancelled"
            );
        }
        assert!(!unfinished.exists());
        assert!(cache.verified(&model).unwrap());
    }

    #[test]
    fn missing_and_tampered_cache_are_never_served() {
        let temporary = tempfile::tempdir().unwrap();
        let cache = Cache::new(temporary.path().join("models")).unwrap();
        let model = fixture();
        assert!(!cache.verified(&model).unwrap());
        fs::write(cache.path(&model), b"known model").unwrap();
        assert!(cache.verified(&model).unwrap());
        assert_eq!(
            cache.read_verified(&model).unwrap().unwrap(),
            b"known model"
        );
        fs::write(cache.path(&model), b"wrong model").unwrap();
        assert!(!cache.verified(&model).unwrap());
        assert!(cache.read_verified(&model).unwrap().is_none());
    }

    #[cfg(unix)]
    #[test]
    fn cached_model_cannot_be_a_symlink() {
        use std::os::unix::fs::{symlink, PermissionsExt};
        let temporary = tempfile::tempdir().unwrap();
        let cache = Cache::new(temporary.path().join("models")).unwrap();
        let model = fixture();
        let outside = temporary.path().join("outside");
        fs::write(&outside, b"known model").unwrap();
        symlink(&outside, cache.path(&model)).unwrap();
        assert!(cache.verified(&model).is_err());
        assert!(cache.read_verified(&model).is_err());
        assert_eq!(
            fs::metadata(&cache.root).unwrap().permissions().mode() & 0o777,
            0o700
        );
    }
}
