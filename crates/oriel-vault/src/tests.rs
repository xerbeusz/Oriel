use super::*;
use base64::{engine::general_purpose::STANDARD, Engine};
use std::fs;

struct Directory(PathBuf);
impl Directory {
    fn new() -> Self {
        Self(std::env::temp_dir().join(format!("oriel-vault-test-{}", Uuid::new_v4())))
    }
}
impl Drop for Directory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn unlocked_for_storage_tests(directory: &Directory) -> Vault {
    let mut vault = Vault::open(directory.0.clone()).unwrap();
    // Fixed keys are confined to tests unrelated to password derivation. The
    // integration test below exercises the production scrypt parameters.
    vault.unlocked = Some(Unlocked {
        key: Zeroizing::new([7; 32]),
        salt: [3; 16],
        contents: Contents::empty(),
    });
    vault.commit(Contents::empty()).unwrap();
    vault
}

fn record() -> Value {
    json!({"origin":"https://example.com/login","container_id":"default","username":"test-user",
        "password":"never-write-this-in-cleartext","label":"Example"})
}

#[test]
fn vault_can_move_to_a_dedicated_worker() {
    fn assert_send<T: Send>() {}
    assert_send::<Vault>();
}

#[test]
fn master_password_roundtrip_wrong_password_and_authenticated_recovery() {
    let directory = Directory::new();
    let mut vault = Vault::open(directory.0.clone()).unwrap();
    assert_eq!(vault.status()["exists"], false);
    assert!(vault.unlock("short").is_err());
    vault.unlock("correct-example-master-password").unwrap();
    let metadata = vault.upsert(record()).unwrap();
    let id = metadata["id"].as_str().unwrap().to_owned();
    assert!(metadata.get("password").is_none());
    assert!(!vault.list().to_string().contains("never-write-this"));
    assert_eq!(
        vault
            .fill(&id, "https://example.com/another/path", "default")
            .unwrap()["password"],
        "never-write-this-in-cleartext"
    );
    assert!(vault.fill(&id, "http://example.com", "default").is_err());
    assert!(vault
        .fill(&id, "https://example.com.evil.test", "default")
        .is_err());
    assert!(vault.fill(&id, "https://example.com", "different").is_err());
    vault.lock();
    assert_eq!(vault.status()["unlocked"], false);
    assert_eq!(vault.list(), json!([]));
    assert!(vault.reveal(&id).is_err());
    assert!(vault.unlock("incorrect-example-master-password").is_err());
    vault.unlock("correct-example-master-password").unwrap();
    assert_eq!(vault.reveal(&id).unwrap(), "never-write-this-in-cleartext");
    drop(vault);
    fs::write(directory.0.join(files::MAIN), b"damaged primary").unwrap();
    let mut recovered = Vault::open(directory.0.clone()).unwrap();
    recovered.unlock("correct-example-master-password").unwrap();
    assert_eq!(
        recovered.reveal(&id).unwrap(),
        "never-write-this-in-cleartext"
    );
    assert!(recovered.status()["notice"]
        .as_str()
        .unwrap()
        .contains("Odtworzono"));
}

#[test]
fn encryption_is_authenticated_and_each_commit_has_a_fresh_nonce() {
    let directory = Directory::new();
    let mut vault = unlocked_for_storage_tests(&directory);
    vault.upsert(record()).unwrap();
    let before = fs::read(directory.0.join(files::MAIN)).unwrap();
    assert!(!String::from_utf8_lossy(&before).contains("test-user"));
    assert!(!String::from_utf8_lossy(&before).contains("never-write-this"));
    let envelope = Envelope::parse(&before, FORMAT, false).unwrap();
    let key = &vault.require().unwrap().key;
    let mut corrupted = Envelope::parse(&before, FORMAT, false).unwrap();
    let mut tag = STANDARD.decode(&corrupted.tag).unwrap();
    tag[0] ^= 1;
    corrupted.tag = STANDARD.encode(tag);
    assert!(crypto::unseal(&corrupted, key).is_err());
    let mut corrupted = Envelope::parse(&before, FORMAT, false).unwrap();
    corrupted.format = Some("changed-format".into());
    assert!(crypto::unseal(&corrupted, key).is_err());
    vault.upsert(record()).unwrap();
    let next = Envelope::parse(
        &fs::read(directory.0.join(files::MAIN)).unwrap(),
        FORMAT,
        false,
    )
    .unwrap();
    assert_ne!(envelope.iv, next.iv);
}

