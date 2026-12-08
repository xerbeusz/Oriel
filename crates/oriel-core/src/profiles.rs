//! Profile and workspace selection and creation.

use crate::{
    arguments::{name, string},
    model::{self, Mode, Profile, Space, MAX_TABS},
    Core,
};
use serde_json::{Map, Value};

impl Core {
    pub(super) fn create_profile(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let name = name(string(args, "name")?)?;
        if self.data.profiles.len() >= 24 {
            return Err("Osiągnięto limit profili.".into());
        }
        let profile = Profile::new(name);
        self.data.active_profile = profile.id.clone();
        self.data.profiles.push(profile.into());
        self.route = "browser".into();
        Ok((true, true))
    }

    pub(super) fn rename_profile(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let requested = string(args, "id")?;
        if requested != self.data.active_profile {
            return Err("Można zmienić nazwę tylko aktywnego profilu.".into());
        }
        let new_name = name(string(args, "name")?)?;
        let changed = self.profile().name != new_name;
        if changed {
            self.profile_mut().name = new_name;
        }
        Ok((changed, changed))
    }

    pub(super) fn select_profile(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        if !self.data.profiles.iter().any(|p| p.id == id) {
            return Err("Nie znaleziono profilu.".into());
        }
        let selection_changed = self.data.active_profile != id;
        let route_changed = self.route != "browser";
        if selection_changed {
            id.clone_into(&mut self.data.active_profile);
        }
        if route_changed {
            "browser".clone_into(&mut self.route);
        }
        Ok((selection_changed || route_changed, selection_changed))
    }

    pub(super) fn create_space(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let name = name(string(args, "name")?)?;
        let profile = self.profile();
        if profile.spaces.len() >= 30 || profile.tabs.len() >= MAX_TABS {
            return Err("Osiągnięto limit przestrzeni lub kart.".into());
        }
        let profile = self.profile_mut();
        let space = Space {
            id: model::id(),
            name,
            profile_id: profile.id.clone(),
        };
        profile.active_space = space.id.clone();
        profile.spaces.push(space);
        profile.mode = Mode::Single;
        profile.panes.clear();
        profile.ensure_active();
        self.route = "browser".into();
        Ok((true, true))
    }

    pub(super) fn select_space(
        &mut self,
        args: &Map<String, Value>,
    ) -> Result<(bool, bool), String> {
        let id = string(args, "id")?;
        let route_changed = self.route != "browser";
        let profile = self.profile();
        if !profile.spaces.iter().any(|s| s.id == id) {
            return Err("Nie znaleziono przestrzeni w tym profilu.".into());
        }
        let selection_changed = profile.active_space != id;
        if selection_changed {
            if profile.tabs.len() >= MAX_TABS && !profile.tabs.iter().any(|tab| tab.space_id == id)
            {
                return Err("Osiągnięto limit kart.".into());
            }
            let profile = self.profile_mut();
            profile.active_space = id.to_owned();
            profile.mode = Mode::Single;
            profile.panes.clear();
            profile.ensure_active();
        }
        if route_changed {
            "browser".clone_into(&mut self.route);
        }
        Ok((selection_changed || route_changed, selection_changed))
    }
}
