use serde::{Deserialize, Serialize};
use std::sync::Arc;
use uuid::Uuid;

pub(crate) const NEW_TAB: &str = "oriel://newtab";
pub(crate) const SCHEMA_VERSION: u32 = 1;
pub(crate) const MAX_TABS: usize = 160;

pub(crate) fn id() -> String {
    Uuid::new_v4().to_string()
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub(crate) struct Settings {
    pub search_engine: String,
    pub restore_session: bool,
    pub sidebar_collapsed: bool,
    pub record_history: bool,
    pub reduce_motion: bool,
    pub theme: String,
    pub home_page: String,
    pub download_directory: String,
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            search_engine: "duckduckgo".into(),
            restore_session: true,
            sidebar_collapsed: false,
            record_history: true,
            reduce_motion: false,
            theme: "light".into(),
            home_page: NEW_TAB.into(),
            download_directory: String::new(),
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Tab {
    pub id: String,
    pub title: String,
    pub url: String,
    pub profile_id: String,
    pub container_id: String,
    pub space_id: String,
    pub pinned: bool,
    pub private: bool,
    pub muted: bool,
    pub zoom: f64,
    #[serde(skip)]
    pub loading: bool,
    #[serde(skip)]
    pub navigation_seq: u64,
    #[serde(skip)]
    pub load_epoch: u64,
    #[serde(skip)]
    pub last_visit_epoch: Option<u64>,
    #[serde(skip)]
    pub last_visit_id: Option<String>,
    #[serde(skip)]
    pub last_visit_url: Option<String>,
}

impl Tab {
    pub fn new(profile: &str, container: &str, space: &str, url: String, private: bool) -> Self {
        let title = if url == NEW_TAB {
            "Nowa karta"
        } else {
            "Ładowanie…"
        };
        Self {
            id: id(),
            title: title.into(),
            url,
            profile_id: profile.into(),
            container_id: container.into(),
            space_id: space.into(),
            pinned: false,
            private,
            muted: false,
            zoom: 1.0,
            loading: false,
            navigation_seq: 1,
            load_epoch: 0,
            last_visit_epoch: None,
            last_visit_id: None,
            last_visit_url: None,
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Space {
    pub id: String,
    pub name: String,
    pub profile_id: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Bookmark {
    pub id: String,
    pub url: String,
    pub title: String,
    pub collection: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Visit {
    pub id: String,
    pub url: String,
    pub title: String,
    pub at: u64,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub(crate) enum Mode {
    Single,
    Two,
    Three,
    Four,
    Grid,
}

impl Mode {
    pub fn count(self) -> usize {
        match self {
            Self::Single => 1,
            Self::Two => 2,
            Self::Three => 3,
            Self::Four | Self::Grid => 4,
        }
    }
    pub fn parse(value: &str) -> Result<Self, String> {
        match value {
            "single" => Ok(Self::Single),
            "two" => Ok(Self::Two),
            "three" => Ok(Self::Three),
            "four" => Ok(Self::Four),
            "grid" => Ok(Self::Grid),
            _ => Err("Nieznany układ paneli.".into()),
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Profile {
    pub id: String,
    pub name: String,
    pub default_container: String,
    pub settings: Settings,
    pub spaces: Vec<Space>,
    pub active_space: String,
    pub tabs: Vec<Arc<Tab>>,
    pub active_id: String,
    pub panes: Vec<String>,
    pub mode: Mode,
    pub split_ratio: f64,
    pub bookmarks: Arc<Vec<Arc<Bookmark>>>,
    pub history: Arc<Vec<Arc<Visit>>>,
    pub closed_tabs: Vec<Arc<Tab>>,
}

impl Profile {
    pub fn new(name: String) -> Self {
        let profile = id();
        let container = id();
        let space = Space {
            id: id(),
            name: "Przestrzeń osobista".into(),
            profile_id: profile.clone(),
        };
        let tab = Tab::new(&profile, &container, &space.id, NEW_TAB.into(), false);
        Self {
            id: profile,
            name,
            default_container: container,
            settings: Settings::default(),
            active_space: space.id.clone(),
            spaces: vec![space],
            active_id: tab.id.clone(),
            panes: vec![tab.id.clone()],
            tabs: vec![Arc::new(tab)],
            mode: Mode::Single,
            split_ratio: 0.5,
            bookmarks: Arc::new(Vec::new()),
            history: Arc::new(Vec::new()),
            closed_tabs: Vec::new(),
        }
    }

    pub fn ensure_active(&mut self) {
        if !self.tabs.iter().any(|t| t.space_id == self.active_space) {
            let tab = Tab::new(
                &self.id,
                &self.default_container,
                &self.active_space,
                NEW_TAB.into(),
                false,
            );
            self.tabs.push(Arc::new(tab));
        }
        if !self
            .tabs
            .iter()
            .any(|t| t.id == self.active_id && t.space_id == self.active_space)
        {
            self.active_id = self
                .tabs
                .iter()
                .find(|t| t.space_id == self.active_space)
                .expect("active space was populated")
                .id
                .clone();
        }
        self.panes.retain(|id| {
            self.tabs
                .iter()
                .any(|t| &t.id == id && t.space_id == self.active_space)
        });
        let mut seen = std::collections::HashSet::new();
        self.panes.retain(|id| seen.insert(id.clone()));
        if self.mode == Mode::Single {
            self.panes = vec![self.active_id.clone()];
        } else {
            if !self.panes.contains(&self.active_id) {
                self.panes.insert(0, self.active_id.clone());
            }
            self.panes.truncate(self.mode.count());
            if self.panes.len() < 2 {
                self.mode = Mode::Single;
                self.panes = vec![self.active_id.clone()];
            }
        }
    }

    pub fn activate(&mut self, id: String) {
        let old = std::mem::replace(&mut self.active_id, id.clone());
        if self.mode == Mode::Single {
            self.panes = vec![id];
        } else if !self.panes.contains(&id) {
            if let Some(slot) = self.panes.iter_mut().find(|slot| **slot == old) {
                *slot = id;
            } else if let Some(slot) = self.panes.first_mut() {
                *slot = id;
            } else {
                self.panes.push(id);
            }
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Document {
    pub schema_version: u32,
    pub revision: u64,
    pub active_profile: String,
    pub profiles: Vec<Arc<Profile>>,
}

impl Document {
    pub fn fresh() -> Self {
        let profile = Profile::new("Osobisty".into());
        Self {
            schema_version: SCHEMA_VERSION,
            revision: 0,
            active_profile: profile.id.clone(),
            profiles: vec![Arc::new(profile)],
        }
    }

    pub fn into_persistent_bytes(mut self) -> Result<Vec<u8>, serde_json::Error> {
        for profile in &mut self.profiles {
            let profile = Arc::make_mut(profile);
            profile
                .tabs
                .retain(|tab| !tab.private && profile.settings.restore_session);
            profile
                .closed_tabs
                .retain(|tab| !tab.private && profile.settings.restore_session);
            if !profile.settings.restore_session {
                profile.mode = Mode::Single;
                profile.panes.clear();
            }
            // Ephemeral private active IDs and pane membership must never reach disk.
            profile.ensure_active();
        }
        serde_json::to_vec(&self)
    }
}
