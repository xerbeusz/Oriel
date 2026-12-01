//! Persisted document invariants, enforced before any stored state is loaded.

use crate::{
    arguments::name,
    model::{Document, Settings, MAX_TABS, SCHEMA_VERSION},
    navigation::{canonical_page_url, is_web},
    settings::patch_settings,
};
use std::collections::HashSet;
use uuid::Uuid;

pub(super) fn validate_document(data: &Document) -> Result<(), String> {
    let fail = || {
        "Plik stanu ma nieprawidłową lub nieobsługiwaną strukturę. Nie został nadpisany."
            .to_string()
    };
    if data.schema_version != SCHEMA_VERSION || data.profiles.is_empty() || data.profiles.len() > 24
    {
        return Err(fail());
    }
    let mut all_ids = HashSet::new();
    let mut valid_id = |id: &str| Uuid::parse_str(id).is_ok() && all_ids.insert(id.to_owned());
    if !data.profiles.iter().any(|p| p.id == data.active_profile) {
        return Err(fail());
    }
    for profile in &data.profiles {
        if !valid_id(&profile.id)
            || name(&profile.name).is_err()
            || Uuid::parse_str(&profile.default_container).is_err()
            || profile.spaces.is_empty()
            || profile.spaces.len() > 30
            || profile.tabs.len() > MAX_TABS
            || profile.closed_tabs.len() > 20
            || profile.bookmarks.len() > 2000
            || profile.history.len() > 3000
            || !profile.split_ratio.is_finite()
            || !(0.2..=0.8).contains(&profile.split_ratio)
        {
            return Err(fail());
        }
        let settings = serde_json::to_value(&profile.settings).map_err(|_| fail())?;
        patch_settings(&Settings::default(), settings.as_object().ok_or_else(fail)?)
            .map_err(|_| fail())?;
        for space in &profile.spaces {
            if !valid_id(&space.id) || name(&space.name).is_err() || space.profile_id != profile.id
            {
                return Err(fail());
            }
        }
        if !profile.spaces.iter().any(|s| s.id == profile.active_space) {
            return Err(fail());
        }
        for tab in profile.tabs.iter().chain(profile.closed_tabs.iter()) {
            if !valid_id(&tab.id)
                || tab.profile_id != profile.id
                || tab.private
                || Uuid::parse_str(&tab.container_id).is_err()
                || !profile.spaces.iter().any(|s| s.id == tab.space_id)
                || tab.title.chars().count() > 240
                || canonical_page_url(&tab.url).is_err()
                || !tab.zoom.is_finite()
                || !(0.25..=5.0).contains(&tab.zoom)
            {
                return Err(fail());
            }
        }
        if !profile
            .tabs
            .iter()
            .any(|t| t.id == profile.active_id && t.space_id == profile.active_space)
            || profile.panes.is_empty()
            || profile.panes.len() > profile.mode.count()
            || !profile.panes.contains(&profile.active_id)
            || profile.panes.iter().collect::<HashSet<_>>().len() != profile.panes.len()
            || profile.panes.iter().any(|id| {
                !profile
                    .tabs
                    .iter()
                    .any(|t| &t.id == id && t.space_id == profile.active_space)
            })
        {
            return Err(fail());
        }
        for bookmark in profile.bookmarks.iter() {
            if !valid_id(&bookmark.id)
                || !is_web(&bookmark.url)
                || bookmark.title.chars().count() > 240
                || bookmark.collection.chars().count() > 80
            {
                return Err(fail());
            }
        }
        for visit in profile.history.iter() {
            if !valid_id(&visit.id) || !is_web(&visit.url) || visit.title.chars().count() > 240 {
                return Err(fail());
            }
        }
    }
    Ok(())
}
