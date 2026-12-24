//! otpeek-sync: pluggable encrypted-blob sync — SyncBackend trait, merge engine,
//! WebDAV backend. See docs/ARCHITECTURE.md §6 (frozen contract).

use otpeek_core::{OtpAccount, OtpFolder};
use otpeek_vault::{Vault, VaultError, VaultPayload};
use thiserror::Error;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteBlob {
    pub data: Vec<u8>,
    pub etag: Option<String>,
}

#[derive(Debug, Error)]
pub enum SyncError {
    #[error("sync not configured")]
    NotConfigured,
    #[error("network error: {0}")]
    Network(String),
    #[error("auth error: {0}")]
    Auth(String),
    #[error("remote changed concurrently")]
    Conflict,
    #[error("backend error: {0}")]
    Backend(String),
    #[error(transparent)]
    Vault(#[from] VaultError),
}

/// Backends move opaque encrypted bytes; they never see plaintext.
/// Blocking by design (FFI-friendly); platforms bridge async natively.
pub trait SyncBackend: Send + Sync {
    /// `None` = no remote vault exists yet.
    fn fetch(&self) -> Result<Option<RemoteBlob>, SyncError>;
    /// `if_match`: Some(etag) → fail with `Conflict` if remote changed;
    /// None → create-only (fail with `Conflict` if a blob already exists).
    /// Returns the new etag.
    fn store(&self, data: Vec<u8>, if_match: Option<String>) -> Result<String, SyncError>;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SyncOutcome {
    pub pushed: bool,
    pub pulled: bool,
    pub merged_changes: u32,
}

pub struct SyncEngine;

const MAX_ATTEMPTS: u32 = 3;

impl SyncEngine {
    /// Fetch, decrypt and merge into a staged vault, then conditionally store it.
    /// Publish the staged result to `local` only after a successful store.
    pub fn sync(
        local: &mut Vault,
        backend: &dyn SyncBackend,
        now_ms: i64,
    ) -> Result<SyncOutcome, SyncError> {
        for _ in 0..MAX_ATTEMPTS {
            let mut candidate = local.clone();
            let (if_match, pulled, merged_changes) = match backend.fetch()? {
                None => (None, false, 0),
                Some(blob) => {
                    let etag = blob.etag.filter(|tag| !tag.is_empty()).ok_or_else(|| {
                        SyncError::Backend("remote vault has no ETag for conditional update".into())
                    })?;
                    let remote = local.open_peer(&blob.data)?;
                    let (merged, changes) = Self::merge(local.payload(), remote.payload());
                    *candidate.payload_mut() = merged;
                    let rewrapped = candidate.merge_password_wrap(&remote)?;
                    (Some(etag), rewrapped || changes > 0, changes)
                }
            };
            let bytes = candidate.to_bytes(now_ms)?;
            match backend.store(bytes, if_match) {
                Ok(_) => {
                    *local = candidate;
                    return Ok(SyncOutcome {
                        pushed: true,
                        pulled,
                        merged_changes,
                    });
                }
                Err(SyncError::Conflict) => continue,
                Err(e) => return Err(e),
            }
        }
        Err(SyncError::Conflict)
    }

