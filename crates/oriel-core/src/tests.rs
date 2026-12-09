use super::{
    model::{MAX_TABS, NEW_TAB},
    normalize_input, storage, Core,
};
use serde_json::{json, Value};
use std::{fs, path::PathBuf};
use uuid::Uuid;

pub(super) struct TestDirectory(pub(super) PathBuf);
impl TestDirectory {
    pub(super) fn new() -> Self {
        Self(std::env::temp_dir().join(format!("oriel-core-test-{}", Uuid::new_v4())))
    }
    pub(super) fn core(&self) -> Core {
        Core::load(self.0.clone()).unwrap()
    }
}
impl Drop for TestDirectory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
fn active(snapshot: &Value) -> String {
    snapshot["active_id"].as_str().unwrap().into()
}
fn history(core: &Core) -> Value {
    serde_json::to_value(&core.profile().history).unwrap()
}
fn page(core: &mut Core, url: &str, title: &str) -> String {
    let state = core.dispatch("new_tab", json!({"url":url})).unwrap();
    let id = active(&state);
    core.dispatch(
        "page_update",
        json!({"id":id,"url":url,"title":title,"loading":false,"visited":true}),
    )
    .unwrap();
    id
}

#[test]
fn core_is_send_for_startup_worker_handoff() {
    fn assert_send<T: Send>() {}
    assert_send::<Core>();
}

#[test]
fn navigation_normalizes_addresses_searches_and_rejects_privileged_protocols() {
    assert_eq!(
        normalize_input("example.com/path", "duckduckgo").unwrap(),
        "https://example.com/path"
    );
    assert_eq!(
        normalize_input("localhost:3000/test", "duckduckgo").unwrap(),
        "http://localhost:3000/test"
    );
    assert_eq!(
        normalize_input("//example.com", "duckduckgo").unwrap(),
        "https://example.com/"
    );
    assert!(normalize_input("koty i śnieg", "duckduckgo")
        .unwrap()
        .contains("q=koty+i+%C5%9Bnieg"));
    for value in [
        "javascript:alert(1)",
        "data:text/html,hello",
        "file:///etc/passwd",
        "qrc:/ui/Main.qml",
        "https://name:password@example.com/",
        "https://name@example.com/",
    ] {
        assert!(
            normalize_input(value, "duckduckgo").is_err(),
            "accepted unsafe URL {value}"
        );
    }
}

#[test]
fn extension_pages_require_a_canonical_extension_id_and_never_enter_web_history() {
    let address = "chrome-extension://abcdefghijklmnopabcdefghijklmnop/settings.html";
    assert_eq!(normalize_input(address, "duckduckgo").unwrap(), address);
    for value in [
        "chrome-extension://short/settings.html",
        "chrome-extension://qrstuvwxyzabcdefabcdefghijklmnop/settings.html",
        "chrome-extension://user@abcdefghijklmnopabcdefghijklmnop/settings.html",
        "chrome-extension://abcdefghijklmnopabcdefghijklmnop:443/settings.html",
        "chrome-extension:///settings.html",
        "chrome://settings/",
    ] {
        assert!(
            normalize_input(value, "duckduckgo").is_err(),
            "accepted {value}"
        );
    }
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let id = page(&mut core, address, "Extension settings");
    assert_eq!(core.snapshot()["active_id"], id);
    assert!(history(&core).as_array().unwrap().is_empty());
    core.flush().unwrap();
    drop(core);
    assert_eq!(directory.core().snapshot()["active_id"], id);
}

#[test]
fn background_extension_tab_does_not_change_selection_or_route() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    core.dispatch("route", json!({"route":"settings"})).unwrap();
    let previous = core.snapshot();
    let result = core
        .dispatch(
            "new_tab",
            json!({
                "url":"https://example.com/", "active":false, "pinned":true
            }),
        )
        .unwrap();
    assert_eq!(result["active_id"], previous["active_id"]);
    assert_eq!(result["route"], previous["route"]);
    assert_eq!(
        result["tabs"].as_array().unwrap().last().unwrap()["pinned"],
        true
    );
    assert!(core.dispatch("new_tab", json!({"active":"false"})).is_err());
}

#[test]
fn history_records_completed_navigation_once_and_updates_title_without_new_visit() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let id = page(&mut core, "https://example.com/", "First title");
    for _ in 0..3 {
        core.dispatch(
            "page_update",
            json!({"id":id,"visited":true,"loading":false}),
        )
        .unwrap();
    }
    core.dispatch("page_update", json!({"id":id,"title":"Final title"}))
        .unwrap();
    assert_eq!(history(&core).as_array().unwrap().len(), 1);
    assert_eq!(history(&core)[0]["title"], "Final title");
    core.dispatch("page_update", json!({"id":id,"loading":true}))
        .unwrap();
    core.dispatch(
        "page_update",
        json!({"id":id,"loading":false,"visited":true}),
    )
    .unwrap();
    assert_eq!(history(&core).as_array().unwrap().len(), 2);
}

