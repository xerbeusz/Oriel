use crate::{registry::valid_hash, State};
use include_dir::{include_dir, Dir};
use serde_json::json;
use std::borrow::Cow;
use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use std::time::{Duration, Instant};

static ASSETS: Dir<'_> = include_dir!("$CARGO_MANIFEST_DIR/../../assets/translation");
const MAX_HEADERS: usize = 8192;
const WRITE_TIMEOUT: Duration = Duration::from_secs(3);
const BODY_TIMEOUT: Duration = Duration::from_secs(15);
const CSP: &str = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self' blob:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

struct Request<'a> {
    path: &'a str,
    head: bool,
}

struct Response {
    status: u16,
    mime: &'static str,
    body: Cow<'static, [u8]>,
}

impl Response {
    fn error(status: u16) -> Self {
        Self {
            status,
            mime: "application/json; charset=utf-8",
            body: Cow::Owned(json!({"error":status}).to_string().into_bytes()),
        }
    }
    fn json(value: serde_json::Value) -> Self {
        Self {
            status: 200,
            mime: "application/json; charset=utf-8",
            body: Cow::Owned(value.to_string().into_bytes()),
        }
    }
}

fn parse_request<'a>(bytes: &'a [u8], expected_host: &str) -> Result<Request<'a>, u16> {
    if bytes.len() > MAX_HEADERS {
        return Err(431);
    }
    let source = std::str::from_utf8(bytes).map_err(|_| 400_u16)?;
    if !source.ends_with("\r\n\r\n") {
        return Err(400);
    }
    let mut lines = source[..source.len() - 4].split("\r\n");
    let line = lines.next().ok_or(400_u16)?;
    let mut words = line.split(' ');
    let (Some(method), Some(path), Some(version), None) =
        (words.next(), words.next(), words.next(), words.next())
    else {
        return Err(400);
    };
    if !matches!(version, "HTTP/1.1" | "HTTP/1.0") {
        return Err(400);
    }
    if !matches!(method, "GET" | "HEAD") {
        return Err(405);
    }
    if !path.starts_with('/')
        || path.len() > 512
        || path.contains(['%', '\\', '?', '#'])
        || path.contains("//")
        || !path.is_ascii()
        || path.bytes().any(|byte| byte.is_ascii_control())
        || path.split('/').any(|part| matches!(part, "." | ".."))
    {
        return Err(400);
    }
    let mut headers = BTreeMap::new();
    for line in lines {
        if headers.len() >= 64 {
            return Err(431);
        }
        let (name, value) = line.split_once(':').ok_or(400_u16)?;
        if name.is_empty()
            || !name
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
            || value
                .bytes()
                .any(|byte| byte.is_ascii_control() && byte != b'\t')
        {
            return Err(400);
        }
        if headers
            .insert(name.to_ascii_lowercase(), value.trim())
            .is_some()
        {
            return Err(400);
        }
    }
    if headers.get("host").copied() != Some(expected_host) {
        return Err(403);
    }
    if headers.contains_key("transfer-encoding")
        || headers
            .get("content-length")
            .is_some_and(|length| *length != "0")
    {
        return Err(400);
    }
    if headers
        .get("origin")
        .is_some_and(|origin| *origin != format!("http://{expected_host}"))
        || headers.get("sec-fetch-site").copied() == Some("cross-site")
    {
        return Err(403);
    }
    Ok(Request {
        path,
        head: method == "HEAD",
    })
}

fn route(state: &State, token: &str, path: &str) -> Response {
    let Some(relative) = path
        .strip_prefix('/')
        .and_then(|path| path.strip_prefix(token))
        .and_then(|path| path.strip_prefix('/'))
    else {
        return Response::error(404);
    };
    if relative == "registry.json" {
        return Response::json(state.registry.local_registry());
    }
    if relative == "languages.json" {
        return Response::json(crate::languages());
    }
    if let Some(hash) = relative
        .strip_prefix("models/")
        .and_then(|value| value.strip_suffix(".bin"))
    {
        if !valid_hash(hash) {
            return Response::error(404);
        }
        let Some(model) = state.registry.files.get(hash) else {
            return Response::error(404);
        };
        return match state.cache.read_verified(model) {
            Ok(Some(bytes)) => Response {
                status: 200,
                mime: "application/octet-stream",
                body: Cow::Owned(bytes),
            },
            Ok(None) => Response::error(409),
            Err(_) => Response::error(500),
        };
    }
    // Exact allowlist: no filesystem URLs, directory listing or arbitrary file
    // reads. The engine's default remote registry is never exposed or used.
    let (asset, mime) = match relative {
        "" | "index.html" => ("index.html", "text/html; charset=utf-8"),
        "engine.mjs" => ("engine.mjs", "text/javascript; charset=utf-8"),
        "vendor/bergamot/translator.js" => (
            "vendor/bergamot/translator.js",
            "text/javascript; charset=utf-8",
        ),
        "vendor/bergamot/worker/translator-worker.js" => (
            "vendor/bergamot/worker/translator-worker.js",
            "text/javascript; charset=utf-8",
        ),
        "vendor/bergamot/worker/bergamot-translator-worker.js" => (
            "vendor/bergamot/worker/bergamot-translator-worker.js",
            "text/javascript; charset=utf-8",
        ),
        "vendor/bergamot/worker/bergamot-translator-worker.wasm" => (
            "vendor/bergamot/worker/bergamot-translator-worker.wasm",
            "application/wasm",
        ),
        _ => return Response::error(404),
    };
    match ASSETS.get_file(asset) {
        Some(file) => Response {
            status: 200,
            mime,
            body: Cow::Borrowed(file.contents()),
        },
        None => Response::error(500),
    }
}

