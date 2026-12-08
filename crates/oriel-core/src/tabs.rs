//! Tab lifecycle, navigation events, and pane layout within a profile.

use crate::{
    arguments::{number, optional_bool, optional_string, string},
    model::{self, Mode, Tab, Visit, MAX_TABS, NEW_TAB},
    navigation::{canonical_page_url, is_web, normalize_input},
    Core,
};
use serde_json::{Map, Value};
use std::{
    collections::HashSet,
    sync::Arc,
    time::{SystemTime, UNIX_EPOCH},
};
use uuid::Uuid;

impl Core {
    pub(super) fn new_tab(&mut self, args: &Map<String, Value>) -> Result<(bool, bool), String> {
        let requested_private = optional_bool(args, "private")?;
        let source_id = optional_string(args, "source_id")?;
        let profile = self.profile();
        if profile.tabs.len() >= MAX_TABS {
            return Err("Osiągnięto limit kart.".into());
        }
        let source = source_id
            .map(|id| {
                profile
                    .tabs
                    .iter()
                    .find(|t| t.id == id)
                    .ok_or("Źródłowa karta nie należy do aktywnego profilu.")
            })
            .transpose()?;
        let private =
            source.map(|t| t.private).unwrap_or(false) || requested_private.unwrap_or(false);
        let container = optional_string(args, "container_id")?
            .or_else(|| source.map(|tab| tab.container_id.as_str()))
            .unwrap_or(&profile.default_container)
            .to_owned();
        if Uuid::parse_str(&container).is_err() {
            return Err("Nieprawidłowy identyfikator kontenera.".into());
        }
        let url = normalize_input(
            optional_string(args, "url")?.unwrap_or(NEW_TAB),
            &profile.settings.search_engine,
        )?;
        let profile = self.profile_mut();
        let tab = Tab::new(&profile.id, &container, &profile.active_space, url, private);
        let id = tab.id.clone();
        profile.tabs.push(tab);
        profile.activate(id);
        self.route = "browser".into();
        Ok((true, !private))
    }

    pub(super) fn close_tab(&mut self, id: &str) -> Result<(bool, bool), String> {
        let profile = self.profile_mut();
        let index = profile
            .tabs
            .iter()
            .position(|t| t.id == id)
            .ok_or("Nie znaleziono karty.")?;
        let tab = profile.tabs.remove(index);
        let private = tab.private;
        if !private {
            profile.closed_tabs.push(tab);
            if profile.closed_tabs.len() > 20 {
                profile.closed_tabs.remove(0);
            }
        }
        profile.panes.retain(|pane| pane != id);
        profile.ensure_active();
        Ok((true, !private))
    }

    pub(super) fn set_mode(&mut self, mode: Mode) -> Result<(bool, bool), String> {
        let profile = self.profile_mut();
        let active = profile
            .tabs
            .iter()
            .find(|t| t.id == profile.active_id)
            .expect("active tab")
            .clone();
        let mut panes = vec![active.id.clone()];
        for id in &profile.panes {
            if !panes.contains(id)
                && profile.tabs.iter().any(|t| {
                    &t.id == id && t.space_id == profile.active_space && t.private == active.private
                })
            {
                panes.push(id.clone());
            }
        }
        for tab in &profile.tabs {
            if tab.space_id == profile.active_space
                && tab.private == active.private
                && !panes.contains(&tab.id)
            {
                panes.push(tab.id.clone());
            }
        }
        panes.truncate(mode.count());
        let missing = mode.count().saturating_sub(panes.len());
        if profile.tabs.len() + missing > MAX_TABS {
            return Err("Osiągnięto limit kart.".into());
        }
        if missing == 0 && profile.mode == mode && profile.panes == panes {
            return Ok((false, false));
        }
        for _ in 0..missing {
            let tab = Tab::new(
                &profile.id,
                &active.container_id,
                &profile.active_space,
                NEW_TAB.into(),
                active.private,
            );
            panes.push(tab.id.clone());
            profile.tabs.push(tab);
        }
        profile.mode = mode;
        profile.panes = panes;
        Ok((true, !active.private))
    }

