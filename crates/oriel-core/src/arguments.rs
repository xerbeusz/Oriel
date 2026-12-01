//! Validation of JSON command parameters.

use serde_json::{Map, Value};

pub(super) fn string<'a>(args: &'a Map<String, Value>, key: &str) -> Result<&'a str, String> {
    args.get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("Pole {key} musi być tekstem."))
}
pub(super) fn optional_string<'a>(
    args: &'a Map<String, Value>,
    key: &str,
) -> Result<Option<&'a str>, String> {
    args.get(key)
        .map(|value| {
            value
                .as_str()
                .ok_or_else(|| format!("Pole {key} musi być tekstem."))
        })
        .transpose()
}
pub(super) fn optional_bool(args: &Map<String, Value>, key: &str) -> Result<Option<bool>, String> {
    args.get(key)
        .map(|value| {
            value
                .as_bool()
                .ok_or_else(|| format!("Pole {key} musi być wartością logiczną."))
        })
        .transpose()
}
pub(super) fn number(args: &Map<String, Value>, key: &str) -> Result<f64, String> {
    args.get(key)
        .and_then(Value::as_f64)
        .filter(|n| n.is_finite())
        .ok_or_else(|| format!("Pole {key} musi być skończoną liczbą."))
}
pub(super) fn name(value: &str) -> Result<String, String> {
    let value = value.trim();
    if value.is_empty() || value.chars().count() > 64 || value.chars().any(char::is_control) {
        return Err("Nazwa wymaga od 1 do 64 znaków bez znaków sterujących.".into());
    }
    Ok(value.into())
}