fn read_headers(stream: &mut TcpStream) -> Result<Vec<u8>, u16> {
    let deadline = Instant::now() + Duration::from_secs(3);
    let mut bytes = Vec::with_capacity(1024);
    let mut buffer = [0_u8; 512];
    while bytes.len() < MAX_HEADERS {
        let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
            return Err(408);
        };
        stream
            .set_read_timeout(Some(remaining))
            .map_err(|_| 400_u16)?;
        let count = stream.read(&mut buffer).map_err(|_| 408_u16)?;
        if count == 0 {
            return Err(400);
        }
        bytes.extend_from_slice(&buffer[..count]);
        if bytes.windows(4).any(|window| window == b"\r\n\r\n") {
            return Ok(bytes);
        }
    }
    Err(431)
}

fn write_response(
    stream: &mut TcpStream,
    response: Response,
    head: bool,
    stopping: &AtomicBool,
) -> std::io::Result<()> {
    let phrase = match response.status {
        200 => "OK",
        400 => "Bad Request",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        408 => "Request Timeout",
        409 => "Conflict",
        431 => "Request Header Fields Too Large",
        _ => "Internal Server Error",
    };
    let header = format!(
        concat!(
            "HTTP/1.1 {} {}\r\n",
            "Content-Type: {}\r\n",
            "Content-Length: {}\r\n",
            "Connection: close\r\n",
            "Cache-Control: no-store\r\n",
            "Content-Security-Policy: {}\r\n",
            "Cross-Origin-Opener-Policy: same-origin\r\n",
            "Cross-Origin-Embedder-Policy: require-corp\r\n",
            "Cross-Origin-Resource-Policy: same-origin\r\n",
            "X-Content-Type-Options: nosniff\r\n",
            "Referrer-Policy: no-referrer\r\n",
            "Allow: GET, HEAD\r\n\r\n",
        ),
        response.status,
        phrase,
        response.mime,
        response.body.len(),
        CSP
    );
    stream.set_write_timeout(Some(WRITE_TIMEOUT))?;
    stream.write_all(header.as_bytes())?;
    if !head {
        write_body_until(
            stream,
            &response.body,
            stopping,
            Instant::now() + BODY_TIMEOUT,
        )?;
    }
    Ok(())
}

fn write_body_until(
    stream: &mut TcpStream,
    mut body: &[u8],
    stopping: &AtomicBool,
    deadline: Instant,
) -> std::io::Result<()> {
    while !body.is_empty() {
        if stopping.load(Ordering::Acquire) {
            return Err(std::io::Error::new(
                std::io::ErrorKind::Interrupted,
                "translation response stopped",
            ));
        }
        let remaining = deadline
            .checked_duration_since(Instant::now())
            .filter(|remaining| !remaining.is_zero())
            .ok_or_else(|| {
                std::io::Error::new(
                    std::io::ErrorKind::TimedOut,
                    "translation response deadline",
                )
            })?;
        // The ordinary transfer keeps its existing timeout. Only a slow transfer
        // near the total deadline needs another socket-option syscall.
        if remaining < WRITE_TIMEOUT {
            stream.set_write_timeout(Some(remaining))?;
        }
        match stream.write(&body[..body.len().min(65536)]) {
            Ok(0) => return Err(std::io::ErrorKind::WriteZero.into()),
            Ok(written) => body = &body[written..],
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error),
        }
    }
    Ok(())
}

fn serve_connection(
    stream: &mut TcpStream,
    host: &str,
    token: &str,
    state: &State,
    stopping: &AtomicBool,
) -> std::io::Result<()> {
    // Darwin accepts inherit the listener's nonblocking flag; Linux accepts do
    // not. This serial handler uses bounded blocking reads/writes on both.
    stream.set_nonblocking(false)?;
    let _ = stream.set_nodelay(true);
    let (response, head) = match read_headers(stream) {
        Ok(bytes) => match parse_request(&bytes, host) {
            Ok(request) => (route(state, token, request.path), request.head),
            Err(status) => (Response::error(status), false),
        },
        Err(status) => (Response::error(status), false),
    };
    write_response(stream, response, head, stopping)
}

