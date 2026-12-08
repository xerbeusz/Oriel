//! Per-profile encrypted credentials. Invoke on a dedicated serial worker: scrypt
//! and durable disk commits are intentionally never hidden on a GUI callback.
//! No legacy profile is opened without the explicit import_legacy operation.

mod crypto;
mod files;
mod totp;

use crypto::{Envelope, Key, AUTH_ERROR, FORMAT};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::HashSet,
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};
use url::Url;
use uuid::Uuid;
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

#[derive(Clone, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
#[serde(deny_unknown_fields)]
struct Password {
    id: String,
    origin: String,
    container: String,
    username: String,
    password: String,
    #[serde(default)]
    label: String,
}

impl Password {
    fn metadata(&self) -> Value {
        json!({"id":self.id,"origin":self.origin,"container_id":self.container,
            "username":self.username,"label":if self.label.is_empty() { &self.origin } else { &self.label }})
    }
}

#[derive(Clone, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
#[serde(deny_unknown_fields)]
struct Contents {
    #[serde(default)]
    revision: u64,
    entries: Vec<Password>,
    codes: Vec<totp::Code>,
}

impl Contents {
    fn empty() -> Self {
        Self {
            revision: 0,
            entries: Vec::new(),
            codes: Vec::new(),
        }
    }
}

struct Unlocked {
    key: Key,
    salt: [u8; 16],
    contents: Contents,
}

pub struct Vault {
    files: files::Files,
    unlocked: Option<Unlocked>,
    notice: String,
}

impl Vault {
    pub fn open(directory: PathBuf) -> Result<Self, String> {
        Ok(Self {
            files: files::Files::open(directory)?,
            unlocked: None,
            notice: String::new(),
        })
    }

    /// The caller owns `password`; it must erase its own input and UI field.
    /// This method erases its temporary UTF-8 copy and all rejected derived keys.
    pub fn unlock(&mut self, password: &str) -> Result<(), String> {
        if self.unlocked.is_some() {
            return Ok(());
        }
        validate_master(password, !self.files.exists())?;
        let password = Zeroizing::new(password.as_bytes().to_vec());
        let (main, backup) = self.files.read()?;
        if main.is_none() && backup.is_none() {
            let salt = crypto::random::<16>()?;
            let key = crypto::derive(&password, &salt, 2)?;
            let mut contents = Contents::empty();
            contents.revision = 1;
            let encrypted = crypto::seal(FORMAT, &contents, &key, &salt)?;
            self.files.write(&encrypted)?;
            self.unlocked = Some(Unlocked {
                key,
                salt,
                contents,
            });
            return Ok(());
        }
        // Both copies are authenticated. The revision lives inside ciphertext,
        // so tampering with metadata cannot select an older encrypted state.
        let mut keys: Vec<([u8; 16], u8, Key)> = Vec::new();
        let mut authenticate =
            |candidate: Option<Result<Envelope, String>>| -> Option<Result<Unlocked, String>> {
                candidate.map(|candidate| {
                    let envelope = candidate?;
                    let salt = envelope.salt_bytes()?;
                    let key = match keys
                        .iter()
                        .find(|(s, v, _)| s == &salt && *v == envelope.version)
                    {
                        Some((_, _, key)) => key.clone(),
                        None => {
                            let key = crypto::derive(&password, &salt, envelope.version)?;
                            keys.push((salt, envelope.version, key.clone()));
                            key
                        }
                    };
                    let contents = decode_contents(&envelope, &key)?;
                    Ok(Unlocked {
                        key,
                        salt,
                        contents,
                    })
                })
            };
        let main = authenticate(main);
        let backup = authenticate(backup);
        let (mut selected, repair, damaged_main) = match (main, backup) {
            (Some(Ok(main)), Some(Ok(backup)))
                if backup.contents.revision > main.contents.revision =>
            {
                (backup, true, false)
            }
            (Some(Ok(main)), Some(Ok(_))) => (main, false, false),
            (Some(Ok(main)), _) => (main, true, false),
            (None, Some(Ok(backup))) => (backup, true, false),
            (Some(Err(_)), Some(Ok(backup))) => (backup, true, true),
            _ => return Err(AUTH_ERROR.into()),
        };
        if repair {
            if damaged_main {
                self.files.preserve_damaged_main()?;
            }
            selected.contents.revision = selected.contents.revision.saturating_add(1);
            let encrypted =
                crypto::seal(FORMAT, &selected.contents, &selected.key, &selected.salt)?;
            self.files.write(&encrypted)?;
            self.notice = "Odtworzono poprawną kopię sejfu po uwierzytelnieniu.".into();
        }
        self.unlocked = Some(selected);
        Ok(())
    }