#[test]
fn delete_commits_to_both_recoverable_copies() {
    let directory = Directory::new();
    let mut vault = unlocked_for_storage_tests(&directory);
    let metadata = vault.upsert(record()).unwrap();
    vault.remove(metadata["id"].as_str().unwrap()).unwrap();
    for name in [files::MAIN, files::BACKUP] {
        let envelope =
            Envelope::parse(&fs::read(directory.0.join(name)).unwrap(), FORMAT, false).unwrap();
        let clear = decode_contents(&envelope, &vault.require().unwrap().key).unwrap();
        assert!(clear.entries.is_empty());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            fs::metadata(directory.0.join(files::MAIN))
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o600
        );
        assert_eq!(
            fs::metadata(&directory.0).unwrap().permissions().mode() & 0o777,
            0o700
        );
    }
}

#[test]
fn invalid_records_and_external_changes_do_not_mutate_current_credentials() {
    let directory = Directory::new();
    let mut vault = unlocked_for_storage_tests(&directory);
    vault.upsert(record()).unwrap();
    let before = vault.list();
    for origin in [
        "http://example.com",
        "https://user:secret@example.com",
        "javascript:alert(1)",
        "file:///etc/passwd",
    ] {
        let mut value = record();
        value["origin"] = json!(origin);
        assert!(vault.upsert(value).is_err());
    }
    let mut value = record();
    value["container_id"] = json!("../different");
    assert!(vault.upsert(value).is_err());
    assert_eq!(vault.list(), before);
    fs::write(directory.0.join(files::MAIN), b"external data must survive").unwrap();
    let mut value = record();
    value["username"] = json!("different-user");
    assert!(vault.upsert(value).is_err());
    assert_eq!(vault.list(), before);
    assert_eq!(
        fs::read(directory.0.join(files::MAIN)).unwrap(),
        b"external data must survive"
    );
}

#[test]
fn vault_read_checks_changes_removals_and_additions_for_each_copy() {
    let changed = "Pliki sejfu zmieniono poza aplikacją. Ponownie otwórz sejf; istniejące dane nie zostały nadpisane.";
    for name in [files::MAIN, files::BACKUP] {
        let directory = Directory::new();
        let mut vault = unlocked_for_storage_tests(&directory);
        vault.lock();
        let path = directory.0.join(name);
        let original = fs::read(&path).unwrap();
        let mut edited = original.clone();
        edited.push(b' '); // Valid JSON with the same envelope but a different fingerprint.
        fs::write(&path, edited).unwrap();
        assert_eq!(vault.unlock("example-password").unwrap_err(), changed);

        fs::remove_file(&path).unwrap();
        assert_eq!(vault.unlock("example-password").unwrap_err(), changed);
        drop(vault);

        let mut reopened = Vault::open(directory.0.clone()).unwrap();
        let (main, backup) = reopened.files.read().unwrap();
        assert_eq!(main.transpose().unwrap().is_none(), name == files::MAIN);
        assert_eq!(backup.transpose().unwrap().is_none(), name == files::BACKUP);
        fs::write(&path, original).unwrap();
        assert_eq!(reopened.unlock("example-password").unwrap_err(), changed);
    }
}

#[test]
fn vault_read_rejects_oversized_and_nonregular_copies() {
    let directory = Directory::new();
    let mut vault = unlocked_for_storage_tests(&directory);
    vault.lock();
    let backup = directory.0.join(files::BACKUP);
    let invalid = "Nieprawidłowy plik sejfu.";
    fs::OpenOptions::new()
        .write(true)
        .open(&backup)
        .unwrap()
        .set_len(crypto::MAX_FILE as u64 + 1)
        .unwrap();
    assert_eq!(vault.unlock("example-password").unwrap_err(), invalid);

    fs::remove_file(&backup).unwrap();
    fs::create_dir(&backup).unwrap();
    assert_eq!(vault.unlock("example-password").unwrap_err(), invalid);

    #[cfg(unix)]
    {
        fs::remove_dir(&backup).unwrap();
        std::os::unix::fs::symlink(directory.0.join(files::MAIN), &backup).unwrap();
        assert_eq!(vault.unlock("example-password").unwrap_err(), invalid);
    }
}

