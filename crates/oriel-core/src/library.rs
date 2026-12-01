//! Bookmarks, history, and local address-bar suggestions.

use crate::{
    arguments::{optional_string, string},
    model::{self, Bookmark},
    navigation::is_web,
    Core,
};
use serde_json::{json, Map, Value};
use std::{collections::HashSet, sync::Arc};

impl Core {
    /// Local metadata only: no network request and no history in private tabs.
    pub fn suggestions(&self, query: &str) -> Value {
        let query = query.trim();
        if query.is_empty() || query.chars().count() > 1000 {
            return json!([]);
        }
        let needle = query.to_lowercase();
        let profile = self.profile();
        let private = profile
            .tabs
            .iter()
            .find(|t| t.id == profile.active_id)
            .is_some_and(|t| t.private);
        let mut results = Vec::new();
        let mut seen = HashSet::new();
        let candidates = profile
            .bookmarks
            .iter()
            .map(|b| (&b.title, &b.url))
            .chain(
                profile
                    .tabs
                    .iter()
                    .filter(|t| t.private == private)
                    .map(|t| (&t.title, &t.url)),
            )
            .chain(
                profile
                    .history
                    .iter()
                    .filter(|_| !private)
                    .map(|v| (&v.title, &v.url)),
            );
        for (title, url) in candidates {
            if !seen.contains(url.as_str())
                && (title.to_lowercase().contains(&needle) || url.to_lowercase().contains(&needle))
                && is_web(url)
                && seen.insert(url.as_str())
            {
                results.push(json!({"title":title,"url":url}));
                if results.len() == 6 {
                    break;
                }
            }
        }
        Value::Array(results)
    }

    pub(super) fn toggle_bookmark(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = optional_string(args, "id")?
            .unwrap_or(&self.profile().active_id)
            .to_owned();
        let collection = optional_string(args, "collection")?.unwrap_or("");
        if collection.chars().count() > 80 {
            return Err("Nazwa kolekcji jest zbyt długa.".into());
        }
        let profile = self.profile_mut();
        let tab = profile
            .tabs
            .iter()
            .find(|t| t.id == id)
            .ok_or("Nie znaleziono karty.")?;
        if !is_web(&tab.url) {
            return Err("Zakładka wymaga adresu HTTP lub HTTPS.".into());
        }
        // Explicitly saving a private page is an intentional user action;
        // automatic history/session recording remains prohibited.
        if let Some(index) = profile.bookmarks.iter().position(|b| b.url == tab.url) {
            Arc::make_mut(&mut profile.bookmarks).remove(index);
        } else {
            if profile.bookmarks.len() >= 2000 {
                return Err("Osiągnięto limit zakładek.".into());
            }
            Arc::make_mut(&mut profile.bookmarks).push(Bookmark {
                id: model::id(),
                url: tab.url.clone(),
                title: tab.title.clone(),
                collection: collection.to_owned(),
            });
        }
        Ok((true, true))
    }

    pub(super) fn remove_bookmark(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        let profile = self.profile_mut();
        let before = profile.bookmarks.len();
        Arc::make_mut(&mut profile.bookmarks).retain(|b| b.id != id);
        let changed = before != profile.bookmarks.len();
        Ok((changed, changed))
    }

    pub(super) fn clear_history(&mut self) -> Result<(bool, bool), String> {
        let profile = self.profile_mut();
        let changed = !profile.history.is_empty();
        Arc::make_mut(&mut profile.history).clear();
        for tab in &mut profile.tabs {
            tab.last_visit_id = None;
        }
        Ok((changed, changed))
    }

    pub(super) fn remove_history(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        let profile = self.profile_mut();
        let before = profile.history.len();
        Arc::make_mut(&mut profile.history).retain(|v| v.id != id);
        for tab in &mut profile.tabs {
            if tab.last_visit_id.as_deref() == Some(id) {
                tab.last_visit_id = None;
            }
        }
        let changed = before != profile.history.len();
        Ok((changed, changed))
    }
}