    pub fn lock(&mut self) {
        // Zeroizing key and ZeroizeOnDrop credential records are dropped here.
        self.unlocked = None;
    }

    pub fn status(&self) -> Value {
        json!({"exists":self.files.exists(),"configured":self.files.exists(),"unlocked":self.unlocked.is_some(),"notice":self.notice})
    }

    pub fn list(&self) -> Value {
        Value::Array(
            self.unlocked
                .as_ref()
                .map(|u| u.contents.entries.iter().map(Password::metadata).collect())
                .unwrap_or_default(),
        )
    }

    /// Check only a locally submitted candidate; never return a stored secret.
    pub fn inspect_login_offer(&self, record: &Value) -> Result<Value, String> {
        let current = self.require()?;
        let object = record
            .as_object()
            .ok_or("Nieprawidłowy kandydat logowania.")?;
        if object.len() != 4
            || !["origin", "container_id", "username", "password"]
                .iter()
                .all(|key| object.contains_key(*key))
        {
            return Err("Nieprawidłowe pola logowania.".into());
        }
        let origin = canonical_origin(text(record, "origin")?)?;
        if origin != text(record, "origin")? {
            return Err("Wymagany jest dokładny adres pochodzenia HTTPS.".into());
        }
        let container = container_field(record)?;
        validate_container(container)?;
        let username = text(record, "username")?;
        validate_text(username, 512, false)?;
        let password = text(record, "password")?;
        if password.is_empty() || password.len() > 8192 {
            return Err("Nieprawidłowa długość hasła.".into());
        }
        let existing = current
            .contents
            .entries
            .iter()
            .find(|p| p.origin == origin && p.container == container && p.username == username);
        let kind = match existing {
            Some(p) if p.password == password => "same",
            Some(_) => "update",
            None => "new",
        };
        Ok(json!({"ok":true,"kind":kind,"revision":current.contents.revision.to_string()}))
    }

    /// Called only after approval in native browser chrome. Reject a stale
    /// comparison rather than silently overwrite a different vault revision.
    pub fn save_login_offer(
        &mut self,
        record: &mut Value,
        kind: &str,
        revision: &str,
    ) -> Result<Value, String> {
        let info = self.inspect_login_offer(record)?;
        if !matches!(kind, "new" | "update")
            || info["kind"].as_str() != Some(kind)
            || info["revision"].as_str() != Some(revision)
        {
            return Err("Wpis sejfu zmienił się. Potrzebne jest ponowne potwierdzenie.".into());
        }
        let current = self.require()?;
        if kind == "new" && current.contents.entries.len() >= 5000 {
            return Err("Osiągnięto limit haseł.".into());
        }
        // Keep any custom label when updating precisely the matching account.
        let label = current
            .contents
            .entries
            .iter()
            .find(|p| {
                Some(p.origin.as_str()) == record["origin"].as_str()
                    && Some(p.container.as_str()) == record["container_id"].as_str()
                    && Some(p.username.as_str()) == record["username"].as_str()
            })
            .map(|p| p.label.clone())
            .unwrap_or_default();
        record["label"] = Value::String(label);
        let metadata = self.upsert(std::mem::take(record))?;
        Ok(json!({"ok":true,"record":metadata}))
    }