#[test]
fn deletion_is_durable_in_both_copies_and_late_title_does_not_resurrect_history() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let id = page(&mut core, "https://example.com/erase-me", "Erase me");
    core.flush().unwrap();
    core.dispatch("history_clear", json!({})).unwrap();
    core.dispatch(
        "page_update",
        json!({"id":id,"title":"Late title","visited":true}),
    )
    .unwrap();
    core.flush().unwrap();
    for name in [storage::STATE_FILE, storage::BACKUP_FILE] {
        let data: Value =
            serde_json::from_slice(&fs::read(directory.0.join(name)).unwrap()).unwrap();
        assert_eq!(data["profiles"][0]["history"], json!([]));
    }
    drop(core);
    assert!(history(&directory.core()).as_array().unwrap().is_empty());
}

#[test]
fn private_pages_and_popup_children_never_enter_history_session_or_reopen_stack() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let public = active(&core.snapshot());
    let private = active(
        &core
            .dispatch(
                "new_tab",
                json!({"url":"https://private.example/secret", "private":true}),
            )
            .unwrap(),
    );
    core.dispatch(
        "page_update",
        json!({"id":private,"title":"PRIVATE SECRET","loading":false,"visited":true}),
    )
    .unwrap();
    let child = active(
        &core
            .dispatch(
                "new_tab",
                json!({"source_id":private,"private":false,"url":"https://private.example/child"}),
            )
            .unwrap(),
    );
    assert_eq!(
        core.snapshot()["tabs"]
            .as_array()
            .unwrap()
            .iter()
            .find(|t| t["id"] == child)
            .unwrap()["private"],
        true
    );
    core.dispatch("set_mode", json!({"mode":"grid"})).unwrap();
    core.dispatch("settings", json!({"patch":{"sidebar_collapsed":true}}))
        .unwrap();
    core.flush().unwrap();
    for name in [storage::STATE_FILE, storage::BACKUP_FILE] {
        let bytes = fs::read_to_string(directory.0.join(name)).unwrap();
        assert!(!bytes.contains("private.example") && !bytes.contains("PRIVATE SECRET"));
        let data: Value = serde_json::from_str(&bytes).unwrap();
        assert_eq!(data["profiles"][0]["active_id"], public);
        assert_eq!(data["profiles"][0]["history"], json!([]));
    }
    core.dispatch("close", json!({"id":private})).unwrap();
    core.dispatch("close", json!({"id":child})).unwrap();
    let before = core.snapshot()["tabs"].as_array().unwrap().len();
    core.dispatch("reopen", json!({})).unwrap();
    assert_eq!(core.snapshot()["tabs"].as_array().unwrap().len(), before);
    drop(core);
    assert!(directory.core().snapshot()["tabs"]
        .as_array()
        .unwrap()
        .iter()
        .all(|tab| tab["private"] == false));
}

#[test]
fn profile_isolation_rejects_cross_profile_commands_and_inherits_popup_container() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let first_profile = core.snapshot()["active_profile"]
        .as_str()
        .unwrap()
        .to_owned();
    let first_tab = page(&mut core, "https://one.example/", "One");
    core.dispatch("bookmark", json!({})).unwrap();
    let container = Uuid::new_v4().to_string();
    let container_tab = active(
        &core
            .dispatch("new_tab", json!({"container_id":container}))
            .unwrap(),
    );
    let child = active(
        &core
            .dispatch("new_tab", json!({"source_id":container_tab}))
            .unwrap(),
    );
    assert_eq!(
        core.snapshot()["tabs"]
            .as_array()
            .unwrap()
            .iter()
            .find(|t| t["id"] == child)
            .unwrap()["container_id"],
        container
    );
    core.dispatch("profile_create", json!({"name":"Work"}))
        .unwrap();
    assert_eq!(history(&core), json!([]));
    assert_eq!(core.snapshot()["bookmarks"], json!([]));
    assert!(core.dispatch("activate", json!({"id":first_tab})).is_err());
    assert!(core
        .dispatch("new_tab", json!({"source_id":first_tab}))
        .is_err());
    assert!(core.dispatch("close", json!({"id":first_tab})).is_err());
    core.dispatch("profile_select", json!({"id":first_profile}))
        .unwrap();
    assert_eq!(history(&core).as_array().unwrap().len(), 1);
    assert_eq!(core.snapshot()["bookmarks"].as_array().unwrap().len(), 1);
}

#[test]
fn snapshot_projects_active_profile_tabs_and_profile_summaries() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let personal = core.snapshot();
    let work = core
        .dispatch("profile_create", json!({"name":"Work"}))
        .unwrap();
    let private = core.dispatch("new_tab", json!({"private":true})).unwrap();
    let snapshot = core
        .dispatch("navigate", json!({"input":"https://example.com/"}))
        .unwrap();

    assert_eq!(
        snapshot["profiles"],
        json!([
            {"id": personal["active_profile"], "name": "Osobisty"},
            {"id": work["active_profile"], "name": "Work"},
        ])
    );
    assert_eq!(
        snapshot["tabs"],
        json!([
            work["tabs"][0],
            {
                "id": private["active_id"],
                "title": "Ładowanie…",
                "url": "https://example.com/",
                "profile_id": work["active_profile"],
                "container_id": work["tabs"][0]["container_id"],
                "space_id": work["active_space"],
                "pinned": false,
                "private": true,
                "loading": true,
                "muted": false,
                "zoom": 1.0,
                "navigation_seq": 2,
            },
        ])
    );
}

