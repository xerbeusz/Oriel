//! Native vault requests must match the current profile, tab and document.

use serde_json::Value;

// Automatic password offers are more restricted than a manually edited vault
// entry: the active, ordinary tab must still belong to the exact HTTPS origin.
pub(super) fn login_offer_context_matches(
    snapshot: &Value,
    payload: &Value,
    profile: &str,
) -> bool {
    if snapshot["route"].as_str() != Some("browser")
        || snapshot["active_profile"].as_str() != Some(profile)
    {
        return false;
    }
    let Some(tab_id) = payload["tab_id"].as_str() else {
        return false;
    };
    let Some(origin) = payload["record"]["origin"].as_str() else {
        return false;
    };
    let Some(container) = payload["record"]["container_id"].as_str() else {
        return false;
    };
    if tab_id.is_empty()
        || container.is_empty()
        || snapshot["active_id"].as_str() != Some(tab_id)
        || !oriel_vault::canonical_origin(origin).is_ok_and(|value| value == origin)
    {
        return false;
    }
    snapshot["tabs"].as_array().is_some_and(|tabs| {
        tabs.iter().any(|tab| {
            tab["id"].as_str() == Some(tab_id)
                && tab["private"].as_bool() == Some(false)
                && tab["profile_id"].as_str() == Some(profile)
                && tab["container_id"].as_str() == Some(container)
                && oriel_vault::canonical_origin(tab["url"].as_str().unwrap_or(""))
                    .is_ok_and(|value| value == origin)
        })
    })
}

// Only trusted native QML uses frame operations. The isolated renderer bridge
// exposes no vault method. QML derives frame origin from QWebEngineFrame.url,
// binds it to a document nonce, and checks it again immediately before filling.
// This backend independently binds operations to the active tab, container,
// profile and exact HTTPS top origin. Private tabs require explicit manual fill;
// cross-origin automatic and explicit vault-button fills are denied.
pub(super) fn frame_operation_context_matches(
    snapshot: &Value,
    payload: &Value,
    profile: &str,
    action: &str,
) -> bool {
    if snapshot["route"].as_str() != Some("browser")
        || snapshot["active_profile"].as_str() != Some(profile)
    {
        return false;
    }
    let record = if matches!(action, "frame_login_inspect" | "frame_login_save") {
        &payload["record"]
    } else {
        payload
    };
    let (Some(tab_id), Some(top), Some(origin), Some(container)) = (
        payload["tab_id"].as_str(),
        payload["top_origin"].as_str(),
        record["origin"].as_str(),
        record["container_id"].as_str(),
    ) else {
        return false;
    };
    let exact_https = |s: &str| oriel_vault::canonical_origin(s).is_ok_and(|v| v == s);
    // Only the explicit native vault button can opt into a private fill. It
    // never authorizes capture, account discovery, automatic fill, or a foreign
    // frame. The isolated agent still verifies the live document/form lease.
    let manual = payload["manual"].as_bool() == Some(true);
    let explicit_fill = manual && action == "frame_fill";
    if tab_id.is_empty()
        || container.is_empty()
        || !exact_https(top)
        || !exact_https(origin)
        || snapshot["active_id"].as_str() != Some(tab_id)
        || (action == "frame_autofill" && top != origin)
        || (manual && !explicit_fill)
        || (explicit_fill && top != origin)
    {
        return false;
    }
    if matches!(action, "frame_accounts" | "frame_fill" | "frame_autofill") {
        let token = payload["token"].as_str().unwrap_or("");
        let doc = payload["document_id"].as_str().unwrap_or("");
        let key = payload["form_key"].as_str().unwrap_or("");
        if token.is_empty()
            || token.len() > 200
            || uuid::Uuid::parse_str(doc).is_err()
            || key.is_empty()
            || key.len() > 64
            || !key.bytes().all(|c| c.is_ascii_alphanumeric() || c == b':')
        {
            return false;
        }
    }
    snapshot["tabs"].as_array().is_some_and(|tabs| {
        tabs.iter().any(|tab| {
            tab["id"].as_str() == Some(tab_id)
                && tab["private"]
                    .as_bool()
                    .is_some_and(|private| !private || explicit_fill)
                && tab["profile_id"].as_str() == Some(profile)
                && tab["container_id"].as_str() == Some(container)
                && oriel_vault::canonical_origin(tab["url"].as_str().unwrap_or(""))
                    .is_ok_and(|v| v == top)
        })
    })
}