    pub fn upsert(&mut self, mut record: Value) -> Result<Value, String> {
        let password = take_secret(&mut record, "password");
        let current = self.require()?;
        let origin = canonical_origin(text(&record, "origin")?)?;
        let container = container_field(&record)?.to_owned();
        validate_container(&container)?;
        let username = text(&record, "username")?.to_owned();
        validate_text(&username, 512, true)?;
        let label = record
            .get("label")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        validate_text(&label, 120, true)?;
        let requested_id = record.get("id").and_then(Value::as_str).map(str::to_owned);
        let existing = match requested_id.as_deref() {
            Some(id) => Some(
                current
                    .contents
                    .entries
                    .iter()
                    .position(|p| p.id == id)
                    .ok_or("Nie znaleziono hasła do edycji.")?,
            ),
            None => current.contents.entries.iter().position(|p| {
                p.origin == origin && p.container == container && p.username == username
            }),
        };
        let id = existing
            .map(|i| current.contents.entries[i].id.clone())
            .unwrap_or_else(|| Uuid::new_v4().to_string());
        if existing.is_none() && current.contents.entries.len() >= 5000 {
            return Err("Osiągnięto limit haseł.".into());
        }
        if current.contents.entries.iter().enumerate().any(|(i, p)| {
            Some(i) != existing
                && p.origin == origin
                && p.container == container
                && p.username == username
        }) {
            return Err("Takie konto jest już zapisane w tej witrynie i kontenerze.".into());
        }
        let mut password = password?;
        if password.is_empty() || password.len() > 8192 {
            return Err("Hasło wymaga od 1 do 8192 bajtów.".into());
        }
        let entry = Password {
            id,
            origin,
            container,
            username,
            password: std::mem::take(&mut *password),
            label,
        };
        let metadata = entry.metadata();
        let mut next = current.contents.clone();
        if let Some(index) = existing {
            next.entries[index] = entry;
        } else {
            next.entries.push(entry);
        }
        self.commit(next)?;
        Ok(metadata)
    }

    pub fn remove(&mut self, id: &str) -> Result<(), String> {
        let current = self.require()?;
        if !current.contents.entries.iter().any(|p| p.id == id) {
            return Err("Nie znaleziono hasła.".into());
        }
        let mut next = current.contents.clone();
        next.entries.retain(|p| p.id != id);
        self.commit(next)
    }

    /// Returned plaintext belongs to the caller; never place it in general app state.
    pub fn reveal(&self, id: &str) -> Result<String, String> {
        self.require()?
            .contents
            .entries
            .iter()
            .find(|p| p.id == id)
            .map(|p| p.password.clone())
            .ok_or_else(|| "Nie znaleziono hasła.".into())
    }

    /// Call only for a user-initiated fill after verifying the actual focused frame.
    pub fn fill(&self, id: &str, origin: &str, container: &str) -> Result<Value, String> {
        let origin = canonical_origin(origin)?;
        validate_container(container)?;
        let password = self
            .require()?
            .contents
            .entries
            .iter()
            .find(|p| p.id == id && p.origin == origin && p.container == container)
            .ok_or("Hasło nie należy do tej witryny i kontenera.")?;
        Ok(json!({"username":password.username,"password":password.password}))
    }

