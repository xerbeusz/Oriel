//! Public command routing and the single state/persistence commit boundary.

use crate::{arguments::string, model::Mode, Core};
use serde_json::{Map, Value};

impl Core {
    /// Returns the complete new snapshot, including active_id for a newly created tab.
    /// Successful changes take effect in memory. Flush is the durability barrier.
    pub fn dispatch(&mut self, action: &str, payload: Value) -> Result<Value, String> {
        self.apply_command(action, payload)?;
        Ok(self.snapshot())
    }

    /// For a caller that publishes each change from this Core, starting with
    /// its initial snapshot. None lets the caller reuse its published snapshot.
    /// Pass that snapshot's exact notice: the writer can fail between commands.
    pub fn dispatch_if_changed(
        &mut self,
        action: &str,
        payload: Value,
        published_notice: &str,
    ) -> Result<Option<Value>, String> {
        let changed = self.apply_command(action, payload)?;
        if !changed && self.effective_notice() == published_notice {
            return Ok(None);
        }
        Ok(Some(self.snapshot()))
    }

    fn apply_command(&mut self, action: &str, payload: Value) -> Result<bool, String> {
        let args = payload
            .as_object()
            .ok_or("Polecenie wymaga obiektu JSON.")?;
        let (changed, persist) = match action {
            "new_tab" => self.new_tab(args)?,
            "activate" => self.activate_tab(args)?,
            "close" => self.close_tab(string(args, "id")?)?,
            "navigate" => self.navigate_tab(args)?,
            "page_update" => self.page_update(args)?,
            "pin" | "mute" => self.toggle_tab_flag(action, args)?,
            "zoom" => self.zoom_tab(args)?,
            "set_mode" => self.set_mode(Mode::parse(string(args, "mode")?)?)?,
            "split_ratio" => self.set_split_ratio(args)?,
            "route" => self.set_route(args)?,
            "bookmark" => self.toggle_bookmark(args)?,
            "bookmark_remove" => self.remove_bookmark(args)?,
            "history_clear" => self.clear_history()?,
            "history_remove" => self.remove_history(args)?,
            "settings" => self.update_settings(args)?,
            "profile_create" => self.create_profile(args)?,
            "profile_rename" => self.rename_profile(args)?,
            "profile_select" => self.select_profile(args)?,
            "space_create" => self.create_space(args)?,
            "space_select" => self.select_space(args)?,
            "reorder_tabs" => self.reorder_tabs(args)?,
            "reopen" => self.reopen_tab()?,
            _ => return Err(format!("Nieobsługiwane polecenie: {action}")),
        };
        if changed {
            self.data.revision = self.data.revision.saturating_add(1);
        }
        if persist {
            if let Err(error) = self.writer.save(self.data.persistent()) {
                // The action itself succeeded in memory. Do not return a misleading
                // action failure after mutation; show the persistence error and let
                // flush report the failed durability barrier explicitly.
                self.notice = format!("Zmiany nie zostały zapisane: {error}");
            }
        }
        Ok(changed)
    }

    pub(super) fn set_route(&mut self, args: &Map<String, Value>) -> Result<(bool, bool), String> {
        let route = string(args, "route")?;
        if ![
            "browser",
            "bookmarks",
            "history",
            "downloads",
            "settings",
            "vault",
        ]
        .contains(&route)
        {
            return Err("Nieznany widok aplikacji.".into());
        }
        let changed = self.route != route;
        self.route = route.to_owned();
        Ok((changed, false))
    }
}
