//! Optional JSON-lines adapter for real vault/form integration fixtures.
//! It includes the production guards and operations; it is not the Qt worker.

use oriel_vault::Vault;
use serde_json::{json, Value};
use std::{
    env,
    io::{self, BufRead, Write},
    path::PathBuf,
};
use zeroize::Zeroizing;

#[path = "../../../crates/oriel-desktop/src/backend/context.rs"]
mod context;
#[path = "../../../crates/oriel-desktop/src/services/fill.rs"]
mod fill;
#[path = "../../../crates/oriel-desktop/src/services/operations.rs"]
mod operations;
mod production_secrets {
    include!(concat!(env!("OUT_DIR"), "/production_secrets.rs"));
}
use production_secrets::erase_secrets;

// Explicitly unavailable in this Qt-free probe, including on macOS. These
// functions cannot read, write, or claim to test the real macOS Keychain.
mod platform {
    pub mod ffi {
        pub fn remember_master_password(_: &str, _: &str) -> bool {
            false
        }
        pub fn read_master_password(_: &str) -> String {
            String::new()
        }
        pub fn forget_master_password(_: &str) -> bool {
            false
        }
    }
}

struct Probe {
    root: PathBuf,
    current: Option<(String, Vault)>,
}

impl Probe {
    fn status(&self) -> Value {
        let Some((profile, vault)) = &self.current else {
            return json!({"exists":false,"configured":false,"unlocked":false,"busy":false});
        };
        let mut status = vault.status();
        status["profile_id"] = json!(profile);
        status["busy"] = json!(false);
        status
    }

    fn execute(&mut self, request: &mut Value) -> Result<Value, String> {
        let action = request["action"]
            .as_str()
            .ok_or("Missing action")?
            .to_owned();
        let profile = request["profile"]
            .as_str()
            .ok_or("Missing profile")?
            .to_owned();
        // The probe receives profile selection from the fixture, whereas the
        // desktop backend obtains it from native state. Keep paths contained.
        if profile.is_empty()
            || profile.len() > 200
            || !profile
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_')
        {
            return Err("Invalid fixture profile identifier".into());
        }
        let snapshot = &request["snapshot"];
        if snapshot["active_profile"].as_str() != Some(&profile) {
            return Err("The fixture's active profile changed".into());
        }
        let payload = &request["payload"];
        let frame_action = matches!(
            action.as_str(),
            "frame_login_inspect"
                | "frame_login_save"
                | "frame_accounts"
                | "frame_fill"
                | "frame_autofill"
        );
        if frame_action
            && !context::frame_operation_context_matches(snapshot, payload, &profile, &action)
        {
            return Err("Production frame context rejected the request".into());
        }
        if matches!(action.as_str(), "login_inspect" | "login_save")
            && !context::login_offer_context_matches(snapshot, payload, &profile)
        {
            return Err("Production login context rejected the request".into());
        }
        if action == "__probe_canonical_origin" {
            let origin =
                oriel_vault::canonical_origin(payload["url"].as_str().ok_or("Missing URL")?)?;
            return Ok(json!({"ok":true,"origin":origin}));
        }
        if !frame_action
            && !matches!(
                action.as_str(),
                "status"
                    | "unlock"
                    | "lock"
                    | "list"
                    | "login_inspect"
                    | "login_save"
                    | "save"
                    | "remove"
                    | "unlock_keychain"
                    | "forget_keychain"
                    | "__probe_reopen"
            )
        {
            return Err("Operation is outside this authentication probe".into());
        }
        if action == "__probe_reopen"
            || self.current.as_ref().map(|(p, _)| p.as_str()) != Some(&profile)
        {
            self.current = None; // Drop the actual key, contents and file lock.
            let vault = Vault::open(self.root.join("profiles").join(&profile).join("vault"))?;
            self.current = Some((profile.clone(), vault));
        }
        let vault = &mut self.current.as_mut().unwrap().1;
        if action == "__probe_reopen" {
            return Ok(json!({"ok":true,"status":vault.status()}));
        }
        let payload = request.get_mut("payload").ok_or("Missing payload")?;
        if !payload.is_object() {
            return Err("Payload must be an object".into());
        }
        payload["profile_id"] = json!(profile);
        operations::run_vault(vault, &action, payload)
    }
}

fn run() -> Result<(), String> {
    let arguments: Vec<_> = env::args_os().skip(1).collect();
    if arguments.len() != 2 || arguments[0] != "--root" {
        return Err("Usage: oriel-auth-backend-probe --root <absolute temporary directory>".into());
    }
    let root = PathBuf::from(&arguments[1]);
    if !root.is_absolute() {
        return Err("The probe root must be an absolute temporary directory".into());
    }
    let mut probe = Probe {
        root,
        current: None,
    };
    let mut input = io::stdin().lock();
    let mut output = io::stdout().lock();
    loop {
        let mut line = Zeroizing::new(String::new());
        if input
            .read_line(&mut line)
            .map_err(|_| "Probe input failed")?
            == 0
        {
            break;
        }
        let mut request: Value = if line.len() <= 1024 * 1024 {
            serde_json::from_str(&line).unwrap_or(Value::Null)
        } else {
            Value::Null
        };
        let request_id = request
            .get_mut("request_id")
            .map(Value::take)
            .unwrap_or(Value::Null);
        let result = if request.is_object() {
            probe.execute(&mut request)
        } else {
            Err("Invalid JSON request".into())
        };
        erase_secrets(&mut request);
        let mut response = json!({"request_id":request_id,
            "result":result.unwrap_or_else(|error| json!({"ok":false,"error":error})),
            "status":probe.status(),"keychain_available":false});
        // Stdout is the private IPC channel. Never echo requests or credentials
        // to diagnostic logs, including parse errors and failure paths.
        let encoded =
            Zeroizing::new(serde_json::to_string(&response).map_err(|_| "Probe encoding failed")?);
        let sent = writeln!(output, "{}", encoded.as_str()).and_then(|_| output.flush());
        erase_secrets(&mut response);
        sent.map_err(|_| "Probe output failed")?;
    }
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}
