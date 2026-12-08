//! Validate settings before committing them to the active profile.

use crate::{model::Settings, navigation::canonical_page_url, Core};
use serde_json::{Map, Value};
use std::path::Path;

impl Core {
    pub(super) fn update_settings(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let patch = args
            .get("patch")
            .and_then(Value::as_object)
            .ok_or("Brak poprawnego obiektu patch.")?;
        let settings = patch_settings(&self.profile().settings, patch)?;
        let changed = self.profile().settings != settings;
        if changed {
            self.profile_mut().settings = settings;
        }
        Ok((changed, changed))
    }
}

pub(super) fn patch_settings(
    previous: &Settings,
    patch: &Map<String, Value>,
) -> Result<Settings, String> {
    let mut next = previous.clone();
    for (key, value) in patch {
        match key.as_str() {
            "restore_session" | "sidebar_collapsed" | "record_history" | "reduce_motion" => {
                let value = value
                    .as_bool()
                    .ok_or_else(|| format!("Ustawienie {key} wymaga wartości logicznej."))?;
                match key.as_str() {
                    "restore_session" => next.restore_session = value,
                    "sidebar_collapsed" => next.sidebar_collapsed = value,
                    "record_history" => next.record_history = value,
                    _ => next.reduce_motion = value,
                }
            }
            "search_engine" => {
                let value = value.as_str().ok_or("Nieprawidłowa wyszukiwarka.")?;
                if !["duckduckgo", "google", "brave", "startpage"].contains(&value) {
                    return Err("Nieznana wyszukiwarka.".into());
                }
                next.search_engine = value.into();
            }
            "theme" => {
                let value = value.as_str().ok_or("Nieprawidłowy motyw.")?;
                if !["light", "dark", "system"].contains(&value) {
                    return Err("Nieznany motyw.".into());
                }
                next.theme = value.into();
            }
            "home_page" => {
                next.home_page =
                    canonical_page_url(value.as_str().ok_or("Nieprawidłowa strona domowa.")?)?
            }
            "download_directory" => {
                let value = value.as_str().ok_or("Nieprawidłowy katalog pobierania.")?;
                if value.len() > 4096
                    || value.contains('\0')
                    || (!value.is_empty() && !Path::new(value).is_absolute())
                {
                    return Err(
                        "Katalog pobierania musi być pusty lub wskazany bezwzględną ścieżką."
                            .into(),
                    );
                }
                next.download_directory = value.into();
            }
            _ => return Err(format!("Nieobsługiwane ustawienie: {key}")),
        }
    }
    Ok(next)
}
