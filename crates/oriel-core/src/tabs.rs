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

pub(super) struct PageEffect {
    pub profile_index: usize,
    pub tab_index: usize,
    pub metadata_changed: bool,
    pub history_changed: bool,
    pub persist: bool,
}

impl Core {
    pub(super) fn new_tab(&mut self, args: &Map<String, Value>) -> Result<(bool, bool), String> {
        let requested_private = optional_bool(args, "private")?;
        let active = optional_bool(args, "active")?.unwrap_or(true);
        let pinned = optional_bool(args, "pinned")?.unwrap_or(false);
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
        let mut tab = Tab::new(&profile.id, &container, &profile.active_space, url, private);
        tab.pinned = pinned;
        let id = tab.id.clone();
        profile.tabs.push(Arc::new(tab));
        if active {
            profile.activate(id);
            self.route = "browser".into();
        }
        Ok((true, !private))
    }

    pub(super) fn close_tab(&mut self, id: &str) -> Result<(bool, bool), String> {
        let index = self.tab_index(id)?;
        let profile = self.profile_mut();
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
        let profile = self.profile();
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
        let profile = self.profile_mut();
        for _ in 0..missing {
            let tab = Tab::new(
                &profile.id,
                &active.container_id,
                &profile.active_space,
                NEW_TAB.into(),
                active.private,
            );
            panes.push(tab.id.clone());
            profile.tabs.push(Arc::new(tab));
        }
        profile.mode = mode;
        profile.panes = panes;
        Ok((true, !active.private))
    }

    pub(super) fn page_update(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<Option<PageEffect>, String> {
        let id = string(args, "id")?;
        let url = optional_string(args, "url")?
            .map(canonical_page_url)
            .transpose()?;
        let title = optional_string(args, "title")?;
        let loading = optional_bool(args, "loading")?;
        let visited = optional_bool(args, "visited")?.unwrap_or(false);
        // Events from already closed native views are harmless and cannot create data.
        let Some((profile_index, index)) = self
            .data
            .profiles
            .iter()
            .enumerate()
            .find_map(|(p, profile)| profile.tabs.iter().position(|t| t.id == id).map(|t| (p, t)))
        else {
            return Ok(None);
        };
        let profile = &mut self.data.profiles[profile_index];
        let tab = &profile.tabs[index];
        let private = tab.private;
        let url = url.filter(|url| *url != tab.url);
        let title = title
            .map(|title| {
                title
                    .char_indices()
                    .nth(240)
                    .map_or(title, |(end, _)| &title[..end])
            })
            .filter(|title| !title.is_empty() && *title != tab.title);
        let loading = loading.filter(|value| *value != tab.loading);
        let durable_metadata = url.is_some() || title.is_some();
        let mut history_changed = false;
        let metadata_changed = durable_metadata || loading.is_some();
        if metadata_changed {
            let tab = Arc::make_mut(&mut Arc::make_mut(profile).tabs[index]);
            if let Some(url) = url {
                tab.url = url;
            }
            if let Some(title) = title {
                title.clone_into(&mut tab.title);
            }
            if let Some(loading) = loading {
                if loading {
                    tab.load_epoch = tab.load_epoch.saturating_add(1);
                    tab.last_visit_id = None;
                }
                tab.loading = loading;
            }
        }
        let tab = &profile.tabs[index];
        if !private
            && profile.settings.record_history
            && (visited || tab.last_visit_id.is_some())
            && is_web(&tab.url)
        {
            if visited
                && !tab.loading
                && (tab.last_visit_epoch != Some(tab.load_epoch)
                    || tab.last_visit_url.as_ref() != Some(&tab.url))
            {
                let profile = Arc::make_mut(profile);
                let tab = Arc::make_mut(&mut profile.tabs[index]);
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
                history.insert(0, Arc::new(visit));
                history.truncate(3000);
                history_changed = true;
            } else if let Some(index) = profile
                .history
                .iter()
                .position(|v| Some(&v.id) == tab.last_visit_id.as_ref() && v.url == tab.url)
            {
                if profile.history[index].title != tab.title {
                    let title = tab.title.clone();
                    let history = Arc::make_mut(&mut Arc::make_mut(profile).history);
                    Arc::make_mut(&mut history[index]).title = title;
                    history_changed = true;
                }
            }
        }
        Ok((metadata_changed || history_changed).then_some(PageEffect {
            profile_index,
            tab_index: index,
            metadata_changed,
            history_changed,
            persist: (durable_metadata || history_changed) && !private,
        }))
    }

    pub(super) fn activate_tab(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        let route_changed = self.route != "browser";
        let profile = self.profile();
        let index = profile
            .tabs
            .iter()
            .position(|tab| tab.id == id)
            .ok_or("Nie znaleziono karty w aktywnym profilu.")?;
        let tab = &profile.tabs[index];
        let space_changed = profile.active_space != tab.space_id;
        let selection_changed = profile.active_id != id || space_changed;
        let private = tab.private;
        if selection_changed {
            let profile = self.profile_mut();
            if space_changed {
                profile.active_space = profile.tabs[index].space_id.clone();
                profile.mode = Mode::Single;
                profile.panes.clear();
            }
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

    fn tab_index(&self, id: &str) -> Result<usize, String> {
        self.profile()
            .tabs
            .iter()
            .position(|tab| tab.id == id)
            .ok_or_else(|| "Nie znaleziono karty.".into())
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
        let index = self.tab_index(&id)?;
        let tab = Arc::make_mut(&mut self.profile_mut().tabs[index]);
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
        let index = self.tab_index(id)?;
        let tab = Arc::make_mut(&mut self.profile_mut().tabs[index]);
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
        let index = self.tab_index(id)?;
        if self.profile().tabs[index].zoom == value {
            return Ok((false, false));
        }
        let tab = Arc::make_mut(&mut self.profile_mut().tabs[index]);
        tab.zoom = value;
        Ok((true, !tab.private))
    }

    pub(super) fn set_split_ratio(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let ratio = number(args, "value")?;
        if !(0.2..=0.8).contains(&ratio) {
            return Err("Proporcja podziału musi mieścić się między 0.2 a 0.8.".into());
        }
        let changed = self.profile().split_ratio != ratio;
        if changed {
            self.profile_mut().split_ratio = ratio;
        }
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
        let profile = self.profile();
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
        let profile = self.profile_mut();
        for (position, tab) in positions.into_iter().zip(reordered) {
            profile.tabs[position] = tab;
        }
        Ok((true, true))
    }

    pub(super) fn reopen_tab(&mut self) -> Result<(bool, bool), String> {
        let profile = self.profile();
        if profile.tabs.len() >= MAX_TABS {
            return Err("Osiągnięto limit kart.".into());
        }
        if profile.closed_tabs.is_empty() {
            return Ok((false, false));
        }
        let profile = self.profile_mut();
        let mut reopened = profile.closed_tabs.pop().expect("checked closed tabs");
        let tab = Arc::make_mut(&mut reopened);
        tab.id = model::id();
        tab.space_id = profile.active_space.clone();
        tab.navigation_seq = 1;
        tab.loading = false;
        tab.last_visit_id = None;
        tab.last_visit_url = None;
        tab.last_visit_epoch = None;
        let id = tab.id.clone();
        profile.tabs.push(reopened);
        profile.activate(id);
        self.route = "browser".into();
        Ok((true, true))
    }
}

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .min(u128::from(u64::MAX)) as u64
}
