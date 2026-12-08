//! Reject externally supplied WebEngine configuration in the distributed browser.
//! This is defense in depth, not a boundary against a hostile local OS account.

const ENGINE_ENV: &[&str] = &[
    "QTWEBENGINE_DISABLE_SANDBOX",
    "QTWEBENGINE_CHROMIUM_FLAGS",
    "QTWEBENGINE_REMOTE_DEBUGGING",
    "QTWEBENGINEPROCESS_PATH",
    "QTWEBENGINE_RESOURCES_PATH",
    "QTWEBENGINE_LOCALES_PATH",
];

fn unsafe_argument(argument: &str) -> bool {
    let name = argument
        .split('=')
        .next()
        .unwrap_or("")
        .trim_start_matches('-');
    // Qt forwards arguments after --webEngineArgs to Chromium. Disallow the
    // entire external argument channel rather than try to enumerate Chromium.
    argument.starts_with('-')
        && matches!(
            name.to_ascii_lowercase().as_str(),
            "webengineargs"
                | "no-sandbox"
                | "disable-setuid-sandbox"
                | "disable-gpu-sandbox"
                | "disable-web-security"
                | "ignore-certificate-errors"
                | "ignore-certificate-errors-spki-list"
                | "allow-insecure-localhost"
                | "allow-running-insecure-content"
                | "remote-debugging-port"
                | "remote-debugging-address"
                | "remote-debugging-pipe"
                | "disable-site-isolation-trials"
                | "disable-features"
                | "unsafely-treat-insecure-origin-as-secure"
                | "single-process"
        )
}

pub(crate) fn unsafe_startup() -> bool {
    // In particular, do not assume that a value of "0" disables the effect of
    // a presence-based Qt environment variable. Reject any nonempty value.
    ENGINE_ENV.iter().any(|key| {
        std::env::var_os(key)
            .is_some_and(|v| *key == "QTWEBENGINE_DISABLE_SANDBOX" || !v.is_empty())
    }) || std::env::args_os()
        .skip(1)
        .any(|arg| unsafe_argument(&arg.to_string_lossy()))
}

#[cfg(test)]
mod tests {
    use super::unsafe_argument;
    #[test]
    fn security_launch_blocks_debugging_and_bypasses() {
        for flag in [
            "--webEngineArgs",
            "--no-sandbox",
            "-no-sandbox",
            "--disable-web-security",
            "--ignore-certificate-errors",
            "--remote-debugging-port=9222",
            "--remote-debugging-pipe",
            "--disable-features=IsolateOrigins",
            "--allow-insecure-localhost",
        ] {
            assert!(unsafe_argument(flag), "{flag}");
        }
        for flag in [
            "--oriel-package-smoke-test",
            "http://127.0.0.1:1234/",
            "https://example.test/--no-sandbox",
            "-psn_0_123",
        ] {
            assert!(!unsafe_argument(flag), "{flag}");
        }
    }
}