#[test]
fn two_writers_and_unrecoverable_corruption_are_rejected() {
    let directory = Directory::new();
    let vault = unlocked_for_storage_tests(&directory);
    assert!(Vault::open(directory.0.clone()).is_err());
    drop(vault);
    fs::write(directory.0.join(files::MAIN), b"broken-main").unwrap();
    fs::write(directory.0.join(files::BACKUP), b"broken-backup").unwrap();
    assert!(Vault::open(directory.0.clone()).is_err());
    assert_eq!(
        fs::read(directory.0.join(files::MAIN)).unwrap(),
        b"broken-main"
    );
    assert_eq!(
        fs::read(directory.0.join(files::BACKUP)).unwrap(),
        b"broken-backup"
    );
}

#[test]
fn explicit_original_glass_v1_v2_import_is_compatible_and_source_is_unchanged() {
    let directory = Directory::new();
    let mut vault = unlocked_for_storage_tests(&directory);
    let fixtures = [
        include_str!("../tests/fixtures/glass-v1.json"),
        include_str!("../tests/fixtures/glass-v2.json"),
    ];
    for (index, fixture) in fixtures.iter().enumerate() {
        let source = directory.0.join(format!("legacy-{index}.json"));
        fs::write(&source, fixture).unwrap();
        let report = vault
            .import_legacy(&source, "oriel-test-fixture-password")
            .unwrap();
        assert_eq!(report["updated"], 0);
        assert_eq!(fs::read_to_string(&source).unwrap(), *fixture);
    }
    assert_eq!(vault.list().as_array().unwrap().len(), 1);
    assert_eq!(vault.list_codes().as_array().unwrap().len(), 1);
    let id = vault.list()[0]["id"].as_str().unwrap().to_owned();
    assert_eq!(
        vault
            .fill(&id, "https://legacy.example", "default")
            .unwrap()["password"],
        "only-a-test-fixture"
    );
}

#[test]
fn totp_rfc6238_vectors_and_metadata_never_expose_secret() {
    let directory = Directory::new();
    let mut vault = unlocked_for_storage_tests(&directory);
    let metadata=vault.add_code(json!({"container_id":"default","origin":"https://example.com","username":"test",
        "setup":"otpauth://totp/Example:test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example&digits=8","label":"RFC test"})).unwrap();
    let id = metadata["id"].as_str().unwrap();
    assert!(!vault.list_codes().to_string().contains("GEZDG"));
    assert!(metadata.get("secret").is_none());
    for (seconds, expected) in [
        (59, "94287082"),
        (1111111109, "07081804"),
        (1111111111, "14050471"),
        (1234567890, "89005924"),
        (2000000000, "69279037"),
        (20000000000, "65353130"),
    ] {
        assert_eq!(vault.code_at(id, seconds * 1000).unwrap()["code"], expected);
    }
    vault.remove_code(id).unwrap();
    assert!(vault.code(id).is_err());
}

#[test]
fn totp_normalization_preserves_raw_and_uri_setup() {
    // Public RFC 6238 test seed, not a credential for any account.
    let seed = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
    let lowercase = seed.to_ascii_lowercase();
    let raw = format!(" {} \n{}", &lowercase[..16], &lowercase[16..]);
    assert_eq!(totp::parse(&raw).unwrap().secret, seed);
    let uri = format!("OTPAUTH://totp/RFC-test?secret={lowercase}");
    assert_eq!(totp::parse(&uri).unwrap().secret, seed);
    assert!(totp::parse("ąąąąą").is_err());
}

#[test]
fn totp_input_rejects_ambiguous_or_malformed_setup() {
    for setup in [
        "AAAA",
        "otpauth://hotp/test?secret=GEZDGNBVGY3TQOJQ&counter=1",
        "otpauth://totp/test?secret=GEZDGNBVGY3TQOJQ&secret=GEZDGNBVGY3TQOJQ",
        "otpauth://totp/test?secret=GEZDGNBVGY3TQOJQ&digits=7",
        "otpauth://totp/test?secret=GEZDGNBVGY3TQOJQ&period=1",
        "otpauth://totp/test?secret=GEZDGNBVGY3TQOJQ#fragment",
    ] {
        assert!(totp::parse(setup).is_err(), "accepted invalid setup");
    }
}