pub(crate) fn serve(
    listener: TcpListener,
    host: String,
    token: String,
    state: Arc<State>,
    stopping: Arc<AtomicBool>,
) {
    while !stopping.load(Ordering::Acquire) {
        match listener.accept() {
            Ok((mut stream, peer)) => {
                if !peer.ip().is_loopback() {
                    continue;
                }
                let _ = serve_connection(&mut stream, &host, &token, &state, &stopping);
            }
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(20))
            }
            Err(_) => break,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stream_pair() -> (TcpStream, TcpStream) {
        let listener = TcpListener::bind((std::net::Ipv4Addr::LOCALHOST, 0)).unwrap();
        let client = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        let (server, _) = listener.accept().unwrap();
        client
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        client
            .set_write_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        (server, client)
    }

    #[cfg(unix)]
    #[test]
    fn inherited_nonblocking_socket_serves_complete_wasm_under_backpressure() {
        use std::os::fd::AsRawFd;

        let temporary = tempfile::tempdir().unwrap();
        let state = State::new(temporary.path().join("models")).unwrap();
        let (mut server, mut client) = stream_pair();
        let host = server.local_addr().unwrap().to_string();
        // Force Darwin's accepted-socket state even when this test runs on Linux.
        server.set_nonblocking(true).unwrap();
        let buffer: libc::c_int = 4096;
        let configured = unsafe {
            libc::setsockopt(
                server.as_raw_fd(),
                libc::SOL_SOCKET,
                libc::SO_SNDBUF,
                std::ptr::from_ref(&buffer).cast(),
                std::mem::size_of_val(&buffer) as libc::socklen_t,
            )
        };
        assert_eq!(configured, 0, "{}", std::io::Error::last_os_error());
        client
            .write_all(
                format!(
                    "GET /token/vendor/bergamot/worker/bergamot-translator-worker.wasm HTTP/1.1\r\nHost: {host}\r\n\r\n"
                )
                .as_bytes(),
            )
            .unwrap();
        let worker = std::thread::spawn(move || {
            serve_connection(&mut server, &host, "token", &state, &AtomicBool::new(false))
        });
        let received = (|| -> std::io::Result<_> {
            let mut headers = Vec::new();
            while !headers.ends_with(b"\r\n\r\n") {
                let mut byte = [0];
                client.read_exact(&mut byte)?;
                headers.push(byte[0]);
                if headers.len() > MAX_HEADERS {
                    return Err(std::io::ErrorKind::InvalidData.into());
                }
            }
            // The response has begun. Holding off reads fills the small send
            // buffer; the former nonblocking writer then closed a partial body.
            std::thread::sleep(Duration::from_millis(100));
            let mut body = Vec::new();
            client.read_to_end(&mut body)?;
            Ok((headers, body))
        })();
        drop(client);
        worker.join().unwrap().unwrap();
        let (headers, body) = received.unwrap();
        let expected = ASSETS
            .get_file("vendor/bergamot/worker/bergamot-translator-worker.wasm")
            .unwrap()
            .contents();
        let headers = String::from_utf8(headers).unwrap();
        assert!(headers.starts_with("HTTP/1.1 200 OK\r\n"));
        assert!(headers.contains("Content-Type: application/wasm\r\n"));
        assert!(headers.contains(&format!("Content-Length: {}\r\n", expected.len())));
        assert_eq!(body.len(), expected.len());
        assert!(body.as_slice() == expected, "WASM response bytes changed");
    }

    #[test]
    fn inherited_nonblocking_socket_waits_for_fragmented_request_headers() {
        let temporary = tempfile::tempdir().unwrap();
        let state = State::new(temporary.path().join("models")).unwrap();
        let (mut server, mut client) = stream_pair();
        let host = server.local_addr().unwrap().to_string();
        server.set_nonblocking(true).unwrap();
        client.write_all(b"HEAD /token/ HTTP/1.1\r\n").unwrap();
        let worker_host = host.clone();
        let worker = std::thread::spawn(move || {
            serve_connection(
                &mut server,
                &worker_host,
                "token",
                &state,
                &AtomicBool::new(false),
            )
        });
        std::thread::sleep(Duration::from_millis(50));
        let received = (|| -> std::io::Result<_> {
            client.write_all(format!("Host: {host}\r\n\r\n").as_bytes())?;
            let mut response = Vec::new();
            client.read_to_end(&mut response)?;
            Ok(response)
        })();
        drop(client);
        worker.join().unwrap().unwrap();
        let response = String::from_utf8(received.unwrap()).unwrap();
        assert!(response.starts_with("HTTP/1.1 200 OK\r\n"));
        assert!(response.ends_with("\r\n\r\n"), "HEAD must not send a body");
    }

    #[test]
    fn stopping_a_response_reports_interruption_instead_of_partial_success() {
        let (mut server, mut client) = stream_pair();
        let error = write_response(
            &mut server,
            Response {
                status: 200,
                mime: "application/wasm",
                body: Cow::Borrowed(b"not sent"),
            },
            false,
            &AtomicBool::new(true),
        )
        .unwrap_err();
        assert_eq!(error.kind(), std::io::ErrorKind::Interrupted);
        drop(server);
        let mut response = String::new();
        client.read_to_string(&mut response).unwrap();
        assert!(response.ends_with("\r\n\r\n"));
        assert!(!response.contains("not sent"));
    }

    #[test]
    fn expired_body_deadline_reports_timeout_without_writing() {
        let (mut server, mut client) = stream_pair();
        let error = write_body_until(
            &mut server,
            b"not sent",
            &AtomicBool::new(false),
            Instant::now() - Duration::from_secs(1),
        )
        .unwrap_err();
        assert_eq!(error.kind(), std::io::ErrorKind::TimedOut);
        drop(server);
        let mut response = Vec::new();
        client.read_to_end(&mut response).unwrap();
        assert!(response.is_empty());
    }

    fn request(path: &str, extra: &str) -> Vec<u8> {
        format!("GET {path} HTTP/1.1\r\nHost: 127.0.0.1:43123\r\n{extra}\r\n").into_bytes()
    }

    #[test]
    fn host_method_origin_and_header_bounds_are_enforced_without_a_listener() {
        let host = "127.0.0.1:43123";
        assert!(parse_request(&request("/token/", ""), host).is_ok());
        assert!(parse_request(
            &request("/token/", "Origin: https://website.example\r\n"),
            host
        )
        .is_err());
        assert!(
            parse_request(&request("/token/", "Sec-Fetch-Site: cross-site\r\n"), host).is_err()
        );
        assert!(parse_request(&request("/token/", "Host: evil.example\r\n"), host).is_err());
        assert!(
            parse_request(&request("/token/", "Transfer-Encoding: chunked\r\n"), host).is_err()
        );
        assert!(parse_request(&request("/token/", ""), "localhost:43123").is_err());
        assert!(parse_request(
            &request(
                "/token/",
                &format!("X-Long: {}\r\n", "a".repeat(MAX_HEADERS))
            ),
            host
        )
        .is_err());
        let post = b"POST /token/ HTTP/1.1\r\nHost: 127.0.0.1:43123\r\n\r\n";
        assert_eq!(parse_request(post, host).err(), Some(405));
    }

    #[test]
    fn request_line_requires_exactly_three_words_and_preserves_head() {
        let host = "127.0.0.1:43123";
        let head = b"HEAD /token/ HTTP/1.0\r\nHost: 127.0.0.1:43123\r\n\r\n";
        let parsed = parse_request(head, host).ok().unwrap();
        assert!(parsed.head);
        assert_eq!(parsed.path, "/token/");
        for line in [
            "GET /token/",
            "GET  /token/ HTTP/1.1",
            "GET /token/ HTTP/1.1 extra",
            "GET /token/ HTTP/2",
            "GET /token/ HTTP/1.1 ",
        ] {
            let raw = format!("{line}\r\nHost: {host}\r\n\r\n");
            assert_eq!(parse_request(raw.as_bytes(), host).err(), Some(400));
        }
    }

    #[test]
    fn traversal_wrong_token_unknown_assets_and_missing_models_cannot_be_served() {
        let temporary = tempfile::tempdir().unwrap();
        let state = State::new(temporary.path().join("models")).unwrap();
        for path in [
            "/token/../secret",
            "/token/%2e%2e/secret",
            "/token/..\\secret",
            "http://evil.test/token/",
        ] {
            assert!(parse_request(&request(path, ""), "127.0.0.1:43123").is_err());
        }
        for path in ["/wrong/", "/token", "/tokenx/", "/tok/"] {
            assert_eq!(route(&state, "token", path).status, 404);
        }
        assert_eq!(
            route(&state, "token", "/token/translation-models.json").status,
            404
        );
        assert_eq!(route(&state, "token", "/token/../../secret").status, 404);
        assert_eq!(
            route(
                &state,
                "token",
                &format!("/token/models/{}.bin", "0".repeat(64))
            )
            .status,
            404
        );
        let hash = state.registry.files.keys().next().unwrap();
        assert_eq!(
            route(&state, "token", &format!("/token/models/{hash}.bin")).status,
            409
        );
        let index = route(&state, "token", "/token/");
        assert_eq!(index.status, 200);
        assert!(std::str::from_utf8(&index.body)
            .unwrap()
            .contains("engine.mjs"));
    }
}
