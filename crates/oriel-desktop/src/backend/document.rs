//! Compare renderer and QML URLs without erasing document boundaries.

pub(super) fn same_page_url(left: &str, right: &str) -> bool {
    // QML pretty-decodes Unicode paths, while location.href is encoded. Use
    // URL normalization plus Qt's own comparison; retain path/query/fragment.
    let normalize = |value: &str| {
        let parsed = url::Url::parse(value).ok()?;
        if !matches!(parsed.scheme(), "http" | "https") {
            return None;
        }
        let value = cxx_qt_lib::QUrl::from(parsed.as_str());
        value.is_valid().then_some(value)
    };
    match (normalize(left), normalize(right)) {
        (Some(left), Some(right)) => left == right,
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::same_page_url;

    #[test]
    fn page_identity_accepts_unicode_and_encoded_urls() {
        assert!(same_page_url(
            "https://pl.wikipedia.org/wiki/Łódź",
            "https://pl.wikipedia.org/wiki/%C5%81%C3%B3d%C5%BA"
        ));
        assert!(same_page_url(
            "https://example.com:443/żółw?q=ąć#część",
            "https://example.com/%C5%BC%C3%B3%C5%82w?q=%C4%85%C4%87#cz%C4%99%C5%9B%C4%87"
        ));
        assert!(same_page_url(
            "https://example.com/%7e",
            "https://example.com/~"
        ));
    }

    #[test]
    fn page_identity_keeps_document_boundaries() {
        for other in [
            "https://example.com/other?q=one#section",
            "https://example.com/page?q=two#section",
            "https://example.com/page?q=one#other",
            "http://example.com/page?q=one#section",
            "https://other.example/page?q=one#section",
        ] {
            assert!(!same_page_url(
                "https://example.com/page?q=one#section",
                other
            ));
        }
        assert!(!same_page_url(
            "https://example.com/a%2Fb",
            "https://example.com/a/b"
        ));
        assert!(!same_page_url("", ""));
    }
}
