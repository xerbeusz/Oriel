//! Vault command authorization, request lifecycle, and response delivery.

use super::{
    context::{frame_operation_context_matches, login_offer_context_matches},
    ffi,
};
use crate::services::{erase_secrets, VaultRequest, VaultWorker};
use cxx_qt::{CxxQtType, Threading};
use cxx_qt_lib::QString;
use serde_json::{json, Value};
use std::pin::Pin;
use std::{path::PathBuf, sync::atomic::Ordering};

impl ffi::BrowserBackend {
    pub(super) fn invalidate_vault(mut self: Pin<&mut Self>, profile: &str) {
        self.as_mut().rust_mut().vault_epoch = self.rust().vault_epoch.wrapping_add(1);
        if let Some(worker) = &self.rust().vault_worker {
            worker.advance_epoch(self.rust().vault_epoch);
        }
        let mut status: Value = serde_json::from_str(&self.vault_status_json().to_string())
            .unwrap_or_else(|_| json!({}));
        if status["profile_id"].as_str() != Some(profile) {
            status = json!({"exists":false});
        }
        status["profile_id"] = json!(profile);
        status["unlocked"] = json!(false);
        status["busy"] = json!(self.rust().vault_pending > 0);
        self.as_mut()
            .set_vault_status_json(QString::from(status.to_string()));
    }

    pub fn vault_command(mut self: Pin<&mut Self>, action: &QString, payload: &QString) {
        let encoded = zeroize::Zeroizing::new(payload.to_string());
        if encoded.len() > 1024 * 1024 {
            return;
        }
        let mut payload: Value = match serde_json::from_str(&encoded) {
            Ok(Value::Object(object)) => Value::Object(object),
            _ => return,
        };
        let request_id = payload
            .get("request_id")
            .and_then(Value::as_str)
            .map(str::to_owned)
            .unwrap_or_else(|| format!("internal-{}", uuid::Uuid::new_v4()));
        if request_id.len() > 128 || !*self.ready() || *self.closing() {
            return;
        }
        let action = action.to_string();
        let snapshot = self.rust().core.as_ref().unwrap().snapshot();
        let profile = snapshot["active_profile"].as_str().unwrap_or("").to_owned();
        let denied = |message: &str| json!({"ok":false,"error":message,"profile_id":profile});
        if uuid::Uuid::parse_str(&profile).is_err() {
            return;
        }
        if payload
            .get("profile_id")
            .and_then(Value::as_str)
            .is_some_and(|id| id != profile)
        {
            erase_secrets(&mut payload);
            self.as_mut().vault_result(
                QString::from(request_id),
                QString::from(denied("Profil zmienił się podczas operacji sejfu.").to_string()),
            );
            return;
        }
        if ![
            "status",
            "unlock",
            "unlock_keychain",
            "forget_keychain",
            "lock",
            "list",
            "save",
            "login_inspect",
            "login_save",
            "frame_login_inspect",
            "frame_login_save",
            "frame_accounts",
            "frame_fill",
            "frame_autofill",
            "remove",
            "reveal",
            "fill",
            "autofill",
            "import",
            "codes",
            "code_add",
            "code_remove",
            "code",
            "codes_export",
            "codes_import",
        ]
        .contains(&action.as_str())
        {
            self.as_mut().vault_result(
                QString::from(request_id),
                QString::from(denied("Nieznane polecenie sejfu.").to_string()),
            );
            return;
        }
        if action == "fill" || action == "autofill" {
            let requested_tab = payload["tab_id"].as_str().unwrap_or("");
            let tab = snapshot["tabs"].as_array().and_then(|tabs| {
                tabs.iter()
                    .find(|tab| tab["id"].as_str() == Some(requested_tab))
            });
            let valid = tab.is_some_and(|tab| {
                tab["id"] == snapshot["active_id"]
                    && (action != "autofill"
                        || (tab["private"].as_bool() == Some(false)
                            && snapshot["route"] == "browser"))
                    && tab["container_id"] == payload["container_id"]
                    && url::Url::parse(tab["url"].as_str().unwrap_or(""))
                        .ok()
                        .is_some_and(|url| {
                            url.scheme() == "https"
                                && url.origin().ascii_serialization()
                                    == payload["origin"].as_str().unwrap_or("")
                        })
            });
            if !valid {
                self.as_mut().vault_result(
                    QString::from(request_id),
                    QString::from(denied("Aktywna strona lub kontener zmieniły się.").to_string()),
                );
                return;
            }
        }
        if matches!(action.as_str(), "login_inspect" | "login_save")
            && !login_offer_context_matches(&snapshot, &payload, &profile)
        {
            erase_secrets(&mut payload);
            self.as_mut().vault_result(
                QString::from(request_id),
                QString::from(
                    denied("Aktywna karta, witryna lub kontener zmieniły się.").to_string(),
                ),
            );
            return;
        }
        if matches!(
            action.as_str(),
            "frame_login_inspect"
                | "frame_login_save"
                | "frame_accounts"
                | "frame_fill"
                | "frame_autofill"
        ) && !frame_operation_context_matches(&snapshot, &payload, &profile, &action)
        {
            erase_secrets(&mut payload);
            self.as_mut().vault_result(
                QString::from(request_id),
                QString::from(
                    denied("Aktywna karta, ramka lub kontener zmieniły się.").to_string(),
                ),
            );
            return;
        }
        payload["profile_id"] = Value::String(profile.clone());
        if action == "lock" {
            self.as_mut().invalidate_vault(&profile);
        }
        if self.rust().vault_worker.is_none() {
            match VaultWorker::start(
                PathBuf::from(self.storage_root().to_string()),
                self.qt_thread(),
                self.rust().vault_epoch,
            ) {
                Ok(worker) => self.as_mut().rust_mut().vault_worker = Some(worker),
                Err(error) => {
                    self.as_mut().vault_result(
                        QString::from(request_id),
                        QString::from(denied(&error).to_string()),
                    );
                    return;
                }
            }
        }
        let request = VaultRequest {
            request_id: request_id.clone(),
            profile: profile.clone(),
            epoch: self.rust().vault_epoch,
            action,
            payload,
        };
        if let Err(error) = self.rust().vault_worker.as_ref().unwrap().send(request) {
            self.as_mut().vault_result(
                QString::from(request_id),
                QString::from(denied(&error).to_string()),
            );
            return;
        }
        self.as_mut().rust_mut().vault_pending += 1;
        let mut status: Value = serde_json::from_str(&self.vault_status_json().to_string())
            .unwrap_or_else(|_| json!({}));
        if status["profile_id"].as_str() != Some(&profile) {
            status = json!({"profile_id":profile,"unlocked":false,"exists":false});
        }
        status["busy"] = Value::Bool(true);
        self.as_mut()
            .set_vault_status_json(QString::from(status.to_string()));
    }