    pub(super) fn page_update(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        let url = optional_string(args, "url")?
            .map(canonical_page_url)
            .transpose()?;
        let title = optional_string(args, "title")?;
        let loading = optional_bool(args, "loading")?;
        let visited = optional_bool(args, "visited")?.unwrap_or(false);
        // Events from already closed native views are harmless and cannot create data.
        let Some(profile_index) = self
            .data
            .profiles
            .iter()
            .position(|p| p.tabs.iter().any(|t| t.id == id))
        else {
            return Ok((false, false));
        };
        let profile = &mut self.data.profiles[profile_index];
        let index = profile
            .tabs
            .iter()
            .position(|t| t.id == id)
            .expect("known tab");
        let tab = &mut profile.tabs[index];
        let mut changed = false;
        let mut durable = false;
        if let Some(url) = url {
            if tab.url != url {
                tab.url = url;
                changed = true;
                durable = true;
            }
        }
        if let Some(title) = title {
            let title = title
                .char_indices()
                .nth(240)
                .map_or(title, |(end, _)| &title[..end]);
            if !title.is_empty() && tab.title != title {
                title.clone_into(&mut tab.title);
                changed = true;
                durable = true;
            }
        }
        if let Some(loading) = loading {
            if loading && !tab.loading {
                tab.load_epoch = tab.load_epoch.saturating_add(1);
                tab.last_visit_id = None;
            }
            changed |= tab.loading != loading;
            tab.loading = loading;
        }
        if !tab.private
            && profile.settings.record_history
            && (visited || tab.last_visit_id.is_some())
            && is_web(&tab.url)
        {
            if visited
                && !tab.loading
                && (tab.last_visit_epoch != Some(tab.load_epoch)
                    || tab.last_visit_url.as_ref() != Some(&tab.url))
            {
                let visit = Visit {
                    id: model::id(),
                    url: tab.url.clone(),
                    title: tab.title.clone(),
                    at: now_ms(),
                };
                tab.last_visit_id = Some(visit.id.clone());
                tab.last_visit_epoch = Some(tab.load_epoch);
                tab.last_visit_url = Some(tab.url.clone());
                let history = Arc::make_mut(&mut profile.history);
                history.insert(0, visit);
                history.truncate(3000);
                changed = true;
                durable = true;
            } else if let Some(index) = profile
                .history
                .iter()
                .position(|v| Some(&v.id) == tab.last_visit_id.as_ref() && v.url == tab.url)
            {
                if profile.history[index].title != tab.title {
                    Arc::make_mut(&mut profile.history)[index].title = tab.title.clone();
                    durable = true;
                    changed = true;
                }
            }
        }
        Ok((changed, durable && !tab.private))
    }

    pub(super) fn activate_tab(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        let route_changed = self.route != "browser";
        let profile = self.profile_mut();
        let tab = profile
            .tabs
            .iter()
            .find(|t| t.id == id)
            .ok_or("Nie znaleziono karty w aktywnym profilu.")?;
        let selection_changed = profile.active_id != id || profile.active_space != tab.space_id;
        let private = tab.private;
        if profile.active_space != tab.space_id {
            profile.active_space = tab.space_id.clone();
            profile.mode = Mode::Single;
            profile.panes.clear();
        }
        if selection_changed {
            profile.activate(id.to_owned());
        }
        if route_changed {
            self.route = "browser".into();
        }
        Ok((
            selection_changed || route_changed,
            selection_changed && !private,
        ))
    }

    pub(super) fn navigate_tab(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = optional_string(args, "id")?
            .unwrap_or(&self.profile().active_id)
            .to_owned();
        let input = string(args, "input")?;
        let url = normalize_input(input, &self.profile().settings.search_engine)?;
        let tab = self
            .profile_mut()
            .tabs
            .iter_mut()
            .find(|t| t.id == id)
            .ok_or("Nie znaleziono karty.")?;
        tab.url = url;
        tab.title = if tab.url == NEW_TAB {
            "Nowa karta"
        } else {
            "Ładowanie…"
        }
        .into();
        tab.navigation_seq = tab.navigation_seq.saturating_add(1);
        tab.load_epoch = tab.load_epoch.saturating_add(1);
        tab.last_visit_id = None;
        tab.loading = tab.url != NEW_TAB;
        let private = tab.private;
        self.route = "browser".into();
        Ok((true, !private))
    }