#[test]
fn tab_close_reopen_and_last_tab_keep_a_valid_active_view() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let original = active(&core.snapshot());
    core.dispatch("close", json!({"id":original})).unwrap();
    assert_ne!(active(&core.snapshot()), original);
    assert_eq!(core.snapshot()["tabs"].as_array().unwrap().len(), 1);
    core.dispatch("reopen", json!({})).unwrap();
    assert_eq!(core.snapshot()["tabs"].as_array().unwrap().len(), 2);
    core.flush().unwrap();
    drop(core);
    assert_eq!(
        directory.core().snapshot()["tabs"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
}

#[test]
fn layouts_and_space_switches_never_refer_to_missing_or_other_space_tabs() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    for mode in ["two", "three", "four", "grid", "single"] {
        let state = core.dispatch("set_mode", json!({"mode":mode})).unwrap();
        let expected = match mode {
            "single" => 1,
            "two" => 2,
            "three" => 3,
            _ => 4,
        };
        assert_eq!(state["panes"].as_array().unwrap().len(), expected);
        assert!(state["panes"]
            .as_array()
            .unwrap()
            .contains(&state["active_id"]));
    }
    core.dispatch("space_create", json!({"name":"Reading"}))
        .unwrap();
    let state = core.snapshot();
    let space = &state["active_space"];
    assert!(state["panes"]
        .as_array()
        .unwrap()
        .iter()
        .all(|id| state["tabs"]
            .as_array()
            .unwrap()
            .iter()
            .any(|t| &t["id"] == id && &t["space_id"] == space)));
    let before = core.snapshot();
    assert!(core.dispatch("split_ratio", json!({"value":0.99})).is_err());
    assert_eq!(before, core.snapshot());
}

#[test]
fn space_selection_respects_the_tab_limit_across_restarts() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let first_space = core.snapshot()["active_space"].clone();
    let second = core
        .dispatch("space_create", json!({"name":"Reading"}))
        .unwrap();
    let second_space = &second["active_space"];
    let private_url = "https://private.example/empty-space";
    let private_id = active(
        &core
            .dispatch("new_tab", json!({"url":private_url,"private":true}))
            .unwrap(),
    );
    core.dispatch("close", json!({"id":second["active_id"]}))
        .unwrap();
    core.dispatch("space_select", json!({"id":first_space}))
        .unwrap();
    core.flush().unwrap();
    for name in [storage::STATE_FILE, storage::BACKUP_FILE] {
        let bytes = fs::read_to_string(directory.0.join(name)).unwrap();
        assert!(!bytes.contains(private_url));
        assert!(!bytes.contains(&private_id));
    }
    drop(core);

    let mut core = directory.core();
    let restored = core.snapshot();
    assert_eq!(restored["spaces"], second["spaces"]);
    assert_eq!(restored["active_space"], first_space);
    assert_eq!(restored["tabs"].as_array().unwrap().len(), 1);
    for _ in 1..MAX_TABS {
        core.dispatch("new_tab", json!({})).unwrap();
    }
    let expected = core.dispatch("set_mode", json!({"mode":"two"})).unwrap();
    let before = core.dispatch("route", json!({"route":"settings"})).unwrap();
    assert_eq!(before["tabs"].as_array().unwrap().len(), MAX_TABS);
    assert_eq!(
        core.dispatch("space_select", json!({"id":second_space}))
            .unwrap_err(),
        "Osiągnięto limit kart."
    );
    assert_eq!(core.snapshot(), before);
    core.flush().unwrap();
    drop(core);

    let mut core = directory.core();
    assert_eq!(core.snapshot(), expected);

    core.dispatch("close", json!({"id":expected["active_id"]}))
        .unwrap();
    let selected = core
        .dispatch("space_select", json!({"id":second_space}))
        .unwrap();
    assert_eq!(&selected["active_space"], second_space);
    let tabs = selected["tabs"].as_array().unwrap();
    assert_eq!(tabs.len(), MAX_TABS);
    let new_tab = tabs
        .iter()
        .find(|tab| tab["id"] == selected["active_id"])
        .unwrap();
    assert_eq!(&new_tab["space_id"], second_space);
    assert_eq!(new_tab["url"], NEW_TAB);
    assert_eq!(new_tab["private"], false);

    let selected = core
        .dispatch("space_select", json!({"id":first_space}))
        .unwrap();
    assert_eq!(selected["active_space"], first_space);
    assert_eq!(selected["tabs"].as_array().unwrap().len(), MAX_TABS);
    core.flush().unwrap();
    drop(core);
    assert_eq!(directory.core().snapshot(), selected);
}