#[test]
fn encrypted_totp_export_import_preserves_scope_and_deduplicates() {
    let source_directory = Directory::new();
    let mut source = unlocked_for_storage_tests(&source_directory);
    source.add_code(json!({"container_id":"dedicated-container","origin":"https://example.com","username":"user",
        "setup":"GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ","label":"Test TOTP"})).unwrap();
    assert!(source.export_codes("too short").is_err());
    let encrypted = source.export_codes("test-backup-password-12345").unwrap();
    assert!(!encrypted.contains("GEZDGNBV") && !encrypted.contains("dedicated-container"));
    let destination_directory = Directory::new();
    let mut destination = unlocked_for_storage_tests(&destination_directory);
    assert!(destination
        .import_codes(&encrypted, "wrong-backup-password-123")
        .is_err());
    assert_eq!(destination.list_codes(), json!([]));
    let report = destination
        .import_codes(&encrypted, "test-backup-password-12345")
        .unwrap();
    assert_eq!(report["added"], 1);
    assert_eq!(report["remapped"], 0);
    assert_eq!(
        destination.list_codes()[0]["container_id"],
        "dedicated-container"
    );
    assert_eq!(
        destination
            .import_codes(&encrypted, "test-backup-password-12345")
            .unwrap()["added"],
        0
    );
}

#[test]
fn login_offer_is_read_only_until_explicit_save_and_updates_only_exact_account() {
    let directory = Directory::new();
    let mut vault = unlocked_for_storage_tests(&directory);
    let mut candidate = json!({"origin":"https://example.com","container_id":"default",
        "username":"test-user","password":"synthetic-example-one"});
    let original = fs::read(directory.0.join(files::MAIN)).unwrap();
    let check = vault.inspect_login_offer(&candidate).unwrap();
    assert_eq!(check["kind"], "new");
    assert!(check.get("password").is_none());
    assert_eq!(fs::read(directory.0.join(files::MAIN)).unwrap(), original);
    assert!(vault
        .save_login_offer(&mut candidate.clone(), "new", "0")
        .is_err());
    assert_eq!(fs::read(directory.0.join(files::MAIN)).unwrap(), original);
    let added = vault
        .save_login_offer(
            &mut candidate.clone(),
            "new",
            check["revision"].as_str().unwrap(),
        )
        .unwrap();
    let id = added["record"]["id"].as_str().unwrap().to_owned();
    assert!(added["record"].get("password").is_none());
    assert_eq!(
        vault.inspect_login_offer(&candidate).unwrap()["kind"],
        "same"
    );
    assert_eq!(vault.list().as_array().unwrap().len(), 1);
    candidate["password"] = json!("synthetic-example-two");
    let check = vault.inspect_login_offer(&candidate).unwrap();
    assert_eq!(check["kind"], "update");
    let before_update = fs::read(directory.0.join(files::MAIN)).unwrap();
    assert_eq!(vault.reveal(&id).unwrap(), "synthetic-example-one");
    assert_eq!(
        fs::read(directory.0.join(files::MAIN)).unwrap(),
        before_update
    );
    let updated = vault
        .save_login_offer(
            &mut candidate.clone(),
            "update",
            check["revision"].as_str().unwrap(),
        )
        .unwrap();
    assert_eq!(updated["record"]["id"].as_str(), Some(id.as_str()));
    assert_eq!(vault.reveal(&id).unwrap(), "synthetic-example-two");
    for (field, value) in [
        ("origin", "https://sub.example.com"),
        ("container_id", "other"),
        ("username", "other-user"),
    ] {
        let mut distinct = candidate.clone();
        distinct[field] = json!(value);
        assert_eq!(vault.inspect_login_offer(&distinct).unwrap()["kind"], "new");
    }
    let mut invalid = candidate.clone();
    invalid["origin"] = json!("http://example.com");
    assert!(vault.inspect_login_offer(&invalid).is_err());
    invalid["origin"] = json!("https://example.com/path");
    assert!(vault.inspect_login_offer(&invalid).is_err());
    let disk = fs::read(directory.0.join(files::MAIN)).unwrap();
    assert!(!String::from_utf8_lossy(&disk).contains("synthetic-example-two"));
    vault.lock();
    assert!(vault.inspect_login_offer(&candidate).is_err());
    assert!(vault
        .save_login_offer(
            &mut candidate,
            "update",
            check["revision"].as_str().unwrap()
        )
        .is_err());
}
