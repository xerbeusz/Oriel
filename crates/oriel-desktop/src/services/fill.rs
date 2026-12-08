//! Generate the isolated-world credential scripts; never submit a form.

use super::erase_secrets;
use serde_json::{json, Value};
use zeroize::Zeroizing;

// Run only in the native-selected frame and isolated world. The agent checks
// document nonce, origin, activation lease and live field identity before use.
pub(super) fn frame_fill_script(payload: &Value, credentials: &Value, automatic: bool) -> String {
    let mut data = json!({"origin":payload["origin"],"token":payload["token"],
        "document_id":payload["document_id"],"form_key":payload["form_key"],
        "username":credentials["username"],"password":credentials["password"],"automatic":automatic});
    let encoded = Zeroizing::new(data.to_string());
    erase_secrets(&mut data);
    format!(
        "globalThis.__orielPasswordAgent?.fill({}) || ({{ok:false}})",
        encoded.as_str()
    )
}