    /// Explicit read-only import of the user-selected original GLASS V1/V2 file.
    /// Existing destination accounts win on duplicates; container IDs are preserved.
    pub fn import_legacy(&mut self, path: &Path, password: &str) -> Result<Value, String> {
        self.require()?;
        validate_master(password, false)?;
        let raw = files::bytes(path)?.ok_or("Nie znaleziono pliku importu.")?;
        let envelope = Envelope::parse(&raw, FORMAT, true)?;
        let secret = Zeroizing::new(password.as_bytes().to_vec());
        let key = crypto::derive(&secret, &envelope.salt_bytes()?, envelope.version)?;
        let imported = decode_contents(&envelope, &key)?;
        let mut next = self.require()?.contents.clone();
        let mut added = 0;
        let mut codes_added = 0;
        for entry in &imported.entries {
            if next.entries.iter().any(|p| {
                p.origin == entry.origin
                    && p.container == entry.container
                    && p.username == entry.username
            }) {
                continue;
            }
            let mut entry = entry.clone();
            entry.id = Uuid::new_v4().to_string();
            next.entries.push(entry);
            added += 1;
        }
        for code in &imported.codes {
            if next.codes.iter().any(|c| {
                c.secret == code.secret && c.origin == code.origin && c.container == code.container
            }) {
                continue;
            }
            let mut code = code.clone();
            code.id = Uuid::new_v4().to_string();
            next.codes.push(code);
            codes_added += 1;
        }
        validate_contents(&next)?;
        if added > 0 || codes_added > 0 {
            self.commit(next)?;
        }
        Ok(json!({"added":added,"updated":0,"codes_added":codes_added,"containers_preserved":true}))
    }

    pub fn list_codes(&self) -> Value {
        Value::Array(
            self.unlocked
                .as_ref()
                .map(|u| u.contents.codes.iter().map(code_metadata).collect())
                .unwrap_or_default(),
        )
    }

    pub fn add_code(&mut self, mut input: Value) -> Result<Value, String> {
        let raw = take_secret(&mut input, "setup");
        let current = self.require()?;
        if current.contents.codes.len() >= 500 {
            return Err("Osiągnięto limit kodów 2FA.".into());
        }
        let container = container_field(&input)?.to_owned();
        validate_container(&container)?;
        let origin = match input.get("origin") {
            None | Some(Value::Null) => None,
            Some(Value::String(origin)) if origin.is_empty() => None,
            Some(Value::String(origin)) => Some(canonical_origin(origin)?),
            _ => return Err("Nieprawidłowa witryna kodu 2FA.".into()),
        };
        let username = input
            .get("username")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        validate_text(&username, 512, true)?;
        let mut setup = totp::parse(&raw?)?;
        let label = input
            .get("label")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&setup.suggested_label)
            .trim()
            .to_owned();
        let label = if label.is_empty() {
            "Kod 2FA".into()
        } else {
            label
        };
        validate_text(&label, 120, false)?;
        if current
            .contents
            .codes
            .iter()
            .any(|c| c.origin == origin && c.container == container && c.secret == setup.secret)
        {
            return Err("Ten klucz 2FA jest już zapisany w tej witrynie i kontenerze.".into());
        }
        let code = totp::Code {
            id: Uuid::new_v4().to_string(),
            origin,
            container,
            username,
            label,
            secret: std::mem::take(&mut setup.secret),
            algorithm: std::mem::take(&mut setup.algorithm),
            digits: setup.digits,
            period: setup.period,
        };
        let metadata = code_metadata(&code);
        let mut next = current.contents.clone();
        next.codes.push(code);
        self.commit(next)?;
        Ok(metadata)
    }

    pub fn remove_code(&mut self, id: &str) -> Result<(), String> {
        let mut next = self.require()?.contents.clone();
        if !next.codes.iter().any(|c| c.id == id) {
            return Err("Nie znaleziono kodu 2FA.".into());
        }
        next.codes.retain(|c| c.id != id);
        self.commit(next)
    }

    pub fn code(&self, id: &str) -> Result<Value, String> {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|_| "Nieprawidłowy czas systemowy.")?
            .as_millis();
        self.code_at(
            id,
            u64::try_from(now).map_err(|_| "Nieprawidłowy czas systemowy.")?,
        )
    }

    pub fn code_at(&self, id: &str, now_ms: u64) -> Result<Value, String> {
        let code = self
            .require()?
            .contents
            .codes
            .iter()
            .find(|c| c.id == id)
            .ok_or("Nie znaleziono kodu 2FA.")?;
        let (value, expires_at) = totp::generate(code, now_ms)?;
        Ok(json!({"code":value,"expires_at":expires_at,"expiresAt":expires_at}))
    }

    pub fn export_codes(&self, password: &str) -> Result<String, String> {
        let current = self.require()?;
        validate_backup_password(password)?;
        let secret = Zeroizing::new(password.as_bytes().to_vec());
        let salt = crypto::random::<16>()?;
        let key = crypto::derive(&secret, &salt, 2)?;
        let envelope = crypto::seal(crypto::TOTP_FORMAT, &current.contents.codes, &key, &salt)?;
        serde_json::to_string(&envelope).map_err(|e| e.to_string())
    }

    pub fn import_codes(&mut self, raw: &str, password: &str) -> Result<Value, String> {
        self.require()?;
        validate_backup_password(password)?;
        let envelope = Envelope::parse(raw.as_bytes(), crypto::TOTP_FORMAT, false)?;
        let secret = Zeroizing::new(password.as_bytes().to_vec());
        let key = crypto::derive(&secret, &envelope.salt_bytes()?, 2)?;
        let bytes = crypto::unseal(&envelope, &key)?;
        let imported: Vec<totp::Code> = serde_json::from_slice(&bytes).map_err(|_| AUTH_ERROR)?;
        if imported.len() > 500 {
            return Err("Kopia zawiera zbyt wiele kodów 2FA.".into());
        }
        let mut next = self.require()?.contents.clone();
        let mut added = 0;
        for code in &imported {
            validate_code(code)?;
            if next.codes.iter().any(|c| {
                c.secret == code.secret && c.origin == code.origin && c.container == code.container
            }) {
                continue;
            }
            let mut code = code.clone();
            code.id = Uuid::new_v4().to_string();
            next.codes.push(code);
            added += 1;
        }
        validate_contents(&next)?;
        if added > 0 {
            self.commit(next)?;
        }
        Ok(json!({"added":added,"remapped":0,"containers_preserved":true}))
    }

    fn require(&self) -> Result<&Unlocked, String> {
        self.unlocked
            .as_ref()
            .ok_or_else(|| "Odblokuj sejf hasłem głównym.".into())
    }

    fn commit(&mut self, mut next: Contents) -> Result<(), String> {
        let current = self.require()?;
        validate_contents(&next)?;
        next.revision = current
            .contents
            .revision
            .checked_add(1)
            .ok_or("Wyczerpano licznik wersji sejfu.")?;
        let envelope = crypto::seal(FORMAT, &next, &current.key, &current.salt)?;
        self.files.write(&envelope)?;
        self.unlocked
            .as_mut()
            .expect("unlocked for commit")
            .contents = next;
        Ok(())
    }
}

