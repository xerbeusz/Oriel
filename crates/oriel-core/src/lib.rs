//! Browser state independent of Qt and of the web rendering engine.
//!
//! The UI calls `dispatch` on one thread. File encoding, atomic commits and fsync
//! run on the storage worker. Call `flush` before acknowledging application exit.
//! Existing Electron profiles are deliberately not read or modified.

mod arguments;
mod commands;
mod library;
mod model;
mod navigation;
mod profiles;
mod settings;
mod storage;
mod tabs;
mod validation;

pub use commands::PageUpdate;
use model::{Document, Mode, Profile};
pub use navigation::normalize_input;
use serde_json::{json, Map, Value};
use std::{path::PathBuf, sync::Arc};

pub struct Core {
    data: Document,
    writer: storage::Writer,
    route: String,
    notice: String,
}

impl Core {
    pub fn load(directory: PathBuf) -> Result<Self, String> {
        if !directory.is_absolute() {
            return Err("Katalog danych musi mieć ścieżkę bezwzględną.".into());
        }
        let lock = storage::acquire_lock(&directory)?;
        let (mut data, notice) = storage::load(&directory)?;
        for profile in &mut data.profiles {
            let profile = Arc::make_mut(profile);
            if !profile.settings.restore_session {
                profile.tabs.clear();
                profile.closed_tabs.clear();
                profile.panes.clear();
                profile.mode = Mode::Single;
            }
            for tab in &mut profile.tabs {
                Arc::make_mut(tab).navigation_seq = 1;
            }
            profile.ensure_active();
        }
        let writer = storage::Writer::start(directory, lock)?;
        let mut core = Self {
            data,
            writer,
            route: "browser".into(),
            notice,
        };
        core.writer.save(&core.data)?;
        Ok(core)
    }

    fn profile_index(&self) -> usize {
        self.data
            .profiles
            .iter()
            .position(|p| p.id == self.data.active_profile)
            .expect("validated active profile")
    }
    fn profile(&self) -> &Profile {
        &self.data.profiles[self.profile_index()]
    }
    fn profile_mut(&mut self) -> &mut Profile {
        let index = self.profile_index();
        Arc::make_mut(&mut self.data.profiles[index])
    }

    fn effective_notice(&self) -> String {
        match self.writer.error() {
            Some(error) => format!("Zapis wstrzymany: {error}"),
            None => self.notice.clone(),
        }
    }

    pub fn snapshot(&self) -> Value {
        self.snapshot_with_notice(&self.effective_notice())
    }

    /// Materialize a previously published state with its exact sampled notice.
    pub fn snapshot_with_notice(&self, published_notice: &str) -> Value {
        let profile = self.profile();
        let tabs = profile
            .tabs
            .iter()
            .map(|tab| {
                json!({
                    "id": tab.id,
                    "title": tab.title,
                    "url": tab.url,
                    "profile_id": tab.profile_id,
                    "container_id": tab.container_id,
                    "space_id": tab.space_id,
                    "pinned": tab.pinned,
                    "private": tab.private,
                    "loading": tab.loading,
                    "muted": tab.muted,
                    "zoom": tab.zoom,
                    "navigation_seq": tab.navigation_seq,
                })
            })
            .collect();
        let profiles = self
            .data
            .profiles
            .iter()
            .map(|profile| json!({"id": profile.id, "name": profile.name}))
            .collect();
        let history = if self.route == "history" {
            serde_json::to_value(&profile.history).unwrap_or(Value::Array(Vec::new()))
        } else {
            Value::Array(Vec::new())
        };

        Value::Object(Map::from_iter([
            ("revision".into(), json!(self.data.revision)),
            ("tabs".into(), Value::Array(tabs)),
            ("active_id".into(), json!(profile.active_id)),
            ("panes".into(), json!(profile.panes)),
            ("mode".into(), json!(profile.mode)),
            ("split_ratio".into(), json!(profile.split_ratio)),
            ("active_profile".into(), json!(self.data.active_profile)),
            ("profiles".into(), Value::Array(profiles)),
            ("active_space".into(), json!(profile.active_space)),
            ("spaces".into(), json!(profile.spaces)),
            ("route".into(), json!(self.route)),
            ("bookmarks".into(), json!(profile.bookmarks)),
            ("history".into(), history),
            ("settings".into(), json!(profile.settings)),
            ("notice".into(), Value::String(published_notice.to_owned())),
        ]))
    }

    pub fn flush(&mut self) -> Result<(), String> {
        self.writer.flush()
    }
}

#[cfg(test)]
mod tests;