    pub(super) fn toggle_tab_flag(
        &mut self,
        action: &str,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        let tab = self
            .profile_mut()
            .tabs
            .iter_mut()
            .find(|t| t.id == id)
            .ok_or("Nie znaleziono karty.")?;
        if action == "pin" {
            tab.pinned = !tab.pinned;
        } else {
            tab.muted = !tab.muted;
        }
        Ok((true, !tab.private))
    }

    pub(super) fn zoom_tab(&mut self, args: &Map<String, Value>) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        let value = number(args, "value")?;
        if !(0.25..=5.0).contains(&value) {
            return Err("Zoom musi mieścić się między 0.25 a 5.0.".into());
        }
        let tab = self
            .profile_mut()
            .tabs
            .iter_mut()
            .find(|t| t.id == id)
            .ok_or("Nie znaleziono karty.")?;
        let changed = tab.zoom != value;
        tab.zoom = value;
        Ok((changed, changed && !tab.private))
    }

    pub(super) fn set_split_ratio(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let ratio = number(args, "value")?;
        if !(0.2..=0.8).contains(&ratio) {
            return Err("Proporcja podziału musi mieścić się między 0.2 a 0.8.".into());
        }
        let profile = self.profile_mut();
        let changed = profile.split_ratio != ratio;
        profile.split_ratio = ratio;
        Ok((changed, changed))
    }

    pub(super) fn reorder_tabs(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let ids = args
            .get("ids")
            .and_then(Value::as_array)
            .ok_or("Brak kolejności kart.")?
            .iter()
            .map(|id| id.as_str().ok_or("ID karty musi być tekstem."))
            .collect::<Result<Vec<_>, _>>()?;
        let profile = self.profile_mut();
        let positions: Vec<_> = profile
            .tabs
            .iter()
            .enumerate()
            .filter(|(_, t)| t.space_id == profile.active_space)
            .map(|(i, _)| i)
            .collect();
        let actual: HashSet<_> = positions
            .iter()
            .map(|i| profile.tabs[*i].id.as_str())
            .collect();
        let requested: HashSet<_> = ids.iter().copied().collect();
        if ids.len() != actual.len() || requested != actual {
            return Err(
                "Kolejność musi zawierać każdą kartę aktywnej przestrzeni dokładnie raz.".into(),
            );
        }
        if positions
            .iter()
            .zip(&ids)
            .all(|(&i, &id)| profile.tabs[i].id == id)
        {
            return Ok((false, false));
        }
        let reordered = ids
            .iter()
            .map(|id| {
                profile
                    .tabs
                    .iter()
                    .find(|t| t.id == *id)
                    .expect("checked IDs")
                    .clone()
            })
            .collect::<Vec<_>>();
        for (position, tab) in positions.into_iter().zip(reordered) {
            profile.tabs[position] = tab;
        }
        Ok((true, true))
    }

    pub(super) fn reopen_tab(&mut self) -> Result<(bool, bool), String> {
        let profile = self.profile_mut();
        if profile.tabs.len() >= MAX_TABS {
            return Err("Osiągnięto limit kart.".into());
        }
        if let Some(mut tab) = profile.closed_tabs.pop() {
            tab.id = model::id();
            tab.space_id = profile.active_space.clone();
            tab.navigation_seq = 1;
            tab.loading = false;
            tab.last_visit_id = None;
            tab.last_visit_url = None;
            tab.last_visit_epoch = None;
            let id = tab.id.clone();
            profile.tabs.push(tab);
            profile.activate(id);
            self.route = "browser".into();
            Ok((true, true))
        } else {
            Ok((false, false))
        }
    }
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .min(u128::from(u64::MAX)) as u64
}
