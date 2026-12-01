use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

pub const MAX_MODEL_BYTES: u64 = 100 * 1024 * 1024;
const MODEL_ORIGIN: &str = "https://storage.googleapis.com/bergamot-models-sandbox/0.3.4/";
const REGISTRY: &str = include_str!("../../../assets/translation/translation-models.json");

#[derive(Clone, Debug)]
pub(crate) struct ModelFile {
    pub url: String,
    pub sha256: String,
    pub size: u64,
}

pub(crate) struct Registry {
    entries: BTreeMap<String, Value>,
    pub files: BTreeMap<String, ModelFile>,
}

pub fn languages() -> Value {
    json!([
        {"code":"de", "name":"Deutsch"},
        {"code":"en", "name":"English"},
        {"code":"es", "name":"Español"},
        {"code":"fr", "name":"Français"},
        {"code":"it", "name":"Italiano"},
        {"code":"nl", "name":"Nederlands"},
        {"code":"pl", "name":"Polski"},
        {"code":"pt", "name":"Português"},
        {"code":"uk", "name":"Українська"}
    ])
}

pub(crate) fn language(value: &str) -> Result<String, String> {
    let primary = value
        .trim()
        .split(['-', '_'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    if matches!(
        primary.as_str(),
        "de" | "en" | "es" | "fr" | "it" | "nl" | "pl" | "pt" | "uk"
    ) {
        Ok(primary)
    } else {
        Err("unsupported_language".into())
    }
}

pub(crate) fn valid_hash(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
}

fn allowed_model_url(value: &str) -> bool {
    let Some(relative) = value.strip_prefix(MODEL_ORIGIN) else {
        return false;
    };
    !relative.is_empty()
        && !relative.contains("..")
        && relative
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b"/._-".contains(&byte))
        && relative.split('/').all(|part| !part.is_empty())
}

impl Registry {
    pub fn load() -> Result<Self, String> {
        Self::parse(REGISTRY)
    }

    fn parse(source: &str) -> Result<Self, String> {
        let entries: BTreeMap<String, Value> =
            serde_json::from_str(source).map_err(|_| "invalid_model_registry")?;
        let mut files: BTreeMap<String, ModelFile> = BTreeMap::new();
        for (pair, roles) in &entries {
            if pair.len() != 4
                || !pair.is_ascii()
                || language(&pair[..2])? != pair[..2]
                || language(&pair[2..])? != pair[2..]
            {
                return Err("invalid_model_pair".into());
            }
            let roles = roles.as_object().ok_or("invalid_model_roles")?;
            if !roles.contains_key("model")
                || !roles.contains_key("lex")
                || !(roles.contains_key("vocab")
                    || (roles.contains_key("srcvocab") && roles.contains_key("trgvocab")))
            {
                return Err("incomplete_model_pair".into());
            }
            for (role, data) in roles {
                if role == "config" {
                    continue;
                }
                if !matches!(
                    role.as_str(),
                    "model" | "lex" | "vocab" | "srcvocab" | "trgvocab" | "qualityModel"
                ) {
                    return Err("unknown_model_role".into());
                }
                let url = data["name"].as_str().ok_or("missing_model_url")?;
                let sha256 = data["expectedSha256Hash"]
                    .as_str()
                    .ok_or("missing_model_hash")?;
                let size = data["size"].as_u64().ok_or("missing_model_size")?;
                if !allowed_model_url(url)
                    || !valid_hash(sha256)
                    || size == 0
                    || size > MAX_MODEL_BYTES
                {
                    return Err("unsafe_model_registry_entry".into());
                }
                if files
                    .get(sha256)
                    .is_some_and(|previous| previous.size != size)
                {
                    return Err("conflicting_model_size".into());
                }
                files.entry(sha256.into()).or_insert_with(|| ModelFile {
                    url: url.into(),
                    sha256: sha256.into(),
                    size,
                });
            }
        }
        Ok(Self { entries, files })
    }

    pub fn route(&self, from: &str, to: &str) -> Result<Vec<String>, String> {
        if from == to {
            return Ok(Vec::new());
        }
        let direct = format!("{from}{to}");
        if self.entries.contains_key(&direct) {
            return Ok(vec![direct]);
        }
        let first = format!("{from}en");
        let second = format!("en{to}");
        if self.entries.contains_key(&first) && self.entries.contains_key(&second) {
            Ok(vec![first, second])
        } else {
            Err("unsupported_language_pair".into())
        }
    }

    pub fn selected_files(&self, route: &[String]) -> Vec<ModelFile> {
        let hashes: BTreeSet<_> = route
            .iter()
            .flat_map(|pair| {
                self.entries[pair]
                    .as_object()
                    .unwrap()
                    .values()
                    .filter_map(|file| file["expectedSha256Hash"].as_str())
            })
            .collect();
        hashes
            .into_iter()
            .map(|hash| self.files[hash].clone())
            .collect()
    }

    pub fn local_registry(&self) -> Value {
        let mut entries = self.entries.clone();
        for roles in entries.values_mut() {
            // The upstream wrapper selects Ukrainian int8 precision from the old
            // filename. Preserve it explicitly before replacing names with hashes.
            let int8 = roles["model"]["name"]
                .as_str()
                .is_some_and(|name| name.ends_with("intgemm8.bin"));
            for data in roles.as_object_mut().unwrap().values_mut() {
                if let Some(hash) = data["expectedSha256Hash"].as_str().map(str::to_owned) {
                    data["name"] = Value::String(format!("models/{hash}.bin"));
                }
            }
            if int8 {
                roles["config"] = json!({"gemm-precision":"int8shiftAll"});
            }
        }
        json!(entries)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn direct_and_pivot_routes_use_real_registry() {
        let registry = Registry::load().unwrap();
        assert_eq!(registry.route("en", "pl").unwrap(), ["enpl"]);
        assert_eq!(registry.route("pl", "de").unwrap(), ["plen", "ende"]);
        assert!(registry.route("en", "en").unwrap().is_empty());
        assert!(registry.route("ja", "pl").is_err());
        assert_eq!(language("pl-PL").unwrap(), "pl");
        assert!(language("auto").is_err());
    }

    #[test]
    fn registry_rewrites_every_remote_url_and_keeps_ukrainian_precision() {
        let local = Registry::load().unwrap().local_registry();
        let encoded = local.to_string();
        assert!(!encoded.contains("https:"));
        assert!(local["enuk"]["model"]["name"]
            .as_str()
            .unwrap()
            .starts_with("models/"));
        assert_eq!(local["enuk"]["config"]["gemm-precision"], "int8shiftAll");
    }

    #[test]
    fn download_allowlist_rejects_host_confusion_redirect_targets_and_traversal() {
        assert!(allowed_model_url(&format!("{MODEL_ORIGIN}enpl/model.bin")));
        for invalid in [
            "https://storage.googleapis.com.evil.test/bergamot-models-sandbox/0.3.4/file.bin",
            "https://storage.googleapis.com/bergamot-models-sandbox/0.3.4/../private.bin",
            "https://storage.googleapis.com/bergamot-models-sandbox/0.3.4/%2e%2e/file.bin",
            "https://storage.googleapis.com/bergamot-models-sandbox/0.3.4/file.bin?next=https://evil.test",
            "http://storage.googleapis.com/bergamot-models-sandbox/0.3.4/file.bin",
        ] { assert!(!allowed_model_url(invalid)); }
    }
}
