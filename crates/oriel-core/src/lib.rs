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

use model::{Document, Mode, Profile};
pub use navigation::normalize_input;
use serde_json::{json, Value};
use std::path::PathBuf;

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
            if !profile.settings.restore_session {
                profile.tabs.clear();
                profile.closed_tabs.clear();
                profile.panes.clear();
                profile.mode = Mode::Single;
            }
            for tab in &mut profile.tabs {
                tab.navigation_seq = 1;
            }
            profile.ensure_active();
        }
        let writer = storage::Writer::start(directory, lock)?;
        let core = Self {
            data,
            writer,
            route: "browser".into(),
            notice,
        };
        core.writer.save(core.data.persistent())?;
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
        &mut self.data.profiles[index]
    }

    pub fn snapshot(&self) -> Value {
        let profile = self.profile();
        let error = self.writer.error();
        let notice = match (self.notice.is_empty(), error) {
            (_, Some(error)) => format!("Zapis wstrzymany: {error}"),
            (false, None) => self.notice.clone(),
            (true, None) => String::new(),
        };
        json!({
            "revision": self.data.revision,
            "tabs": profile.tabs.iter().map(|tab| json!({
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
            })).collect::<Vec<_>>(),
            "active_id": profile.active_id,
            "panes": profile.panes,
            "mode": profile.mode,
            "split_ratio": profile.split_ratio,
            "active_profile": self.data.active_profile,
            "profiles": self.data.profiles.iter().map(|profile| json!({
                "id": profile.id,
                "name": profile.name,
            })).collect::<Vec<_>>(),
            "active_space": profile.active_space,
            "spaces": profile.spaces,
            "route": self.route,
            "bookmarks": profile.bookmarks,
            "history": if self.route == "history" {
                serde_json::to_value(&profile.history).unwrap_or(Value::Array(Vec::new()))
            } else {
                Value::Array(Vec::new())
            },
            "settings": profile.settings,
            "notice": notice,
        })
    }

    pub fn flush(&mut self) -> Result<(), String> {
        self.writer.flush()
    }
}

#[cfg(test)]
mod tests;