#[test]
fn reorder_is_exact_and_does_not_change_other_spaces() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let first_space = core.snapshot()["active_space"].clone();
    core.dispatch("new_tab", json!({})).unwrap();
    let old = core.snapshot()["tabs"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["id"].clone())
        .collect::<Vec<_>>();
    let mut reversed = old.clone();
    reversed.reverse();
    core.dispatch("reorder_tabs", json!({"ids":reversed}))
        .unwrap();
    assert_eq!(core.snapshot()["tabs"][0]["id"], old[1]);
    let before = core.snapshot();
    assert_eq!(
        core.dispatch_if_changed("reorder_tabs", json!({"ids":reversed}), "")
            .unwrap(),
        None
    );
    assert!(core
        .dispatch("reorder_tabs", json!({"ids":[old[0],old[0]]}))
        .is_err());
    assert_eq!(before, core.snapshot());
    core.dispatch("space_create", json!({"name":"Other"}))
        .unwrap();
    assert!(core.dispatch("reorder_tabs", json!({"ids":old})).is_err());
    core.dispatch("space_select", json!({"id":first_space}))
        .unwrap();
    assert_eq!(core.snapshot()["tabs"][0]["id"], old[1]);
}

#[test]
fn disabled_restore_keeps_bookmarks_but_discards_old_tabs() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    page(&mut core, "https://example.com/keep-bookmark", "Bookmark");
    core.dispatch("bookmark", json!({})).unwrap();
    core.dispatch("settings", json!({"patch":{"restore_session":false}}))
        .unwrap();
    core.flush().unwrap();
    drop(core);
    let restored = directory.core();
    assert_eq!(restored.snapshot()["tabs"].as_array().unwrap().len(), 1);
    assert_eq!(restored.snapshot()["tabs"][0]["url"], NEW_TAB);
    assert_eq!(
        restored.snapshot()["bookmarks"].as_array().unwrap().len(),
        1
    );
}

#[test]
fn single_writer_lock_is_released_on_close() {
    let directory = TestDirectory::new();
    let core = directory.core();
    assert!(Core::load(directory.0.clone()).is_err());
    drop(core);
    let _next = directory.core();
}

#[test]
fn external_file_change_blocks_writes_and_flush_reports_failure() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    core.flush().unwrap();
    let external = b"external content must not be overwritten";
    fs::write(directory.0.join(storage::STATE_FILE), external).unwrap();
    let _ = core.dispatch("new_tab", json!({}));
    assert!(core.flush().is_err());
    assert_eq!(
        fs::read(directory.0.join(storage::STATE_FILE)).unwrap(),
        external
    );
    assert!(core.snapshot()["notice"]
        .as_str()
        .unwrap()
        .contains("Zapis wstrzymany"));
}

#[test]
fn unchanged_command_publishes_async_writer_notice_once() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    core.flush().unwrap();
    let published = core.snapshot();
    fs::write(directory.0.join(storage::STATE_FILE), b"external edit").unwrap();
    core.writer.save(&core.data).unwrap();
    assert!(core.flush().is_err());
    let route = json!({"route":"browser"});
    let failed = core
        .dispatch_if_changed(
            "route",
            route.clone(),
            published["notice"].as_str().unwrap(),
        )
        .unwrap()
        .unwrap();
    assert_eq!(failed["revision"], published["revision"]);
    let notice = failed["notice"].as_str().unwrap();
    assert!(notice.contains("Zapis wstrzymany"));
    assert_eq!(
        core.dispatch_if_changed("route", route, notice).unwrap(),
        None
    );
}

#[test]
fn corrupted_state_is_preserved_and_valid_backup_can_recover() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    page(&mut core, "https://recovery.example/", "Recovery");
    core.flush().unwrap();
    drop(core);
    fs::write(directory.0.join(storage::STATE_FILE), b"damaged main").unwrap();
    let mut restored = directory.core();
    let published = restored.snapshot();
    let notice = published["notice"].as_str().unwrap();
    assert!(notice.contains("Przywrócono"));
    assert_eq!(
        restored
            .dispatch_if_changed("route", json!({"route":"browser"}), notice)
            .unwrap(),
        None
    );
    assert_eq!(history(&restored)[0]["url"], "https://recovery.example/");
    restored.flush().unwrap();
    drop(restored);
    assert!(fs::read_dir(&directory.0).unwrap().any(|entry| entry
        .unwrap()
        .file_name()
        .to_string_lossy()
        .starts_with("state-damaged-")));
    fs::write(directory.0.join(storage::STATE_FILE), b"damaged main again").unwrap();
    fs::write(directory.0.join(storage::BACKUP_FILE), b"damaged backup").unwrap();
    assert!(Core::load(directory.0.clone()).is_err());
    assert_eq!(
        fs::read(directory.0.join(storage::STATE_FILE)).unwrap(),
        b"damaged main again"
    );
    assert_eq!(
        fs::read(directory.0.join(storage::BACKUP_FILE)).unwrap(),
        b"damaged backup"
    );
}

#[test]
fn newest_recovery_revision_wins_after_interrupted_two_copy_commit() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    page(&mut core, "https://deleted.example/", "Delete");
    core.flush().unwrap();
    let older = fs::read(directory.0.join(storage::STATE_FILE)).unwrap();
    core.dispatch("history_clear", json!({})).unwrap();
    core.flush().unwrap();
    drop(core);
    fs::write(directory.0.join(storage::STATE_FILE), older).unwrap();
    assert_eq!(history(&directory.core()), json!([]));
}

