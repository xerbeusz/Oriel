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

/// Only explicit user fills reach this script. It runs in ApplicationWorld,
/// verifies the current HTTPS origin again and never submits the form.
pub(super) fn fill_script(origin: &str, credentials: &Value) -> String {
    credential_fill_script(origin, credentials, false)
}

pub(super) fn credential_fill_script(origin: &str, credentials: &Value, automatic: bool) -> String {
    let data=json!({"origin":origin,"username":credentials["username"],"password":credentials["password"],"automatic":automatic}).to_string();
    format!(
        r#"(()=>{{
      const data={data};
      if(location.protocol!=='https:'||location.origin!==data.origin)return{{ok:false}};
      const visible=e=>e instanceof HTMLInputElement&&!e.disabled&&!e.readOnly&&e.getClientRects().length>0&&getComputedStyle(e).visibility!=='hidden';
      const passwords=Array.from(document.querySelectorAll('input[type="password"]')).filter(e=>visible(e)&&e.autocomplete!=='new-password');
      let password=passwords.includes(document.activeElement)?document.activeElement:null;
      if(!password&&passwords.length===1)password=passwords[0];
      if(!password)return{{ok:false}};
      const form=password.form||password.closest('form')||document;
      const candidates=Array.from(form.querySelectorAll('input')).filter(e=>visible(e)&&['text','email','tel'].includes(e.type));
      const username=candidates.find(e=>e.autocomplete==='username')||candidates.find(e=>e.type==='email')||(candidates.length===1?candidates[0]:null);
      if(data.automatic){{
        // Never select one of multiple accounts/fields, cross an origin, or
        // overwrite user input. A login still requires a deliberate submit.
        if(window.top!==window||passwords.length!==1||!password.form||password.value)return{{ok:false}};
        if(new URL(password.form.action||location.href,location.href).origin!==data.origin)return{{ok:false}};
        if(username&&username.value&&username.value!==String(data.username||''))return{{ok:false}};
      }}
      const setter=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set;
      const fill=(element,value)=>{{setter.call(element,String(value||''));element.dispatchEvent(new Event('input',{{bubbles:true}}));element.dispatchEvent(new Event('change',{{bubbles:true}}));}};
      if(username)fill(username,data.username);
      fill(password,data.password);
      return{{ok:true}};
    }})()"#
    )
}
