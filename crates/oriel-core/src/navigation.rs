//! Shared page URL policy for user input and renderer-reported pages.

use crate::model::NEW_TAB;
use url::Url;

pub(super) fn is_web(value: &str) -> bool {
    Url::parse(value).is_ok_and(|url| {
        matches!(url.scheme(), "http" | "https")
            && url.host_str().is_some()
            && url.username().is_empty()
            && url.password().is_none()
    })
}

/// A URL delivered by the renderer must already be an allowed page URL, never a
/// search expression, privileged file/qrc URL or JavaScript/data URL.
pub(super) fn canonical_page_url(value: &str) -> Result<String, String> {
    if value == NEW_TAB || value == "about:blank" {
        return Ok(NEW_TAB.into());
    }
    if value.len() > 8192 || value.chars().any(char::is_control) {
        return Err("Nieprawidłowy adres strony.".into());
    }
    let url = Url::parse(value).map_err(|_| "Nieprawidłowy adres strony.")?;
    let extension = url.scheme() == "chrome-extension"
        && url.port().is_none()
        && url
            .host_str()
            .is_some_and(|id| id.len() == 32 && id.bytes().all(|c| (b'a'..=b'p').contains(&c)));
    if !(matches!(url.scheme(), "http" | "https") || extension)
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return Err(
            "Dozwolone są adresy HTTP/HTTPS i zainstalowanych rozszerzeń, bez danych logowania."
                .into(),
        );
    }
    Ok(url.into())
}

pub fn normalize_input(input: &str, engine: &str) -> Result<String, String> {
    let input = input.trim();
    if input.is_empty() || input == NEW_TAB || input == "about:blank" {
        return Ok(NEW_TAB.into());
    }
    if input.len() > 8192 || input.chars().any(char::is_control) {
        return Err("Adres lub zapytanie jest zbyt długie albo nieprawidłowe.".into());
    }
    let lower = input.to_ascii_lowercase();
    if lower.starts_with("https://")
        || lower.starts_with("http://")
        || lower.starts_with("chrome-extension:")
    {
        return canonical_page_url(input);
    }
    if input.starts_with("//") {
        return canonical_page_url(&format!("https:{input}"));
    }
    let host_part = input.split(['/', '?']).next().unwrap_or(input);
    let local = host_part == "localhost"
        || host_part.starts_with("localhost:")
        || host_part.starts_with("[");
    let host_like = !input.chars().any(char::is_whitespace)
        && (local || host_part.contains('.'))
        && !input.contains('@');
    if host_like {
        let prefix = if local { "http" } else { "https" };
        if let Ok(url) = canonical_page_url(&format!("{prefix}://{input}")) {
            return Ok(url);
        }
    }
    if let Ok(url) = Url::parse(input) {
        if !url.scheme().is_empty() {
            return Err(format!(
                "Protokół {} nie jest dozwolony w pasku adresu.",
                url.scheme()
            ));
        }
    }
    let endpoint = match engine {
        "duckduckgo" => "https://duckduckgo.com/",
        "google" => "https://www.google.com/search",
        "brave" => "https://search.brave.com/search",
        "startpage" => "https://www.startpage.com/sp/search",
        _ => return Err("Nieznana wyszukiwarka.".into()),
    };
    let mut url = Url::parse(endpoint).expect("constant search endpoint");
    url.query_pairs_mut()
        .append_pair(if engine == "startpage" { "query" } else { "q" }, input);
    Ok(url.into())
}