#[test]
fn history_payload_is_only_included_for_the_history_route() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    page(&mut core, "https://example.com/", "Example");
    assert_eq!(core.snapshot()["history"], json!([]));
    assert_eq!(
        core.dispatch("route", json!({"route":"history"})).unwrap()["history"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        core.dispatch("route", json!({"route":"browser"})).unwrap()["history"],
        json!([])
    );
}

#[test]
fn suggestions_are_local_deduplicated_bounded_and_private_history_is_hidden() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let bookmarked = page(&mut core, "https://example.com/cats", "Christmas cats");
    core.dispatch("bookmark", json!({"id":bookmarked})).unwrap();
    assert_eq!(core.suggestions("CATS").as_array().unwrap().len(), 1);
    let history_only = page(&mut core, "https://history.example/secret", "History only");
    core.dispatch("close", json!({"id":history_only})).unwrap();
    assert_eq!(
        core.suggestions("History only").as_array().unwrap().len(),
        1
    );
    core.dispatch("new_tab", json!({"private":true})).unwrap();
    assert_eq!(core.suggestions("History only"), json!([]));
    assert_eq!(core.suggestions("cats").as_array().unwrap().len(), 1);
    assert_eq!(core.suggestions(&"x".repeat(1001)), json!([]));
    assert_eq!(core.suggestions(" "), json!([]));
}

#[test]
fn rename_profile_preserves_identity_and_data() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let before = core.snapshot();
    let id = before["active_profile"].as_str().unwrap().to_owned();
    assert!(core
        .dispatch(
            "profile_rename",
            json!({"id":"different-profile","name":"Other"})
        )
        .is_err());
    assert!(core
        .dispatch("profile_rename", json!({"id":id,"name":"   "}))
        .is_err());
    let after = core
        .dispatch("profile_rename", json!({"id":id,"name":"Moja przestrzeń"}))
        .unwrap();
    assert_eq!(after["active_profile"], before["active_profile"]);
    for key in [
        "tabs",
        "active_id",
        "spaces",
        "panes",
        "bookmarks",
        "settings",
    ] {
        assert_eq!(before[key], after[key], "changed {key}");
    }
    assert_eq!(
        after["profiles"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["id"] == id)
            .unwrap()["name"],
        "Moja przestrzeń"
    );
    core.flush().unwrap();
    drop(core);
    let reopened = directory.core().snapshot();
    assert_eq!(reopened["active_profile"], id);
    assert_eq!(
        reopened["profiles"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["id"] == id)
            .unwrap()["name"],
        "Moja przestrzeń"
    );
}

#[test]
fn change_aware_dispatch_skips_repeated_metadata_but_publishes_navigation() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let opened = core
        .dispatch_if_changed("new_tab", json!({}), "")
        .unwrap()
        .unwrap();
    let id = active(&opened);
    assert_eq!(opened["tabs"][1]["id"], id);
    let metadata = json!({"id": id, "title": "Changed title", "loading": false});
    let updated = core
        .dispatch_if_changed("page_update", metadata.clone(), "")
        .unwrap()
        .unwrap();
    assert_eq!(updated["tabs"][1]["title"], "Changed title");
    assert_eq!(
        core.dispatch_if_changed("page_update", metadata.clone(), "")
            .unwrap(),
        None
    );
    assert_eq!(core.dispatch("page_update", metadata).unwrap(), updated);
    assert!(core
        .dispatch_if_changed("activate", json!({"id":"missing"}), "")
        .is_err());
    assert_eq!(core.snapshot(), updated);

    let navigation = json!({"id":id, "input":"https://example.com/"});
    let first = core
        .dispatch_if_changed("navigate", navigation.clone(), "")
        .unwrap()
        .unwrap();
    let second = core
        .dispatch_if_changed("navigate", navigation, "")
        .unwrap()
        .unwrap();
    assert_eq!(
        second["tabs"][1]["navigation_seq"].as_u64().unwrap(),
        first["tabs"][1]["navigation_seq"].as_u64().unwrap() + 1
    );
}

#[test]
fn page_update_truncates_titles_at_240_unicode_scalars() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let id = active(&core.snapshot());
    let prefix = format!(" {}e\u{301}", "ą".repeat(237));
    let updated = core
        .dispatch_if_changed("page_update", json!({"id":id,"title":prefix}), "")
        .unwrap()
        .unwrap();
    assert_eq!(updated["tabs"][0]["title"], prefix);

    for equivalent in [String::new(), prefix.clone(), format!("{prefix}ignored")] {
        assert_eq!(
            core.dispatch_if_changed("page_update", json!({"id":id,"title":equivalent}), "")
                .unwrap(),
            None
        );
    }
    assert_eq!(core.snapshot(), updated);

    let replacement = format!("{}🙂 ", "猫".repeat(238));
    let changed = core
        .dispatch_if_changed(
            "page_update",
            json!({"id":id,"title":format!("{replacement}ignored")}),
            "",
        )
        .unwrap()
        .unwrap();
    assert_eq!(changed["tabs"][0]["title"], replacement);
    assert_eq!(
        changed["revision"].as_u64().unwrap(),
        updated["revision"].as_u64().unwrap() + 1
    );
}