    pub fn lock_sensitive_data(mut self: Pin<&mut Self>) {
        self.rust()
            .translation_cancel
            .store(true, Ordering::Release);
        if self.rust().vault_worker.is_some() && *self.ready() && !*self.closing() {
            self.as_mut()
                .vault_command(&QString::from("lock"), &QString::from("{}"));
        }
    }

    pub(crate) fn accept_vault_reply(
        mut self: Pin<&mut Self>,
        request_id: String,
        profile: String,
        epoch: u64,
        mut result: Value,
        mut status: Value,
    ) {
        if !request_id.is_empty() {
            self.as_mut().rust_mut().vault_pending = self.rust().vault_pending.saturating_sub(1);
        }
        if *self.closing() {
            erase_secrets(&mut result);
            return;
        }
        if self.rust().active_profile != profile || epoch != self.rust().vault_epoch {
            erase_secrets(&mut result);
            result = json!({"ok":false,"error":"Sejf został zablokowany lub profil zmienił się podczas operacji.","profile_id":profile});
            let mut current: Value = serde_json::from_str(&self.vault_status_json().to_string())
                .unwrap_or_else(|_| json!({"unlocked":false}));
            current["busy"] = json!(self.rust().vault_pending > 0);
            self.as_mut()
                .set_vault_status_json(QString::from(current.to_string()));
        } else {
            status["profile_id"] = Value::String(profile.clone());
            status["busy"] = Value::Bool(self.rust().vault_pending > 0);
            self.as_mut()
                .set_vault_status_json(QString::from(status.to_string()));
        }
        result["profile_id"] = Value::String(profile);
        if !request_id.is_empty() {
            self.vault_result(QString::from(request_id), QString::from(result.to_string()));
        }
    }
}