impl Drop for Vault {
    fn drop(&mut self) {
        self.lock();
    }
}

fn decode_contents(envelope: &Envelope, key: &Key) -> Result<Contents, String> {
    let bytes = crypto::unseal(envelope, key)?;
    let contents = if envelope.version == 1 {
        Contents {
            revision: 0,
            entries: serde_json::from_slice(&bytes).map_err(|_| AUTH_ERROR)?,
            codes: Vec::new(),
        }
    } else {
        serde_json::from_slice(&bytes).map_err(|_| AUTH_ERROR)?
    };
    validate_contents(&contents)?;
    Ok(contents)
}

fn validate_contents(contents: &Contents) -> Result<(), String> {
    if contents.entries.len() > 5000 || contents.codes.len() > 500 {
        return Err("Sejf przekroczył limit rekordów.".into());
    }
    let mut ids = HashSet::new();
    let mut accounts = HashSet::new();
    for entry in &contents.entries {
        if Uuid::parse_str(&entry.id).is_err()
            || !ids.insert(&entry.id)
            || canonical_origin(&entry.origin)? != entry.origin
            || !accounts.insert((&entry.origin, &entry.container, &entry.username))
            || entry.password.is_empty()
            || entry.password.len() > 8192
        {
            return Err(AUTH_ERROR.into());
        }
        validate_container(&entry.container)?;
        validate_text(&entry.username, 512, true)?;
        validate_text(&entry.label, 120, true)?;
    }
    for code in &contents.codes {
        validate_code(code)?;
        if !ids.insert(&code.id) {
            return Err(AUTH_ERROR.into());
        }
    }
    Ok(())
}

