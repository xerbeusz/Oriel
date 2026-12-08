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
        let profile = self.profile();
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
            Arc::make_mut(&mut self.profile_mut().bookmarks).remove(index);
        } else {
            if profile.bookmarks.len() >= 2000 {
                return Err("Osiągnięto limit zakładek.".into());
            }
            let bookmark = Bookmark {
                id: model::id(),
                url: tab.url.clone(),
                title: tab.title.clone(),
                collection: collection.to_owned(),
            };
            Arc::make_mut(&mut self.profile_mut().bookmarks).push(Arc::new(bookmark));
        }
        Ok((true, true))
    }

    pub(super) fn remove_bookmark(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        let Some(index) = self.profile().bookmarks.iter().position(|b| b.id == id) else {
            return Ok((false, false));
        };
        Arc::make_mut(&mut self.profile_mut().bookmarks).remove(index);
        Ok((true, true))
    }

    pub(super) fn clear_history(&mut self) -> Result<(bool, bool), String> {
        let profile = self.profile();
        let changed = !profile.history.is_empty();
        if !changed && profile.tabs.iter().all(|tab| tab.last_visit_id.is_none()) {
            return Ok((false, false));
        }
        let profile = self.profile_mut();
        if changed {
            profile.history = Arc::default();
        }
        for tab in &mut profile.tabs {
            if tab.last_visit_id.is_some() {
                Arc::make_mut(tab).last_visit_id = None;
            }
        }
        Ok((changed, changed))
    }

    pub(super) fn remove_history(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        let profile = self.profile();
        let index = profile.history.iter().position(|v| v.id == id);
        if index.is_none()
            && !profile
                .tabs
                .iter()
                .any(|tab| tab.last_visit_id.as_deref() == Some(id))
        {
            return Ok((false, false));
        }
        let profile = self.profile_mut();
        if let Some(index) = index {
            Arc::make_mut(&mut profile.history).remove(index);
        }
        for tab in &mut profile.tabs {
            if tab.last_visit_id.as_deref() == Some(id) {
                Arc::make_mut(tab).last_visit_id = None;
            }
        }
        let changed = index.is_some();
        Ok((changed, changed))
    }
}