#[test]
fn page_update_with_an_unchanged_title_still_validates_and_records_navigation() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let original = core.snapshot();
    let id = active(&original);
    let title = &original["tabs"][0]["title"];
    let invalid = json!({"id":id,"title":title,"url":"https://","loading":0});
    assert_eq!(
        core.dispatch_if_changed("page_update", invalid.clone(), "")
            .unwrap_err(),
        "Nieprawidłowy adres strony."
    );
    assert_eq!(core.snapshot(), original);

    let loading = core
        .dispatch_if_changed(
            "page_update",
            json!({"id":id,"title":title,"url":"https://example.com","loading":true}),
            "",
        )
        .unwrap()
        .unwrap();
    assert_eq!(loading["tabs"][0]["loading"], true);
    assert_eq!(loading["tabs"][0]["url"], "https://example.com/");
    assert_eq!(history(&core), json!([]));

    let complete = core
        .dispatch_if_changed(
            "page_update",
            json!({"id":id,"title":title,"loading":false,"visited":true}),
            "",
        )
        .unwrap()
        .unwrap();
    assert_eq!(complete["tabs"][0]["loading"], false);
    let visits = history(&core);
    assert_eq!(visits.as_array().unwrap().len(), 1);
    assert_eq!(visits[0]["title"], *title);
    assert_eq!(visits[0]["url"], "https://example.com/");

    let closed = core.dispatch("close", json!({"id":id})).unwrap();
    assert_eq!(
        core.dispatch_if_changed("page_update", invalid, "")
            .unwrap_err(),
        "Nieprawidłowy adres strony."
    );
    assert_eq!(
        core.dispatch_if_changed(
            "page_update",
            json!({"id":id,"title":title,"visited":true}),
            "",
        )
        .unwrap(),
        None
    );
    assert_eq!(history(&core), visits);
    assert_eq!(core.snapshot(), closed);
}

#[test]
fn reselecting_current_profile_space_or_tab_publishes_only_a_route_change() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let start = core.snapshot();
    for (action, field) in [
        ("profile_select", "active_profile"),
        ("space_select", "active_space"),
        ("activate", "active_id"),
    ] {
        let routed = core
            .dispatch_if_changed("route", json!({"route":"history"}), "")
            .unwrap()
            .unwrap();
        assert_eq!(routed["route"], "history");
        let selection = json!({"id":start[field]});
        let selected = core
            .dispatch_if_changed(action, selection.clone(), "")
            .unwrap()
            .unwrap();
        assert_eq!(selected["route"], "browser");
        assert_eq!(
            selected["revision"].as_u64().unwrap(),
            routed["revision"].as_u64().unwrap() + 1
        );
        assert_eq!(
            core.dispatch_if_changed(action, selection, "").unwrap(),
            None
        );
        assert_eq!(core.snapshot(), selected);
    }
    core.flush().unwrap();
    drop(core);
    assert_eq!(directory.core().snapshot(), start);
}

#[test]
fn repeated_split_mode_publishes_when_the_active_pane_moves_to_first() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let mode = json!({"mode":"two"});
    let split = core
        .dispatch_if_changed("set_mode", mode.clone(), "")
        .unwrap()
        .unwrap();
    let first = &split["panes"][0];
    let second = &split["panes"][1];
    let activated = core
        .dispatch_if_changed("activate", json!({"id":second}), "")
        .unwrap()
        .unwrap();
    assert_eq!(activated["panes"], split["panes"]);
    let reordered = core
        .dispatch_if_changed("set_mode", mode.clone(), "")
        .unwrap()
        .unwrap();
    assert_eq!(reordered["panes"], json!([second, first]));
    assert_eq!(
        core.dispatch_if_changed("set_mode", mode, "").unwrap(),
        None
    );
    assert_eq!(core.snapshot(), reordered);
}

#[test]
fn dispatch_preserves_revision_noop_and_durability_contract() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let before = core.snapshot();
    let revision = before["revision"].as_u64().unwrap();
    assert_eq!(
        core.dispatch(
            "settings",
            json!({"patch":{"theme":before["settings"]["theme"]}})
        )
        .unwrap(),
        before
    );
    assert!(core.dispatch("unknown_command", json!({})).is_err());
    assert!(core
        .dispatch("settings", json!({"patch":{"theme":"invalid"}}))
        .is_err());
    assert!(core.dispatch("route", json!({"route":"invalid"})).is_err());
    assert_eq!(core.snapshot(), before);

    let routed = core.dispatch("route", json!({"route":"settings"})).unwrap();
    assert_eq!(routed["revision"].as_u64(), Some(revision + 1));
    assert_eq!(
        core.dispatch("route", json!({"route":"settings"})).unwrap(),
        routed
    );
    let updated = core
        .dispatch("settings", json!({"patch":{"theme":"dark"}}))
        .unwrap();
    assert_eq!(updated["revision"].as_u64(), Some(revision + 2));
    assert_eq!(updated["settings"]["theme"], "dark");
    core.flush().unwrap();
    let persisted: Value =
        serde_json::from_slice(&fs::read(directory.0.join(storage::STATE_FILE)).unwrap()).unwrap();
    assert_eq!(persisted["profiles"][0]["settings"]["theme"], "dark");
    assert_eq!(persisted["revision"].as_u64(), Some(revision + 2));
}