    /// Pure merge per docs/ARCHITECTURE.md §6.2 (LWW by updated_at, tombstone
    /// tiebreak, HOTP counter = max). Returns (merged, changed-entity count).
    pub fn merge(local: &VaultPayload, remote: &VaultPayload) -> (VaultPayload, u32) {
        let mut merged = VaultPayload {
            accounts: merge_accounts(&local.accounts, &remote.accounts),
            folders: merge_folders(&local.folders, &remote.folders),
        };
        leave_missing_folders(&mut merged);
        let changes = count_changes(&local.accounts, &merged.accounts, |a| &a.id)
            + count_changes(&local.folders, &merged.folders, |f| &f.id);
        merged.compact_tombstones();
        (merged, changes)
    }
}

// ---------------------------------------------------------------------------
// Merge internals
// ---------------------------------------------------------------------------

/// Deterministic per-entity merge, matched by id. `winner` picks between two
/// entities present on both sides. Order-independent (commutative in content).
fn merge_entities<T, F>(local: &[T], remote: &[T], id_of: impl Fn(&T) -> &str, winner: F) -> Vec<T>
where
    T: Clone,
    F: Fn(&T, &T) -> T,
{
    use std::collections::BTreeMap;
    let local_map: BTreeMap<&str, &T> = local.iter().map(|e| (id_of(e), e)).collect();
    let remote_map: BTreeMap<&str, &T> = remote.iter().map(|e| (id_of(e), e)).collect();

    // Union of ids in a deterministic (sorted) order.
    let mut ids: Vec<&str> = local_map.keys().copied().collect();
    for k in remote_map.keys() {
        if !local_map.contains_key(k) {
            ids.push(k);
        }
    }
    ids.sort_unstable();

    let mut out = Vec::with_capacity(ids.len());
    for id in ids {
        let chosen = match (local_map.get(id), remote_map.get(id)) {
            (Some(l), Some(r)) => winner(l, r),
            (Some(l), None) => (*l).clone(),
            (None, Some(r)) => (*r).clone(),
            (None, None) => unreachable!(),
        };
        out.push(chosen);
    }
    out
}

/// Entities that are new or modified compared with the local side.
fn count_changes<T: PartialEq>(local: &[T], merged: &[T], id_of: impl Fn(&T) -> &str) -> u32 {
    let local: std::collections::HashMap<&str, &T> = local.iter().map(|e| (id_of(e), e)).collect();
    merged
        .iter()
        .filter(|e| local.get(id_of(e)) != Some(e))
        .count() as u32
}

/// One device can move an account into a folder that another one deletes. The apps list
/// accounts by folder, so such an account would seem to be gone.
fn leave_missing_folders(payload: &mut VaultPayload) {
    let folders: std::collections::HashSet<&str> = payload
        .folders
        .iter()
        .filter(|f| f.deleted_at.is_none())
        .map(|f| f.id.as_str())
        .collect();
    for account in &mut payload.accounts {
        if account
            .folder_id
            .as_deref()
            .is_some_and(|id| !folders.contains(id))
        {
            account.folder_id = None;
        }
    }
}

fn merge_accounts(local: &[OtpAccount], remote: &[OtpAccount]) -> Vec<OtpAccount> {
    merge_entities(
        local,
        remote,
        |a| a.id.as_str(),
        |l, r| {
            let mut winner = pick(
                l,
                r,
                l.updated_at,
                r.updated_at,
                l.deleted_at.is_some(),
                r.deleted_at.is_some(),
            )
            .clone();
            // A HOTP counter never regresses regardless of the LWW winner, but a new
            // secret starts its own count. Tombstones have no secret to compare.
            let deleted = l.deleted_at.is_some() || r.deleted_at.is_some();
            if deleted || l.secret == r.secret {
                winner.counter = l.counter.max(r.counter);
            }
            winner
        },
    )
}

fn merge_folders(local: &[OtpFolder], remote: &[OtpFolder]) -> Vec<OtpFolder> {
    merge_entities(
        local,
        remote,
        |f| f.id.as_str(),
        |l, r| {
            pick(
                l,
                r,
                l.updated_at,
                r.updated_at,
                l.deleted_at.is_some(),
                r.deleted_at.is_some(),
            )
            .clone()
        },
    )
}

/// LWW winner selection (§6.2): greater `updated_at`; tie → deleted side wins;
/// still tied → a content-based deterministic, order-independent tiebreak.
fn pick<'a, T: serde::Serialize>(
    local: &'a T,
    remote: &'a T,
    local_updated: i64,
    remote_updated: i64,
    local_deleted: bool,
    remote_deleted: bool,
) -> &'a T {
    if local_updated > remote_updated {
        return local;
    }
    if remote_updated > local_updated {
        return remote;
    }
    // Tie on updated_at → the tombstoned side wins.
    if local_deleted != remote_deleted {
        return if local_deleted { local } else { remote };
    }
    // Fully tied → deterministic, commutative content comparison.
    let ls = serde_json::to_string(local).unwrap_or_default();
    let rs = serde_json::to_string(remote).unwrap_or_default();
    if rs > ls {
        remote
    } else {
        local
    }
}

// ---------------------------------------------------------------------------
// WebDAV backend
// ---------------------------------------------------------------------------

#[cfg(feature = "webdav")]
pub mod webdav {
    use super::{RemoteBlob, SyncBackend, SyncError};
    use base64::engine::general_purpose::STANDARD as B64;
    use base64::Engine;
    use std::time::Duration;

    /// Single-file WebDAV backend (ETag / If-Match optimistic concurrency, Basic auth).
    pub struct WebDavBackend {
        agent: ureq::Agent,
        url: String,
        username: String,
        password: String,
    }