fn validate_code(code: &totp::Code) -> Result<(), String> {
    if Uuid::parse_str(&code.id).is_err() {
        return Err(AUTH_ERROR.into());
    }
    if let Some(origin) = &code.origin {
        if canonical_origin(origin)? != *origin {
            return Err(AUTH_ERROR.into());
        }
    }
    validate_container(&code.container)?;
    validate_text(&code.username, 512, true)?;
    validate_text(&code.label, 120, false)?;
    let normalized = Zeroizing::new(totp::validate(
        &code.secret,
        &code.algorithm,
        code.digits,
        code.period,
    )?);
    if *normalized != code.secret {
        return Err(AUTH_ERROR.into());
    }
    Ok(())
}

fn code_metadata(code: &totp::Code) -> Value {
    json!({"id":code.id,"origin":code.origin,"container_id":code.container,"username":code.username,
        "label":code.label,"period":code.period,"digits":code.digits,"algorithm":code.algorithm})
}

pub fn canonical_origin(value: &str) -> Result<String, String> {
    if value.len() > 2048 || value.chars().any(char::is_control) {
        return Err("Nieprawidłowy adres HTTPS.".into());
    }
    let url = Url::parse(value).map_err(|_| "Nieprawidłowy adres HTTPS.")?;
    if url.scheme() != "https"
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return Err(
            "Hasła można przypisywać wyłącznie witrynom HTTPS bez danych logowania w adresie."
                .into(),
        );
    }
    Ok(url.origin().ascii_serialization())
}
fn validate_container(value: &str) -> Result<(), String> {
    if value.is_empty()
        || value.len() > 64
        || !value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
    {
        return Err("Nieprawidłowy kontener sejfu.".into());
    }
    Ok(())
}
fn validate_text(value: &str, max: usize, empty: bool) -> Result<(), String> {
    if (!empty && value.trim().is_empty()) || value.chars().count() > max || value.chars().any(|c| c.is_control()
        || matches!(c, '\u{00ad}' | '\u{061c}' | '\u{180e}' | '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{feff}' | '\u{fff9}'..='\u{fffb}')) {
        return Err("Nieprawidłowa nazwa lub nazwa użytkownika.".into());
    }
    Ok(())
}
fn validate_master(password: &str, creating: bool) -> Result<(), String> {
    if password.chars().count() > 1024 || (creating && password.trim().chars().count() < 12) {
        return Err(
            "Nowe hasło główne wymaga co najmniej 12 znaków; maksymalnie 1024 znaki.".into(),
        );
    }
    Ok(())
}
fn validate_backup_password(password: &str) -> Result<(), String> {
    if password.trim().chars().count() < 16 || password.chars().count() > 1024 {
        return Err("Hasło kopii kodów 2FA wymaga od 16 do 1024 znaków.".into());
    }
    Ok(())
}
fn text<'a>(value: &'a Value, name: &str) -> Result<&'a str, String> {
    value
        .get(name)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("Pole {name} musi być tekstem."))
}
fn container_field(value: &Value) -> Result<&str, String> {
    value
        .get("container_id")
        .or_else(|| value.get("container"))
        .and_then(Value::as_str)
        .ok_or_else(|| "Brak kontenera hasła.".into())
}
fn take_secret(value: &mut Value, name: &str) -> Result<Zeroizing<String>, String> {
    match value.get_mut(name) {
        Some(Value::String(secret)) => Ok(Zeroizing::new(std::mem::take(secret))),
        _ => Err(format!("Pole {name} musi być tekstem.")),
    }
}

#[cfg(test)]
mod tests;