fn matching_state(directory: &TestDirectory) -> Value {
    let main = fs::read(directory.0.join(storage::STATE_FILE)).unwrap();
    let backup = fs::read(directory.0.join(storage::BACKUP_FILE)).unwrap();
    assert_eq!(main, backup);
    serde_json::from_slice(&main).unwrap()
}

#[test]
fn durable_version_excludes_later_transient_changes_and_projects_private_panes() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    core.flush().unwrap();
    let normal = core.profile().active_id.clone();
    for title in ["durable A", "durable B"] {
        core.dispatch("page_update", json!({"id":normal,"title":title}))
            .unwrap();
    }
    let b_revision = core.data.revision;
    core.dispatch("page_update", json!({"id":normal,"loading":true}))
        .unwrap();
    let private = active(
        &core
            .dispatch(
                "new_tab",
                json!({"private":true,"url":"https://private.example/cut"}),
            )
            .unwrap(),
    );
    core.dispatch(
        "page_update",
        json!({"id":private,"title":"private-cut-title","visited":true}),
    )
    .unwrap();
    let split = core.dispatch("set_mode", json!({"mode":"two"})).unwrap();
    core.dispatch("route", json!({"route":"history"})).unwrap();
    assert!(core.data.revision > b_revision);
    core.flush().unwrap();

    let check = |revision: u64| {
        let data = matching_state(&directory);
        assert_eq!(data["revision"], revision);
        let profile = &data["profiles"][0];
        assert_eq!(profile["active_id"], normal);
        assert_eq!(profile["panes"], json!([normal]));
        assert_eq!(profile["mode"], "single");
        assert_eq!(profile["tabs"].as_array().unwrap().len(), 1);
        assert_eq!(profile["tabs"][0]["title"], "durable B");
        assert_eq!(profile["history"], json!([]));
        let content = data.to_string();
        for marker in [
            "private.example",
            "private-cut-title",
            "loading",
            "navigation_seq",
            "load_epoch",
            "last_visit",
        ] {
            assert!(!content.contains(marker), "unexpected {marker}");
        }
        for pane in split["panes"].as_array().unwrap() {
            assert!(!content.contains(pane.as_str().unwrap()));
        }
    };
    check(b_revision);
    core.dispatch("split_ratio", json!({"value":0.6})).unwrap();
    core.flush().unwrap();
    check(core.data.revision);
    assert_eq!(
        matching_state(&directory)["profiles"][0]["split_ratio"],
        0.6
    );
}

#[test]
fn inactive_profile_events_and_history_deletions_survive_restart() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let personal = core.data.active_profile.clone();
    let normal = active(
        &core
            .dispatch("new_tab", json!({"url":"https://one.example/"}))
            .unwrap(),
    );
    let work = core
        .dispatch("profile_create", json!({"name":"Work"}))
        .unwrap();
    let work_id = work["active_profile"].clone();
    core.dispatch(
        "page_update",
        json!({"id":normal,"title":"Original","visited":true}),
    )
    .unwrap();
    core.dispatch("page_update", json!({"id":normal,"title":"Corrected"}))
        .unwrap();
    let work_tab = page(&mut core, "https://work.example/", "Work visit");
    core.dispatch("close", json!({"id":work_tab})).unwrap();
    let reopened = active(&core.dispatch("reopen", json!({})).unwrap());
    assert_ne!(work_tab, reopened);
    core.flush().unwrap();
    let data = matching_state(&directory);
    let history = &data["profiles"][0]["history"];
    assert_eq!(history.as_array().unwrap().len(), 1);
    assert_eq!(history[0]["title"], "Corrected");
    assert_eq!(data["profiles"][1]["history"][0]["title"], "Work visit");
    assert_eq!(data["profiles"][1]["active_id"], reopened);
    assert_eq!(data["profiles"][1]["closed_tabs"], json!([]));
    core.dispatch("history_clear", json!({})).unwrap();
    core.dispatch("profile_select", json!({"id":personal}))
        .unwrap();
    core.dispatch("history_remove", json!({"id":history[0]["id"]}))
        .unwrap();
    core.dispatch(
        "page_update",
        json!({"id":normal,"title":"After removal","visited":true}),
    )
    .unwrap();
    core.dispatch("profile_select", json!({"id":work_id}))
        .unwrap();
    core.flush().unwrap();
    let data = matching_state(&directory);
    for profile in data["profiles"].as_array().unwrap() {
        assert_eq!(profile["history"], json!([]));
    }
    drop(core);
    let restored = directory.core();
    assert_eq!(restored.profile().active_id, reopened);
    assert_eq!(
        restored
            .profile()
            .tabs
            .iter()
            .find(|t| t.id == reopened)
            .unwrap()
            .url,
        "https://work.example/"
    );
    assert!(restored.data.profiles.iter().all(|p| p.history.is_empty()));
}