    /// Build an HTTP Basic `Authorization` header value.
    pub(crate) fn basic_auth_header(username: &str, password: &str) -> String {
        format!("Basic {}", B64.encode(format!("{username}:{password}")))
    }

    /// `Transport`'s own message starts with the whole request URL, whose path or
    /// query may carry an access token, so keep only the server's address.
    fn network_error(transport: &ureq::Transport) -> SyncError {
        let mut message = String::new();
        if let Some(url) = transport.url() {
            let host = url.host_str().unwrap_or_default();
            message = match url.port() {
                Some(port) => format!("{host}:{port}: "),
                None => format!("{host}: "),
            };
        }
        message.push_str(&transport.kind().to_string());
        if let Some(detail) = transport.message() {
            message = format!("{message}: {detail}");
        }
        if let Some(source) = std::error::Error::source(transport) {
            message = format!("{message}: {source}");
        }
        SyncError::Network(message)
    }

    fn is_strong_etag(tag: &str) -> bool {
        tag.strip_prefix('"')
            .and_then(|tag| tag.strip_suffix('"'))
            .is_some_and(|opaque| {
                opaque
                    .bytes()
                    .all(|byte| byte == 0x21 || (0x23..=0x7e).contains(&byte) || byte >= 0x80)
            })
    }

    /// Trust the bundled public roots plus the OS certificate store, like the Apple and
    /// Windows apps' own HTTP stacks do. When `SSL_CERT_FILE` or `SSL_CERT_DIR` is set,
    /// rustls-native-certs reads those instead of the OS store. A self-hosted
    /// server signed by a private CA the user installed then works from the CLI too, and a
    /// machine without a CA bundle still reaches public servers.
    fn tls_config() -> std::sync::Arc<rustls::ClientConfig> {
        static CONFIG: std::sync::OnceLock<std::sync::Arc<rustls::ClientConfig>> =
            std::sync::OnceLock::new();
        CONFIG
            .get_or_init(|| {
                let config = rustls::ClientConfig::builder_with_provider(
                    rustls::crypto::ring::default_provider().into(),
                )
                .with_protocol_versions(&[&rustls::version::TLS12, &rustls::version::TLS13])
                .expect("ring supports TLS 1.2 and 1.3")
                .with_root_certificates(root_store())
                .with_no_client_auth();
                std::sync::Arc::new(config)
            })
            .clone()
    }

    fn root_store() -> rustls::RootCertStore {
        let mut roots = rustls::RootCertStore {
            roots: webpki_roots::TLS_SERVER_ROOTS.to_vec(),
        };
        // Unreadable or missing OS certificates are not fatal; the bundled roots remain.
        roots.add_parsable_certificates(rustls_native_certs::load_native_certs().certs);
        roots
    }

    impl WebDavBackend {
        /// `url` points at the vault file itself, e.g.
        /// https://host/remote.php/dav/files/me/otpeek-vault.otpvault
        pub fn new(url: String, username: String, password: String) -> Self {
            Self {
                agent: Self::agent_builder().build(),
                url,
                username,
                password,
            }
        }

        fn agent_builder() -> ureq::AgentBuilder {
            ureq::AgentBuilder::new()
                .tls_config(tls_config())
                .https_only(true)
                .redirects(0)
                .timeout_connect(Duration::from_secs(10))
                .timeout(Duration::from_secs(30))
        }

        /// Validate the endpoint before prompting for or sending credentials.
        pub fn validate_url(url: &str) -> Result<(), SyncError> {
            Self::validate_request_url(&ureq::get(url))
        }

        fn validate_request_url(request: &ureq::Request) -> Result<(), SyncError> {
            let parsed = request
                .request_url()
                .map_err(|_| SyncError::Backend("invalid WebDAV URL".into()))?;
            let url = parsed.as_url();
            if url.scheme() != "https" || !url.username().is_empty() || url.password().is_some() {
                return Err(SyncError::Backend(
                    "WebDAV requires an HTTPS URL without embedded credentials".into(),
                ));
            }
            if url.fragment().is_some() {
                return Err(SyncError::Backend(
                    "WebDAV URL cannot contain a fragment".into(),
                ));
            }
            Ok(())
        }

        fn auth(&self) -> String {
            basic_auth_header(&self.username, &self.password)
        }
    }

