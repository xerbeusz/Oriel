use super::{active, history, storage, Core, TestDirectory};
use crate::{model::Visit, PageUpdate};
use serde_json::{json, Value};
use std::fs;

// Keep one shell mirror, comparing it with the same Core (including real visit IDs).
fn deliver(core: &mut Core, view: &mut Value, args: Value) -> PageUpdate {
    let update = core
        .dispatch_page_update(args, view["notice"].as_str().unwrap())
        .unwrap();
    match &update {
        PageUpdate::Unchanged => {}
        PageUpdate::Full(next) => *view = next.clone(),
        PageUpdate::Local(patch) => {
            assert_eq!(patch["activeProfile"], view["active_profile"]);
            assert_eq!(patch["baseRevision"], view["revision"]);
            assert_eq!(
                patch["revision"].as_u64().unwrap(),
                view["revision"].as_u64().unwrap() + 1
            );
            view["revision"] = patch["revision"].clone();
            if let Some(fields) = patch.get("tab") {
                assert_eq!(fields.as_object().unwrap().len(), 4);
                let tab = view["tabs"]
                    .as_array_mut()
                    .unwrap()
                    .iter_mut()
                    .find(|t| t["id"] == fields["id"])
                    .unwrap();
                for key in ["title", "url", "loading"] {
                    tab[key] = fields[key].clone();
                }
            }
        }
    }
    assert_eq!(*view, core.snapshot());
    update
}

#[test]
fn metadata_and_visible_history_round_trip() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let mut view = core.snapshot();
    let id = active(&view);
    let prefix = "猫".repeat(240);
    let update = deliver(
        &mut core,
        &mut view,
        json!({"id":id, "url":"HTTPS://EXAMPLE.test:443", "title":format!("{prefix}🙂"), "loading":true}),
    );
    let PageUpdate::Local(patch) = update else {
        panic!("expected metadata")
    };
    assert_eq!(
        patch["tab"],
        json!({"id":id,"title":prefix,"url":"https://example.test/","loading":true})
    );
    assert_eq!(
        deliver(&mut core, &mut view, json!({"id":id,"title":""})),
        PageUpdate::Unchanged
    );
    assert!(matches!(
        deliver(
            &mut core,
            &mut view,
            json!({"id":id,"loading":false,"visited":true})
        ),
        PageUpdate::Local(_)
    ));
    assert_eq!(view["history"], json!([]));
    view = core.dispatch("route", json!({"route":"history"})).unwrap();
    assert_eq!(view["history"][0]["title"], prefix);
    assert_eq!(
        deliver(&mut core, &mut view, json!({"id":id,"visited":true})),
        PageUpdate::Unchanged
    );
    assert!(matches!(
        deliver(&mut core, &mut view, json!({"id":id,"title":"Corrected"})),
        PageUpdate::Full(_)
    ));
    assert_eq!(view["history"][0]["title"], "Corrected");
    assert!(matches!(
        deliver(&mut core, &mut view, json!({"id":id,"loading":true})),
        PageUpdate::Local(_)
    ));
    assert!(matches!(
        deliver(
            &mut core,
            &mut view,
            json!({"id":id,"loading":false,"visited":true})
        ),
        PageUpdate::Full(_)
    ));
    let last_visit = view["history"][0]["id"].clone();
    view = core
        .dispatch("history_remove", json!({"id":last_visit}))
        .unwrap();
    assert!(matches!(
        deliver(
            &mut core,
            &mut view,
            json!({"id":id,"title":"Late","visited":true})
        ),
        PageUpdate::Local(_)
    ));
    assert_eq!(view["history"].as_array().unwrap().len(), 1);
    view = core.dispatch("history_clear", json!({})).unwrap();
    assert_eq!(
        deliver(&mut core, &mut view, json!({"id":id,"visited":true})),
        PageUpdate::Unchanged
    );
    view = core
        .dispatch("settings", json!({"patch":{"record_history":false}}))
        .unwrap();
    assert!(matches!(
        deliver(
            &mut core,
            &mut view,
            json!({"id":id,"url":"https://other.test","visited":true})
        ),
        PageUpdate::Local(_)
    ));
    assert_eq!(view["history"], json!([]));
    view = core.dispatch("close", json!({"id":id})).unwrap();
    assert_eq!(
        deliver(&mut core, &mut view, json!({"id":id,"title":"Removed"})),
        PageUpdate::Unchanged
    );
    for invalid in [
        json!({"id":id,"loading":0}),
        json!({"id":id,"url":"file:///bad"}),
        json!(false),
    ] {
        assert_eq!(
            core.dispatch_page_update(invalid.clone(), "").unwrap_err(),
            core.dispatch("page_update", invalid).unwrap_err()
        );
        assert_eq!(view, core.snapshot());
    }
}