#[test]
fn private_only_space_and_disabled_restore_repair_both_copies_and_keep_explicit_bookmark() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    page(&mut core, "https://public.example/", "Public visit");
    let space = core
        .dispatch("space_create", json!({"name":"Other"}))
        .unwrap();
    let private_url = "https://intentional.example/saved";
    let private = active(
        &core
            .dispatch("new_tab", json!({"private":true,"url":private_url}))
            .unwrap(),
    );
    core.dispatch(
        "page_update",
        json!({"id":private,"title":"Deliberate bookmark","visited":true}),
    )
    .unwrap();
    core.dispatch("close", json!({"id":space["active_id"]}))
        .unwrap();
    core.dispatch("bookmark", json!({"id":private})).unwrap();
    for restore in [true, false] {
        core.dispatch("settings", json!({"patch":{"restore_session":restore}}))
            .unwrap();
        core.flush().unwrap();
        let data = matching_state(&directory);
        let p = &data["profiles"][0];
        assert_eq!(p["settings"]["restore_session"], restore);
        assert_eq!(p["active_space"], space["active_space"]);
        assert_eq!(p["panes"], json!([p["active_id"]]));
        let tabs = p["tabs"].as_array().unwrap();
        let placeholder = tabs.iter().find(|t| t["id"] == p["active_id"]).unwrap();
        assert_eq!(placeholder["space_id"], space["active_space"]);
        assert_eq!(placeholder["url"], NEW_TAB);
        assert_eq!(p["bookmarks"][0]["url"], private_url);
        assert_eq!(p["bookmarks"][0]["title"], "Deliberate bookmark");
        assert_eq!(p["history"][0]["url"], "https://public.example/");
        let content = data.to_string();
        assert_eq!(content.matches(private_url).count(), 1);
        assert_eq!(content.matches("Deliberate bookmark").count(), 1);
        assert!(!content.contains(&private));
        if !restore {
            assert_eq!(tabs.len(), 1);
            assert_eq!(p["closed_tabs"], json!([]));
        }
    }
    drop(core);
    let restored = directory.core();
    assert_eq!(restored.profile().tabs.len(), 1);
    assert_eq!(restored.profile().bookmarks[0].url, private_url);
    assert_eq!(restored.profile().history.len(), 1);
}

#[test]
fn saves_replace_one_pending_version_during_commit_and_restart_at_last_durable_revision() {
    for finish_with_flush in [true, false] {
        let directory = TestDirectory::new();
        let mut core = directory.core();
        core.flush().unwrap();
        let (at_gate, release) = core.writer.gate_next_commit();
        let normal = core.profile().active_id.clone();
        core.dispatch("page_update", json!({"id":normal,"title":"in flight"}))
            .unwrap();
        at_gate
            .recv_timeout(std::time::Duration::from_secs(5))
            .expect("writer did not take the in-flight page update");
        if !finish_with_flush {
            // Queue the hold before the burst. Drop will submit Stop before the
            // worker can observe a quiet deadline for the replacement version.
            core.writer.hold_pending_until_stop();
        }
        assert_eq!(core.writer.pending_revision(), None);
        let mut versions = Vec::new();
        for n in 0..128 {
            core.dispatch(
                "page_update",
                json!({"id":normal,"title":format!("pending {n}")}),
            )
            .unwrap();
            versions.push(std::sync::Arc::downgrade(&core.data.profiles[0]));
        }
        let durable = core.data.revision;
        assert_eq!(core.writer.pending_revision(), Some(durable));
        // A transient edit detaches live Core from the last pending profile.
        core.dispatch("page_update", json!({"id":normal,"loading":true}))
            .unwrap();
        assert!(versions.pop().unwrap().upgrade().is_some());
        assert!(versions.iter().all(|profile| profile.upgrade().is_none()));
        release.send(()).unwrap();
        if finish_with_flush {
            core.flush().unwrap();
            assert_eq!(matching_state(&directory)["revision"], durable);
            core.flush().unwrap(); // Empty barrier after completed IO.
        }
        drop(core);
        let restored = directory.core();
        assert_eq!(restored.data.revision, durable);
        assert_eq!(restored.profile().tabs[0].title, "pending 127");
        assert_eq!(matching_state(&directory)["revision"], durable);
    }
}

#[test]
fn unchanged_metadata_and_selection_keep_a_shared_profile_attached() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let pinned = core.data.profiles[0].clone();
    let tab = &pinned.tabs[0];
    for (action, args) in [
        (
            "page_update",
            json!({"id":tab.id,"title":tab.title,"loading":false}),
        ),
        ("activate", json!({"id":tab.id})),
        ("space_select", json!({"id":pinned.active_space})),
        ("profile_select", json!({"id":pinned.id})),
    ] {
        assert_eq!(core.dispatch_if_changed(action, args, "").unwrap(), None);
        assert!(std::sync::Arc::ptr_eq(&pinned, &core.data.profiles[0]));
    }
}

mod page_publication;