    impl SyncBackend for WebDavBackend {
        fn fetch(&self) -> Result<Option<RemoteBlob>, SyncError> {
            let request = self.agent.get(&self.url);
            Self::validate_request_url(&request)?;
            let resp = request.set("Authorization", &self.auth()).call();
            match resp {
                Ok(r) if r.status() == 200 => {
                    let etag = r.header("ETag").map(|s| s.to_string());
                    let data =
                        otpeek_vault::read_vault_reader(r.into_reader()).map_err(|e| match e {
                            otpeek_vault::VaultError::Io(msg) => SyncError::Network(msg),
                            other => SyncError::Vault(other),
                        })?;
                    Ok(Some(RemoteBlob { data, etag }))
                }
                Ok(r) => Err(SyncError::Backend(format!("http {}", r.status()))),
                Err(ureq::Error::Status(404, _)) | Err(ureq::Error::Status(410, _)) => Ok(None),
                Err(ureq::Error::Status(401, _)) | Err(ureq::Error::Status(403, _)) => {
                    Err(SyncError::Auth("unauthorized".into()))
                }
                Err(ureq::Error::Status(code, _)) => {
                    Err(SyncError::Backend(format!("http {code}")))
                }
                Err(ureq::Error::Transport(t)) => Err(network_error(&t)),
            }
        }

        fn store(&self, data: Vec<u8>, if_match: Option<String>) -> Result<String, SyncError> {
            let request = self.agent.put(&self.url);
            Self::validate_request_url(&request)?;
            if data.len() > otpeek_vault::MAX_VAULT_BYTES {
                return Err(SyncError::Backend("vault exceeds the size limit".into()));
            }
            let mut req = request.set("Authorization", &self.auth());
            match &if_match {
                Some(etag) if is_strong_etag(etag) => {
                    req = req.set("If-Match", etag);
                }
                Some(_) => {
                    return Err(SyncError::Backend(
                        "WebDAV requires a strong ETag for conditional update".into(),
                    ))
                }
                None => req = req.set("If-None-Match", "*"),
            }
            match req.send_bytes(&data) {
                Ok(r) if matches!(r.status(), 200 | 201 | 204) => {
                    Ok(r.header("ETag").map(|s| s.to_string()).unwrap_or_default())
                }
                Ok(r) => Err(SyncError::Backend(format!("http {}", r.status()))),
                Err(ureq::Error::Status(412, _)) => Err(SyncError::Conflict),
                Err(ureq::Error::Status(401, _)) | Err(ureq::Error::Status(403, _)) => {
                    Err(SyncError::Auth("unauthorized".into()))
                }
                Err(ureq::Error::Status(code, _)) => {
                    Err(SyncError::Backend(format!("http {code}")))
                }
                Err(ureq::Error::Transport(t)) => Err(network_error(&t)),
            }
        }
    }

    #[cfg(test)]
    mod tests {
        use super::*;

        #[test]
        fn root_store_always_includes_the_bundled_public_roots() {
            // OS certificates only add to the bundled roots; a machine without a CA bundle
            // still reaches public servers.
            assert!(root_store().len() >= webpki_roots::TLS_SERVER_ROOTS.len());
            let _ = tls_config(); // builds with the ring provider
        }

        #[test]
        fn basic_auth_is_base64_user_colon_pass() {
            // "me:secret" => "bWU6c2VjcmV0"
            assert_eq!(basic_auth_header("me", "secret"), "Basic bWU6c2VjcmV0");
        }

        #[test]
        fn cleartext_requests_are_rejected() {
            let url = "http://example.invalid/vault".to_string();
            assert!(WebDavBackend::validate_url(&url).is_err());
            let backend = WebDavBackend::new(url, "user".into(), "password".into());
            assert!(matches!(backend.fetch(), Err(SyncError::Backend(_))));
            assert!(matches!(
                backend.store(vec![], None),
                Err(SyncError::Backend(_))
            ));
            assert!(WebDavBackend::validate_url("https://example.invalid/vault").is_ok());
            assert!(WebDavBackend::validate_url("https://user@example.invalid/vault").is_err());
            assert!(WebDavBackend::validate_url("https://example.invalid/vault#fragment").is_err());
        }

        #[test]
        fn network_errors_leave_out_the_url_path_and_query() {
            // Nothing listens on port 1.
            let url = "https://127.0.0.1:1/s/path-token/vault?token=query-token";
            let backend = WebDavBackend::new(url.into(), "user".into(), "password".into());
            for err in [
                backend.fetch().unwrap_err(),
                backend.store(vec![], None).unwrap_err(),
            ] {
                let text = err.to_string();
                assert!(text.contains("127.0.0.1:1"), "{text}");
                assert!(!text.contains("token"), "{text}");
            }
        }