#[cfg(test)]
mod password_frame_context_tests {
    use super::frame_operation_context_matches as matches_context;
    use serde_json::json;
    #[test]
    fn frame_scope_validates_top_and_denies_automatic_cross_origin() {
        let state = json!({"route":"browser","active_profile":"p","active_id":"t",
            "tabs":[{"id":"t","private":false,"profile_id":"p","container_id":"c","url":"https://portal.example/account"}]});
        let mut payload = json!({"tab_id":"t","top_origin":"https://portal.example","origin":"https://login.example",
            "container_id":"c","token":"scope","document_id":"c0388c05-0c15-46c5-a26b-2be80a5be581","form_key":"p1:2"});
        assert!(matches_context(&state, &payload, "p", "frame_accounts"));
        assert!(matches_context(&state, &payload, "p", "frame_fill"));
        assert!(!matches_context(&state, &payload, "p", "frame_autofill"));
        payload["origin"] = json!("https://portal.example");
        assert!(matches_context(&state, &payload, "p", "frame_autofill"));
        payload["top_origin"] = json!("https://portal.example.evil.test");
        assert!(!matches_context(&state, &payload, "p", "frame_fill"));
        payload["top_origin"] = json!("https://portal.example");
        payload["origin"] = json!("http://portal.example");
        assert!(!matches_context(&state, &payload, "p", "frame_fill"));
    }
    #[test]
    fn frame_save_is_bound_to_active_nonprivate_profile_container() {
        let state = json!({"route":"browser","active_profile":"p","active_id":"t",
            "tabs":[{"id":"t","private":false,"profile_id":"p","container_id":"c","url":"https://portal.example"}]});
        let payload = json!({"tab_id":"t","top_origin":"https://portal.example",
            "record":{"origin":"https://login.example","container_id":"c","username":"test","password":"synthetic"}});
        assert!(matches_context(
            &state,
            &payload,
            "p",
            "frame_login_inspect"
        ));
        assert!(matches_context(&state, &payload, "p", "frame_login_save"));
        let mut bad = state.clone();
        bad["tabs"][0]["private"] = json!(true);
        assert!(!matches_context(&bad, &payload, "p", "frame_login_save"));
        bad = state.clone();
        bad["active_id"] = json!("another");
        assert!(!matches_context(&bad, &payload, "p", "frame_login_save"));
        bad = state.clone();
        bad["tabs"][0]["container_id"] = json!("other");
        assert!(!matches_context(&bad, &payload, "p", "frame_login_save"));
        assert!(!matches_context(
            &state,
            &payload,
            "other",
            "frame_login_save"
        ));
        bad = state.clone();
        bad["route"] = json!("vault");
        assert!(!matches_context(&bad, &payload, "p", "frame_login_save"));
    }
    #[test]
    fn private_fill_requires_explicit_native_intent_for_the_exact_top_origin() {
        let state = json!({"route":"browser","active_profile":"p","active_id":"t",
            "tabs":[{"id":"t","private":true,"profile_id":"p","container_id":"c","url":"https://login.example/account"}]});
        let mut payload = json!({"tab_id":"t","top_origin":"https://login.example","origin":"https://login.example",
            "container_id":"c","token":"scope","document_id":"c0388c05-0c15-46c5-a26b-2be80a5be581","form_key":"p1:2"});
        assert!(!matches_context(&state, &payload, "p", "frame_fill"));
        payload["manual"] = json!(true);
        assert!(matches_context(&state, &payload, "p", "frame_fill"));
        for action in [
            "frame_accounts",
            "frame_autofill",
            "frame_login_inspect",
            "frame_login_save",
        ] {
            assert!(!matches_context(&state, &payload, "p", action));
        }
        assert!(!matches_context(&state, &payload, "other", "frame_fill"));
        payload["container_id"] = json!("other");
        assert!(!matches_context(&state, &payload, "p", "frame_fill"));
        payload["container_id"] = json!("c");
        payload["origin"] = json!("https://foreign.example");
        assert!(!matches_context(&state, &payload, "p", "frame_fill"));
    }
}

#[cfg(test)]
mod login_offer_context_tests {
    use super::login_offer_context_matches;
    use serde_json::json;
    #[test]
    fn context_rejects_private_inactive_cross_origin_and_cross_container() {
        let base = json!({"route":"browser","active_profile":"p","active_id":"t",
            "tabs":[{"id":"t","private":false,"profile_id":"p","container_id":"c","url":"https://example.com/account"}]});
        let payload =
            json!({"tab_id":"t","record":{"origin":"https://example.com","container_id":"c"}});
        assert!(login_offer_context_matches(&base, &payload, "p"));
        let mut state = base.clone();
        state["tabs"][0]["private"] = json!(true);
        assert!(!login_offer_context_matches(&state, &payload, "p"));
        state = base.clone();
        state["active_id"] = json!("other");
        assert!(!login_offer_context_matches(&state, &payload, "p"));
        state = base.clone();
        state["tabs"][0]["url"] = json!("https://example.com.evil.test");
        assert!(!login_offer_context_matches(&state, &payload, "p"));
        state = base.clone();
        state["tabs"][0]["container_id"] = json!("other");
        assert!(!login_offer_context_matches(&state, &payload, "p"));
        assert!(!login_offer_context_matches(&base, &payload, "other"));
        state = base.clone();
        state["route"] = json!("vault");
        assert!(!login_offer_context_matches(&state, &payload, "p"));
    }
}
