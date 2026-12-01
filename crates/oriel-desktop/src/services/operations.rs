//! Execute authorized vault actions, including local keychain and file operations.

use super::{
    erase_secrets,
    fill::{credential_fill_script, fill_script, frame_fill_script},
};
use oriel_vault::Vault;
use serde_json::{json, Value};
use std::path::PathBuf;
use zeroize::Zeroizing;

fn text<'a>(value: &'a Value, key: &str) -> Result<&'a str, String> {
    value
        .get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("Brak pola: {key}"))
}

pub(super) fn run_vault(
    vault: &mut Vault,
    action: &str,
    payload: &mut Value,
) -> Result<Value, String> {
    match action {
        "status" => Ok(json!({"ok":true,"status":vault.status()})),
        "unlock" => {
            let password = payload
                .get_mut("password")
                .ok_or("Brak hasła głównego.")?
                .take();
            let Value::String(password) = password else {
                return Err("Nieprawidłowe hasło główne.".into());
            };
            let password = Zeroizing::new(password);
            let remember = payload["remember_keychain"].as_bool() == Some(true);
            if remember && vault.status()["unlocked"].as_bool() == Some(true) {
                return Err(
                    "Najpierw zablokuj sejf, aby ponownie potwierdzić hasło główne.".into(),
                );
            }
            vault.unlock(&password)?;
            let saved = remember
                && crate::platform::ffi::remember_master_password(
                    text(payload, "profile_id")?,
                    &password,
                );
            Ok(json!({"ok":true,"records":vault.list(),"keychain_saved":saved}))
        }
        "unlock_keychain" => {
            if vault.status()["unlocked"].as_bool() == Some(true) {
                return Ok(json!({"ok":true,"records":vault.list()}));
            }
            if vault.status()["exists"].as_bool() != Some(true) {
                return Err("Nie ma istniejącego sejfu do odblokowania.".into());
            }
            let password = Zeroizing::new(crate::platform::ffi::read_master_password(text(
                payload,
                "profile_id",
            )?));
            if password.is_empty() {
                return Err("Nie odczytano hasła z pęku kluczy macOS.".into());
            }
            vault.unlock(&password)?;
            Ok(json!({"ok":true,"records":vault.list()}))
        }
        "forget_keychain" => {
            if !crate::platform::ffi::forget_master_password(text(payload, "profile_id")?) {
                return Err("Nie udało się usunąć wpisu z pęku kluczy.".into());
            }
            Ok(json!({"ok":true}))
        }
        "lock" => {
            vault.lock();
            Ok(json!({"ok":true}))
        }
        "list" => {
            if vault.status()["unlocked"].as_bool() != Some(true) {
                return Err("Odblokuj sejf.".into());
            }
            Ok(json!({"ok":true,"records":vault.list()}))
        }
        "login_inspect" | "frame_login_inspect" => {
            vault.inspect_login_offer(payload.get("record").ok_or("Brak kandydata logowania.")?)
        }
        "login_save" | "frame_login_save" => {
            let kind = text(payload, "kind")?.to_owned();
            let revision = text(payload, "revision")?.to_owned();
            let record = payload
                .get_mut("record")
                .ok_or("Brak kandydata logowania.")?;
            vault.save_login_offer(record, &kind, &revision)
        }
        "save" => {
            let record = payload.get_mut("record").ok_or("Brak wpisu.")?.take();
            Ok(json!({"ok":true,"record":vault.upsert(record)?}))
        }
        "remove" => {
            vault.remove(text(payload, "id")?)?;
            Ok(json!({"ok":true}))
        }
        "reveal" => {
            let id = text(payload, "id")?;
            let mut record = vault
                .list()
                .as_array()
                .and_then(|list| list.iter().find(|record| record["id"].as_str() == Some(id)))
                .cloned()
                .ok_or("Nie znaleziono wpisu w odblokowanym sejfie.")?;
            record["password"] = Value::String(vault.reveal(id)?);
            Ok(json!({"ok":true,"record":record}))
        }
        "fill" => {
            let origin = text(payload, "origin")?;
            let container = text(payload, "container_id")?;
            let mut credentials = vault.fill(text(payload, "id")?, origin, container)?;
            let script = fill_script(origin, &credentials);
            erase_secrets(&mut credentials);
            Ok(
                json!({"ok":true,"script":script,"tab_id":payload["tab_id"],"origin":origin,"container_id":container}),
            )
        }
        "autofill" => {
            if vault.status()["unlocked"].as_bool() != Some(true) {
                return Err("Sejf jest zablokowany.".into());
            }
            let origin = text(payload, "origin")?;
            let container = text(payload, "container_id")?;
            let records = vault.list();
            let mut matches = records.as_array().into_iter().flatten().filter(|record| {
                record["origin"].as_str() == Some(origin)
                    && record["container_id"].as_str() == Some(container)
            });
            let Some(record) = matches.next() else {
                return Ok(json!({"ok":true}));
            };
            if matches.next().is_some() {
                return Ok(json!({"ok":true}));
            }
            let mut credentials = vault.fill(text(record, "id")?, origin, container)?;
            let script = credential_fill_script(origin, &credentials, true);
            erase_secrets(&mut credentials);
            Ok(
                json!({"ok":true,"script":script,"tab_id":payload["tab_id"],"origin":origin,"container_id":container}),
            )
        }
        "frame_accounts" => {
            if vault.status()["unlocked"].as_bool() != Some(true) {
                return Err("Sejf jest zablokowany.".into());
            }
            let origin = text(payload, "origin")?;
            let container = text(payload, "container_id")?;
            let records = vault.list();
            let matches: Vec<Value> = records
                .as_array()
                .into_iter()
                .flatten()
                .filter(|r| {
                    r["origin"].as_str() == Some(origin)
                        && r["container_id"].as_str() == Some(container)
                })
                .take(5000)
                .map(|r| json!({"id":r["id"],"username":r["username"],"label":r["label"]}))
                .collect();
            Ok(json!({"ok":true,"records":matches}))
        }
        "frame_fill" | "frame_autofill" => {
            let origin = text(payload, "origin")?;
            let container = text(payload, "container_id")?;
            let id = text(payload, "id")?;
            let automatic = action == "frame_autofill";
            if automatic {
                if text(payload, "top_origin")? != origin {
                    return Err("Automatyczne wypełnianie obcej ramki jest niedozwolone.".into());
                }
                let records = vault.list();
                let mut matching = records.as_array().into_iter().flatten().filter(|r| {
                    r["origin"].as_str() == Some(origin)
                        && r["container_id"].as_str() == Some(container)
                });
                if matching.next().and_then(|r| r["id"].as_str()) != Some(id)
                    || matching.next().is_some()
                {
                    return Err("Wybierz konto ręcznie.".into());
                }
            }
            let mut credentials = vault.fill(id, origin, container)?;
            let script = frame_fill_script(payload, &credentials, automatic);
            erase_secrets(&mut credentials);
            Ok(json!({"ok":true,"script":script}))
        }
        "import" => {
            let path = PathBuf::from(text(payload, "path")?);
            if !path.is_absolute() {
                return Err("Wybierz pełną ścieżkę pliku sejfu.".into());
            }
            let password = payload
                .get_mut("password")
                .ok_or("Brak hasła starego sejfu.")?
                .take();
            let Value::String(password) = password else {
                return Err("Nieprawidłowe hasło.".into());
            };
            let password = Zeroizing::new(password);
            Ok(json!({"ok":true,"import":vault.import_legacy(&path,&password)?}))
        }
        "codes" => {
            if vault.status()["unlocked"].as_bool() != Some(true) {
                return Err("Odblokuj sejf.".into());
            }
            Ok(json!({"ok":true,"records":vault.list_codes()}))
        }
        "code_add" => {
            let record = payload
                .get_mut("record")
                .ok_or("Brak konfiguracji kodu.")?
                .take();
            Ok(json!({"ok":true,"record":vault.add_code(record)?}))
        }
        "code_remove" => {
            vault.remove_code(text(payload, "id")?)?;
            Ok(json!({"ok":true}))
        }
        "code" => {
            let mut result = vault.code(text(payload, "id")?)?;
            result["ok"] = Value::Bool(true);
            Ok(result)
        }
        "codes_export" | "codes_import" => {
            let path = PathBuf::from(text(payload, "path")?);
            if !path.is_absolute() {
                return Err("Wybierz pełną ścieżkę pliku.".into());
            }
            let password = payload
                .get_mut("password")
                .ok_or("Brak hasła kopii.")?
                .take();
            let Value::String(password) = password else {
                return Err("Nieprawidłowe hasło kopii.".into());
            };
            let password = Zeroizing::new(password);
            if action == "codes_export" {
                let encrypted = vault.export_codes(&password)?;
                write_export(&path, encrypted.as_bytes())?;
                Ok(json!({"ok":true}))
            } else {
                use std::io::Read;
                let metadata = std::fs::symlink_metadata(&path).map_err(|e| e.to_string())?;
                if !metadata.is_file()
                    || metadata.file_type().is_symlink()
                    || metadata.len() > 16 * 1024 * 1024
                {
                    return Err("Nieprawidłowy plik kopii sejfu.".into());
                }
                let mut encrypted = String::new();
                std::fs::File::open(path)
                    .map_err(|e| e.to_string())?
                    .take(16 * 1024 * 1024 + 1)
                    .read_to_string(&mut encrypted)
                    .map_err(|e| e.to_string())?;
                if encrypted.len() > 16 * 1024 * 1024 {
                    return Err("Plik kopii jest zbyt duży.".into());
                }
                Ok(json!({"ok":true,"import":vault.import_codes(&encrypted,&password)?}))
            }
        }
        _ => Err("Nieznana operacja sejfu.".into()),
    }
}

fn write_export(path: &std::path::Path, bytes: &[u8]) -> Result<(), String> {
    use std::io::Write;
    let parent = path.parent().ok_or("Brak katalogu docelowego.")?;
    if !parent.is_dir() {
        return Err("Wybrany katalog nie istnieje.".into());
    }
    let temporary = parent.join(format!(".oriel-vault-export-{}.tmp", uuid::Uuid::new_v4()));
    let result = (|| {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&temporary).map_err(|e| e.to_string())?;
        file.write_all(bytes)
            .and_then(|_| file.sync_all())
            .map_err(|e| e.to_string())?;
        drop(file);
        std::fs::rename(&temporary, path).map_err(|e| e.to_string())?;
        #[cfg(unix)]
        std::fs::File::open(parent)
            .and_then(|dir| dir.sync_all())
            .map_err(|e| e.to_string())?;
        Ok(())
    })();
    let _ = std::fs::remove_file(temporary);
    result
}