#[test]
fn private_inactive_and_other_space_metadata_stay_scoped() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let initial = core.snapshot();
    let profile = initial["active_profile"].clone();
    let normal = active(&initial);
    let mut view = core.dispatch("new_tab", json!({"private":true})).unwrap();
    let private = active(&view);
    let event = json!({"id":private,"url":"https://private.test","title":"Private label","loading":false,"visited":true});
    assert!(matches!(
        deliver(&mut core, &mut view, event),
        PageUpdate::Local(_)
    ));
    assert_eq!(history(&core), json!([]));
    view = core
        .dispatch("space_create", json!({"name":"Second"}))
        .unwrap();
    assert!(matches!(
        deliver(
            &mut core,
            &mut view,
            json!({"id":normal,"title":"Another space"})
        ),
        PageUpdate::Local(_)
    ));
    assert_ne!(view["tabs"][0]["space_id"], view["active_space"]);
    core.dispatch("profile_create", json!({"name":"Second profile"}))
        .unwrap();
    view = core.dispatch("route", json!({"route":"history"})).unwrap();
    for (id, host) in [(&private, "private"), (&normal, "normal")] {
        let base = view["revision"].as_u64().unwrap();
        let event = json!({"id":id,"url":format!("https://{host}.test/retained"),"title":"Retained label","loading":false,"visited":true});
        let update = deliver(&mut core, &mut view, event);
        assert_eq!(
            update,
            PageUpdate::Local(
                json!({"baseRevision":base,"revision":base+1,"activeProfile":view["active_profile"]})
            )
        );
    }
    core.dispatch("profile_select", json!({"id":profile}))
        .unwrap();
    view = core.dispatch("route", json!({"route":"history"})).unwrap();
    assert_eq!(view["history"].as_array().unwrap().len(), 1);
    assert_eq!(view["history"][0]["url"], "https://normal.test/retained");
    assert!(view["tabs"]
        .as_array()
        .unwrap()
        .iter()
        .any(|t| t["id"] == private && t["title"] == "Retained label"));
    core.flush().unwrap();
    for name in [storage::STATE_FILE, storage::BACKUP_FILE] {
        let bytes = fs::read_to_string(directory.0.join(name)).unwrap();
        assert!(
            !bytes.contains(&private)
                && !bytes.contains("private.test")
                && !bytes.contains("Private label")
        );
    }
}

#[test]
fn visible_history_fallback_includes_cap_eviction() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    core.profile_mut().history = (0..3000)
        .map(|i| Visit {
            id: format!("seed-{i}"),
            url: "https://cap.test/".into(),
            title: "seed".into(),
            at: i,
        })
        .collect::<Vec<_>>()
        .into();
    let mut view = core.dispatch("route", json!({"route":"history"})).unwrap();
    let id = active(&view);
    let update = deliver(
        &mut core,
        &mut view,
        json!({"id":id,"url":"https://new.test","visited":true}),
    );
    assert!(matches!(update, PageUpdate::Full(_)));
    let visits = view["history"].as_array().unwrap();
    assert_eq!(visits.len(), 3000);
    assert_eq!(visits.last().unwrap()["id"], "seed-2998");
    assert_eq!(visits[0]["url"], "https://new.test/");
}

#[test]
fn sampled_notice_and_unsafe_revisions_use_complete_publications() {
    let directory = TestDirectory::new();
    let mut core = directory.core();
    let mut view = core.snapshot();
    let id = active(&view);
    core.data.revision = (1 << 53) - 2;
    view = core.snapshot();
    assert!(matches!(
        deliver(&mut core, &mut view, json!({"id":id,"loading":true})),
        PageUpdate::Local(_)
    ));
    assert!(matches!(
        deliver(&mut core, &mut view, json!({"id":id,"loading":false})),
        PageUpdate::Full(_)
    ));
    core.data.revision = u64::MAX;
    view = core.snapshot();
    assert!(matches!(
        deliver(&mut core, &mut view, json!({"id":id,"loading":true})),
        PageUpdate::Full(_)
    ));

    core.flush().unwrap();
    fs::write(directory.0.join(storage::STATE_FILE), b"external edit").unwrap();
    core.writer.save(&core.data).unwrap();
    assert!(core.flush().is_err());
    assert_eq!(
        core.snapshot_with_notice(view["notice"].as_str().unwrap()),
        view
    );
    assert!(matches!(
        deliver(&mut core, &mut view, json!({"id":"closed"})),
        PageUpdate::Full(_)
    ));
    assert!(view["notice"]
        .as_str()
        .unwrap()
        .contains("Zapis wstrzymany"));
    assert_eq!(
        deliver(&mut core, &mut view, json!({"id":id})),
        PageUpdate::Unchanged
    );
}