        #[test]
        fn conditional_update_requires_a_single_strong_etag() {
            assert!(is_strong_etag(r#""revision-1""#));
            assert!(!is_strong_etag(r#"W/"revision-1""#));
            assert!(!is_strong_etag(""));
        }

        /// Skips TLS so an https URL reaches a plain loopback server.
        struct PlainText;
        impl ureq::TlsConnector for PlainText {
            #[allow(clippy::result_large_err)]
            fn connect(
                &self,
                _: &str,
                io: Box<dyn ureq::ReadWrite>,
            ) -> Result<Box<dyn ureq::ReadWrite>, ureq::Error> {
                Ok(io)
            }
        }

        /// Runs `call` against a server that gives one answer; returns the request too.
        fn exchange<T>(
            answer: &'static str,
            call: impl FnOnce(&WebDavBackend) -> T,
        ) -> (T, String) {
            use std::io::{Read, Write};
            let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
            let address = listener.local_addr().unwrap();
            let server = std::thread::spawn(move || {
                let (mut stream, _) = listener.accept().unwrap();
                stream
                    .set_read_timeout(Some(Duration::from_secs(5)))
                    .unwrap();
                let mut request = Vec::new();
                let mut byte = [0u8; 1];
                while !request.ends_with(b"\r\n\r\n") {
                    stream.read_exact(&mut byte).unwrap();
                    request.push(byte[0]);
                }
                let head = String::from_utf8(request).unwrap();
                let length = head
                    .lines()
                    .find_map(|l| {
                        l.to_ascii_lowercase()
                            .strip_prefix("content-length:")?
                            .trim()
                            .parse()
                            .ok()
                    })
                    .unwrap_or(0usize);
                stream.read_exact(&mut vec![0; length]).unwrap();
                stream.write_all(answer.as_bytes()).unwrap();
                head
            });
            let mut backend = WebDavBackend::new(
                "https://dav.example.test/vault.otpvault".into(),
                "me".into(),
                "secret".into(),
            );
            backend.agent = WebDavBackend::agent_builder()
                .tls_connector(std::sync::Arc::new(PlainText))
                .resolver(move |host: &str| {
                    assert_eq!(
                        host, "dav.example.test:443",
                        "only the configured host is contacted"
                    );
                    Ok(vec![address])
                })
                .build();
            let result = call(&backend);
            (result, server.join().unwrap())
        }

        #[test]
        fn store_never_overwrites_an_unseen_remote_vault() {
            const CREATED: &str = "HTTP/1.1 201 Created\r\nETag: \"r2\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            const CHANGED: &str = "HTTP/1.1 412 Precondition Failed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";

            let (result, request) = exchange(CREATED, |b| b.store(vec![1, 2, 3], None));
            assert_eq!(result.unwrap(), "\"r2\"");
            assert!(request.starts_with("PUT /vault.otpvault "), "{request}");
            assert!(request.contains("If-None-Match: *\r\n"), "{request}");
            assert!(
                request.contains("Authorization: Basic bWU6c2VjcmV0\r\n"),
                "{request}"
            );

            let (result, request) = exchange(CHANGED, |b| b.store(vec![1], Some("\"r1\"".into())));
            assert!(matches!(result, Err(SyncError::Conflict)), "{result:?}");
            assert!(request.contains("If-Match: \"r1\"\r\n"), "{request}");
        }

        #[test]
        fn only_a_missing_file_means_there_is_no_remote_vault() {
            const MISSING: &str =
                "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            const BROKEN: &str =
                "HTTP/1.1 503 Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            const DENIED: &str =
                "HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
            const MOVED: &str = "HTTP/1.1 302 Found\r\nLocation: https://other.example.test/x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";

            assert!(matches!(exchange(MISSING, |b| b.fetch()).0, Ok(None)));
            assert!(matches!(
                exchange(BROKEN, |b| b.fetch()).0,
                Err(SyncError::Backend(_))
            ));
            assert!(matches!(
                exchange(DENIED, |b| b.fetch()).0,
                Err(SyncError::Auth(_))
            ));
            // Not followed: a second lookup would fail the resolver's assertion.
            assert!(matches!(
                exchange(MOVED, |b| b.fetch()).0,
                Err(SyncError::Backend(_))
            ));
        }
    }
}
