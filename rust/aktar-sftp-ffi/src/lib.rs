//! Swift's way into Aktar's Rust cores, through UniFFI: the SFTP and SCP
//! core (`aktar_sftp_core`), the FTP and FTPS core (`aktar_ftp_core`) and
//! the GIF encoder (`aktar_gif_core`, `GifWriter`), exact copies of
//! getaktar/desktop's crates/sftp-core, crates/ftp-core and crates/gif-core.
//! Each client and its operations are async methods, the pure helpers
//! (paths, keys, host keys) functions, and the cores' errors `SftpError`
//! (SFTP and SCP) and `FtpError` (FTP and FTPS), which the app words itself
//! (Storage/SFTPBackend.swift, FTPBackend.swift). Progress (`SftpProgress`)
//! and cancelling (`SftpCancel`) are the same objects for every client.
//!
//! One library for both cores: two Rust static libraries would each carry
//! a Tokio runtime and the Rust standard library, and clash on symbols.
//!
//! Every async call runs on this library's own Tokio runtime, so the
//! connection pool, its idle timers and keepalives live there whatever
//! thread Swift awaits from. Nothing here is Mac-only: the same crate
//! builds for iOS (aarch64-apple-ios, aarch64-apple-ios-sim).

use std::future::Future;
use std::path::PathBuf;
use std::sync::{Arc, LazyLock, Mutex};

use aktar_ftp_core as ftp;
use aktar_gif_core as gif;
use aktar_sftp_core as core;
use aktar_sftp_core::scp;

uniffi::setup_scaffolding!();

static RUNTIME: LazyLock<tokio::runtime::Runtime> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .thread_name("aktar-sftp")
        .enable_all()
        .build()
        .expect("the SFTP runtime")
});

/// Runs `future` on the runtime and waits for it from any executor.
async fn on_runtime<T: Send + 'static>(future: impl Future<Output = Result<T, SftpError>> + Send + 'static) -> Result<T, SftpError> {
    match RUNTIME.spawn(future).await {
        Ok(result) => result,
        Err(error) => Err(SftpError::Other { message: format!("The SFTP task failed: {error}") }),
    }
}

// MARK: - Errors

/// The core's `Error`, field for field (see its documentation).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum SftpError {
    InvalidEndpoint,
    FolderHasParent,
    InvalidName { name: String },
    AuthFailed,
    KeyPassphrase,
    UnsupportedKey { name: String },
    UnreadableKey,
    UnreadableHostKey,
    HostKeyChanged { stored: Option<String>, seen: Option<String> },
    PermissionDenied,
    FolderNotFound { path: String },
    FileNotFound,
    FileInTheWay { folder: String },
    Refused { host: String },
    Timeout { host: String },
    HostNotFound { host: String },
    NoCommonAlgorithm { host: String, detail: String },
    NoSftp,
    /// SCP: the server has no `scp`.
    NoScp,
    /// SCP: Test Connection's `scp -t` refused the folder (with its message).
    ScpFolderRefused { message: String },
    /// SCP: `scp` or a command answered with this error.
    ScpAnswered { message: String },
    /// SCP: the server doesn't run shell commands (delete, info, only-if-new).
    NoCommands,
    NoServerKey,
    Dropped { message: String },
    ServerTimeout,
    OutOfSpace,
    ServerAnswered { message: String },
    TooLarge,
    AlreadyExists,
    Cancelled,
    Local { message: String },
    Other { message: String },
}

impl std::fmt::Display for SftpError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for SftpError {}

impl From<core::Error> for SftpError {
    fn from(error: core::Error) -> Self {
        use core::Error as E;
        match error {
            E::InvalidEndpoint => Self::InvalidEndpoint,
            E::FolderHasParent => Self::FolderHasParent,
            E::InvalidName(name) => Self::InvalidName { name },
            E::AuthFailed => Self::AuthFailed,
            E::KeyPassphrase => Self::KeyPassphrase,
            E::UnsupportedKey(name) => Self::UnsupportedKey { name },
            E::UnreadableKey => Self::UnreadableKey,
            E::UnreadableHostKey => Self::UnreadableHostKey,
            E::HostKeyChanged { stored, seen } => Self::HostKeyChanged { stored, seen },
            E::PermissionDenied => Self::PermissionDenied,
            E::FolderNotFound(path) => Self::FolderNotFound { path },
            E::FileNotFound => Self::FileNotFound,
            E::FileInTheWay(folder) => Self::FileInTheWay { folder },
            E::Refused { host } => Self::Refused { host },
            E::Timeout { host } => Self::Timeout { host },
            E::HostNotFound { host } => Self::HostNotFound { host },
            E::NoCommonAlgorithm { host, detail } => Self::NoCommonAlgorithm { host, detail },
            E::NoSftp => Self::NoSftp,
            E::NoScp => Self::NoScp,
            E::ScpFolderRefused(message) => Self::ScpFolderRefused { message },
            E::ScpAnswered(message) => Self::ScpAnswered { message },
            E::NoCommands => Self::NoCommands,
            E::NoServerKey => Self::NoServerKey,
            E::Dropped(message) => Self::Dropped { message },
            E::ServerTimeout => Self::ServerTimeout,
            E::OutOfSpace => Self::OutOfSpace,
            E::ServerAnswered(message) => Self::ServerAnswered { message },
            E::TooLarge => Self::TooLarge,
            E::AlreadyExists => Self::AlreadyExists,
            E::Cancelled => Self::Cancelled,
            E::Local(message) => Self::Local { message },
            E::Other(message) => Self::Other { message },
        }
    }
}

// MARK: - Records and callbacks

/// Where and how to connect; see `core::ClientConfig`.
#[derive(Debug, Clone, uniffi::Record)]
pub struct SftpConfig {
    pub endpoint: String,
    pub folder: String,
    pub user: String,
    pub secret: String,
    pub key_passphrase: Option<String>,
    pub host_key: Option<String>,
    pub trust_id: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SftpEndpoint {
    pub host: String,
    pub port: u16,
}

/// A folder's entry; `last_modified_ms` is Unix milliseconds.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SftpEntry {
    pub name: String,
    pub is_folder: bool,
    pub size: i64,
    pub last_modified_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SftpFileInfo {
    pub size: i64,
    pub last_modified_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SftpSmallFile {
    pub data: Vec<u8>,
    pub last_modified_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SftpKeyInfo {
    pub algorithm: String,
    pub encrypted: bool,
}

/// Told how an upload goes (implemented in Swift).
#[uniffi::export(with_foreign)]
pub trait SftpProgress: Send + Sync {
    /// The file's size, again on each try.
    fn start(&self, total: u64);
    /// Bytes sent since the last call.
    fn advance(&self, bytes: u64);
}

/// Told the host key (OpenSSH format) a destination without one trusted
/// on its first connection (implemented in Swift).
#[uniffi::export(with_foreign)]
pub trait SftpHostKeyListener: Send + Sync {
    fn learned(&self, host_key: String);
}

struct ProgressBridge(Arc<dyn SftpProgress>);

impl core::Progress for ProgressBridge {
    fn start(&self, total: u64) {
        self.0.start(total);
    }

    fn advance(&self, bytes: u64) {
        self.0.advance(bytes);
    }
}

impl ftp::Progress for ProgressBridge {
    fn start(&self, total: u64) {
        self.0.start(total);
    }

    fn advance(&self, bytes: u64) {
        self.0.advance(bytes);
    }
}

/// Cancels an upload or download it was given, on any client (SFTP, SCP,
/// FTP): it ends with `Cancelled`, and an upload's part file is removed.
#[derive(Debug, Default, uniffi::Object)]
pub struct SftpCancel {
    sftp: Arc<core::CancelToken>,
    ftp: Arc<ftp::CancelToken>,
}

#[uniffi::export]
impl SftpCancel {
    #[uniffi::constructor]
    pub fn new() -> Self {
        Self::default()
    }

    pub fn cancel(&self) {
        self.sftp.cancel();
        self.ftp.cancel();
    }
}

// MARK: - Test Connection

/// Test Connection's own connection, signed in, with the test file
/// written (when `writable`); `finish` deletes it and closes.
#[derive(uniffi::Object)]
pub struct SftpTestSession {
    session: Mutex<Option<core::TestSession>>,
    host_key: String,
    fingerprint: String,
    writable: bool,
    test_key: String,
}

#[uniffi::export]
impl SftpTestSession {
    pub fn host_key(&self) -> String {
        self.host_key.clone()
    }

    pub fn fingerprint(&self) -> String {
        self.fingerprint.clone()
    }

    pub fn writable(&self) -> bool {
        self.writable
    }

    /// The test file's key under the folder.
    pub fn test_key(&self) -> String {
        self.test_key.clone()
    }

    pub async fn finish(&self) {
        let Some(session) = self.session.lock().unwrap().take() else { return };
        let _ = on_runtime(async move {
            session.finish().await;
            Ok(())
        })
        .await;
    }
}

// MARK: - Client

/// One SFTP destination; cheap to make, connections come from the core's
/// shared pool.
#[derive(uniffi::Object)]
pub struct SftpClient(Arc<core::Client>);

#[uniffi::export]
impl SftpClient {
    /// Refuses a server or folder that can't be right before anything is
    /// sent.
    #[uniffi::constructor]
    pub fn new(config: SftpConfig, listener: Option<Arc<dyn SftpHostKeyListener>>) -> Result<Self, SftpError> {
        let mut client = core::Client::new(core::ClientConfig {
            endpoint: config.endpoint,
            folder: config.folder,
            user: config.user,
            secret: config.secret,
            key_passphrase: config.key_passphrase,
            host_key: config.host_key,
            trust_id: config.trust_id,
        })?;
        if let Some(listener) = listener {
            client = client.with_host_key_listener(move |key| listener.learned(key.to_string()));
        }
        Ok(Self(Arc::new(client)))
    }

    pub fn host(&self) -> String {
        self.0.host().to_string()
    }

    pub fn port(&self) -> u16 {
        self.0.port()
    }

    /// `host`, or `host:port` when the port isn't 22.
    pub fn display_host(&self) -> String {
        self.0.display_host()
    }

    /// The base folder as paths are made from it.
    pub fn base(&self) -> String {
        self.0.base().to_string()
    }

    /// A fresh connection, signed in, with the folder looked at and a test
    /// file written. A server with another key than the stored one is
    /// `SftpError::HostKeyChanged` with the key it shows, and isn't signed
    /// in to.
    pub async fn test_connection(&self) -> Result<Arc<SftpTestSession>, SftpError> {
        let client = self.0.clone();
        let outcome = on_runtime(async move { Ok(client.test_connection().await?) }).await?;
        match outcome {
            core::TestOutcome::HostKeyChanged { stored, seen } => Err(SftpError::HostKeyChanged { stored, seen }),
            core::TestOutcome::Connected(session) => Ok(Arc::new(SftpTestSession {
                host_key: session.host_key.clone(),
                fingerprint: session.fingerprint.clone(),
                writable: session.writable,
                test_key: session.test_key.clone(),
                session: Mutex::new(Some(session)),
            })),
        }
    }

    /// Uploads the local file at `path` to `key` through a part file;
    /// returns its size.
    pub async fn upload(&self, path: String, key: String, only_if_new: bool, progress: Option<Arc<dyn SftpProgress>>, cancel: Option<Arc<SftpCancel>>) -> Result<u64, SftpError> {
        let client = self.0.clone();
        on_runtime(async move {
            let progress = progress.map(|progress| Arc::new(ProgressBridge(progress)) as Arc<dyn core::Progress>);
            let token = cancel.map(|cancel| cancel.sftp.clone());
            Ok(client.upload(&PathBuf::from(path), &key, progress, only_if_new, token.as_deref()).await?)
        })
        .await
    }

    pub async fn put_bytes(&self, key: String, data: Vec<u8>) -> Result<(), SftpError> {
        let client = self.0.clone();
        on_runtime(async move { Ok(client.put_bytes(&key, &data).await?) }).await
    }

    /// None when there's no such file; over `max_bytes` is `TooLarge`.
    pub async fn get_small(&self, key: String, max_bytes: u64) -> Result<Option<SftpSmallFile>, SftpError> {
        let client = self.0.clone();
        on_runtime(async move {
            let file = client.get_small(&key, max_bytes).await?;
            Ok(file.map(|(data, last_modified_ms)| SftpSmallFile { data, last_modified_ms }))
        })
        .await
    }

    /// Downloads to the local `path`; false when there's no such file.
    pub async fn download(&self, key: String, path: String, max_bytes: u64, cancel: Option<Arc<SftpCancel>>) -> Result<bool, SftpError> {
        let client = self.0.clone();
        on_runtime(async move {
            let token = cancel.map(|cancel| cancel.sftp.clone());
            Ok(client.download(&key, &PathBuf::from(path), max_bytes, token.as_deref()).await?)
        })
        .await
    }

    pub async fn delete(&self, key: String) -> Result<(), SftpError> {
        let client = self.0.clone();
        on_runtime(async move { Ok(client.delete(&key).await?) }).await
    }

    pub async fn info(&self, key: String) -> Result<Option<SftpFileInfo>, SftpError> {
        let client = self.0.clone();
        on_runtime(async move {
            let info = client.info(&key).await?;
            Ok(info.map(|info| SftpFileInfo { size: info.size, last_modified_ms: info.last_modified }))
        })
        .await
    }

    /// The folder `prefix`'s entries; a missing folder is `FolderNotFound`.
    pub async fn list(&self, prefix: String) -> Result<Vec<SftpEntry>, SftpError> {
        let client = self.0.clone();
        on_runtime(async move {
            let entries = client.list(&prefix).await?;
            Ok(entries
                .into_iter()
                .map(|entry| SftpEntry { name: entry.name, is_folder: entry.is_folder, size: entry.size, last_modified_ms: entry.last_modified })
                .collect())
        })
        .await
    }

    pub async fn copy(&self, source: String, destination: String) -> Result<(), SftpError> {
        let client = self.0.clone();
        on_runtime(async move { Ok(client.copy(&source, &destination).await?) }).await
    }

    pub async fn rename(&self, source: String, destination: String) -> Result<(), SftpError> {
        let client = self.0.clone();
        on_runtime(async move { Ok(client.rename(&source, &destination).await?) }).await
    }

    pub async fn create_folder(&self, prefix: String) -> Result<(), SftpError> {
        let client = self.0.clone();
        on_runtime(async move { Ok(client.create_folder(&prefix).await?) }).await
    }
}

// MARK: - Helpers

#[uniffi::export]
pub fn sftp_parse_endpoint(endpoint: String) -> Result<SftpEndpoint, SftpError> {
    let (host, port) = core::parse_endpoint(&endpoint)?;
    Ok(SftpEndpoint { host, port })
}

#[uniffi::export]
pub fn sftp_normalize_folder(folder: String) -> Result<String, SftpError> {
    Ok(core::normalize_folder(&folder)?)
}

#[uniffi::export]
pub fn sftp_remote_path(base: String, key: String) -> Result<String, SftpError> {
    Ok(core::remote_path(&base, &key)?)
}

#[uniffi::export]
pub fn sftp_part_path(path: String) -> String {
    core::part_path(&path)
}

#[uniffi::export]
pub fn sftp_is_part_file(name: String) -> bool {
    core::is_part_file(&name)
}

/// A stored host key without its comment, or None when it can't be read.
#[uniffi::export]
pub fn sftp_normalize_host_key(host_key: String) -> Option<String> {
    core::normalize_host_key(&host_key)
}

/// `SHA256:...`, as `ssh-keygen -l` prints it.
#[uniffi::export]
pub fn sftp_fingerprint(host_key: String) -> Option<String> {
    core::fingerprint_of(&host_key)
}

#[uniffi::export]
pub fn sftp_same_host_key(a: String, b: String) -> bool {
    core::same_host_key_text(&a, &b)
}

/// The host key learned in this run for a destination (`trust_id`) on
/// `host:port`.
#[uniffi::export]
pub fn sftp_learned_host_key(trust_id: String, host: String, port: u16) -> Option<String> {
    core::learned_host_key(&trust_id, &host, port)
}

/// What a private key is, without its passphrase.
#[uniffi::export]
pub fn sftp_key_info(key: String) -> Result<SftpKeyInfo, SftpError> {
    let info = core::key_info(&key)?;
    Ok(SftpKeyInfo { algorithm: info.algorithm, encrypted: info.encrypted })
}

/// Reads (and decrypts) a private key as a sign-in would; returns its
/// algorithm.
#[uniffi::export]
pub fn sftp_check_private_key(key: String, passphrase: Option<String>) -> Result<String, SftpError> {
    let key = core::decode_private_key(&key, passphrase.as_deref())?;
    Ok(key.algorithm().as_str().to_string())
}

// MARK: - SCP

/// Test Connection's own connection to an SCP destination, signed in,
/// with `scp -t` run in the folder and the test file written in place
/// (when `writable`). `finish` tries `rm` on it, which says whether the
/// server runs commands (`scpCommands`), and closes.
#[derive(uniffi::Object)]
pub struct ScpTestSession {
    session: Mutex<Option<scp::ScpTestSession>>,
    host_key: String,
    fingerprint: String,
    sftp_offered: bool,
    writable: bool,
    write_error: Option<SftpError>,
    test_key: String,
    test_path: String,
}

#[uniffi::export]
impl ScpTestSession {
    pub fn host_key(&self) -> String {
        self.host_key.clone()
    }

    pub fn fingerprint(&self) -> String {
        self.fingerprint.clone()
    }

    /// The server offers SFTP too ("Use SFTP?").
    pub fn sftp_offered(&self) -> bool {
        self.sftp_offered
    }

    pub fn writable(&self) -> bool {
        self.writable
    }

    /// Why the test file couldn't be written (`PermissionDenied` reads as
    /// "can read but can't write").
    pub fn write_error(&self) -> Option<SftpError> {
        self.write_error.clone()
    }

    /// The test file's key under the folder, and its path on the server
    /// (for "The test file stays at <path>").
    pub fn test_key(&self) -> String {
        self.test_key.clone()
    }

    pub fn test_path(&self) -> String {
        self.test_path.clone()
    }

    /// `rm -f -- '<test file>'`: true when the server runs commands (the
    /// test file is gone), false when it doesn't (the file stays). Closes.
    pub async fn finish(&self) -> bool {
        let Some(session) = self.session.lock().unwrap().take() else { return false };
        on_runtime(async move { Ok(session.finish().await) }).await.unwrap_or(false)
    }
}

/// One SCP destination: the SFTP core's connection, host key trust and
/// pool (an SFTP destination on the same server and account shares the
/// connection), with SCP for files and, where `commands`, `mv`, `rm`,
/// `stat` and `mkdir -p`.
#[derive(uniffi::Object)]
pub struct ScpClient(Arc<scp::ScpClient>);

#[uniffi::export]
impl ScpClient {
    /// `commands`: the destination's `scpCommands` (false when missing).
    #[uniffi::constructor]
    pub fn new(config: SftpConfig, commands: bool, listener: Option<Arc<dyn SftpHostKeyListener>>) -> Result<Self, SftpError> {
        let mut client = scp::ScpClient::new(
            core::ClientConfig {
                endpoint: config.endpoint,
                folder: config.folder,
                user: config.user,
                secret: config.secret,
                key_passphrase: config.key_passphrase,
                host_key: config.host_key,
                trust_id: config.trust_id,
            },
            commands,
        )?;
        if let Some(listener) = listener {
            client = client.with_host_key_listener(move |key| listener.learned(key.to_string()));
        }
        Ok(Self(Arc::new(client)))
    }

    pub fn host(&self) -> String {
        self.0.client().host().to_string()
    }

    pub fn port(&self) -> u16 {
        self.0.client().port()
    }

    pub fn display_host(&self) -> String {
        self.0.client().display_host()
    }

    pub fn base(&self) -> String {
        self.0.client().base().to_string()
    }

    pub fn commands(&self) -> bool {
        self.0.commands()
    }

    /// A fresh connection, signed in, with SFTP looked for, `scp -t` run
    /// in the folder and a test file written. A server with another key
    /// than the stored one is `SftpError::HostKeyChanged` and isn't signed
    /// in to; a folder `scp` refuses is `ScpFolderRefused` (or
    /// `FolderNotFound`); no `scp` is `NoScp`.
    pub async fn test_connection(&self) -> Result<Arc<ScpTestSession>, SftpError> {
        let client = self.0.clone();
        let outcome = on_runtime(async move { Ok(client.test_connection().await?) }).await?;
        match outcome {
            scp::ScpTestOutcome::HostKeyChanged { stored, seen } => Err(SftpError::HostKeyChanged { stored, seen }),
            scp::ScpTestOutcome::Connected(session) => Ok(Arc::new(ScpTestSession {
                host_key: session.host_key.clone(),
                fingerprint: session.fingerprint.clone(),
                sftp_offered: session.sftp_offered,
                writable: session.writable,
                write_error: session.write_error.clone().map(SftpError::from),
                test_key: session.test_key.clone(),
                test_path: session.test_path.clone(),
                session: Mutex::new(Some(*session)),
            })),
        }
    }

    /// Uploads the local file at `path` to `key`; returns its size. Without
    /// commands it's written in place, and `only_if_new` is `NoCommands`.
    pub async fn upload(&self, path: String, key: String, only_if_new: bool, progress: Option<Arc<dyn SftpProgress>>, cancel: Option<Arc<SftpCancel>>) -> Result<u64, SftpError> {
        let client = self.0.clone();
        on_runtime(async move {
            let progress = progress.map(|progress| Arc::new(ProgressBridge(progress)) as Arc<dyn core::Progress>);
            let token = cancel.map(|cancel| cancel.sftp.clone());
            Ok(client.upload(&PathBuf::from(path), &key, progress, only_if_new, token.as_deref()).await?)
        })
        .await
    }

    pub async fn put_bytes(&self, key: String, data: Vec<u8>) -> Result<(), SftpError> {
        let client = self.0.clone();
        on_runtime(async move { Ok(client.put_bytes(&key, &data).await?) }).await
    }

    /// None when there's no such file; over `max_bytes` is `TooLarge`.
    /// `last_modified_ms` is always None (SCP doesn't send it).
    pub async fn get_small(&self, key: String, max_bytes: u64) -> Result<Option<SftpSmallFile>, SftpError> {
        let client = self.0.clone();
        on_runtime(async move {
            let data = client.get_small(&key, max_bytes).await?;
            Ok(data.map(|data| SftpSmallFile { data, last_modified_ms: None }))
        })
        .await
    }

    /// Downloads to the local `path`; false when there's no such file.
    pub async fn download(&self, key: String, path: String, max_bytes: u64, cancel: Option<Arc<SftpCancel>>) -> Result<bool, SftpError> {
        let client = self.0.clone();
        on_runtime(async move {
            let token = cancel.map(|cancel| cancel.sftp.clone());
            Ok(client.download(&key, &PathBuf::from(path), max_bytes, token.as_deref()).await?)
        })
        .await
    }

    /// `rm -f` (a folder key: `rmdir` when empty). `NoCommands` without
    /// commands.
    pub async fn delete(&self, key: String) -> Result<(), SftpError> {
        let client = self.0.clone();
        on_runtime(async move { Ok(client.delete(&key).await?) }).await
    }

    /// `stat`. `NoCommands` without commands.
    pub async fn info(&self, key: String) -> Result<Option<SftpFileInfo>, SftpError> {
        let client = self.0.clone();
        on_runtime(async move {
            let info = client.info(&key).await?;
            Ok(info.map(|info| SftpFileInfo { size: info.size, last_modified_ms: info.last_modified }))
        })
        .await
    }

    /// `mkdir -p`. `NoCommands` without commands.
    pub async fn create_folder(&self, prefix: String) -> Result<(), SftpError> {
        let client = self.0.clone();
        on_runtime(async move { Ok(client.create_folder(&prefix).await?) }).await
    }
}

/// `'...'` for a POSIX shell, as SCP's commands quote paths.
#[uniffi::export]
pub fn scp_shell_quote(text: String) -> String {
    scp::shell_quote(&text)
}

// MARK: - FTP and FTPS

/// Runs `future` on the runtime and waits for it from any executor.
async fn on_ftp_runtime<T: Send + 'static>(future: impl Future<Output = Result<T, FtpError>> + Send + 'static) -> Result<T, FtpError> {
    match RUNTIME.spawn(future).await {
        Ok(result) => result,
        Err(error) => Err(FtpError::Other { message: format!("The FTP task failed: {error}") }),
    }
}

/// Plain FTP, explicit FTPS (`AUTH TLS` on the normal port) or implicit
/// FTPS (TLS from the first byte, port 990).
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FtpTlsMode {
    None,
    Explicit,
    Implicit,
}

impl From<FtpTlsMode> for ftp::TlsMode {
    fn from(mode: FtpTlsMode) -> Self {
        match mode {
            FtpTlsMode::None => ftp::TlsMode::None,
            FtpTlsMode::Explicit => ftp::TlsMode::Explicit,
            FtpTlsMode::Implicit => ftp::TlsMode::Implicit,
        }
    }
}

/// Why the system didn't accept a server certificate.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FtpCertificateIssue {
    /// Self-signed, or its issuer isn't trusted.
    UnknownIssuer,
    /// Made for another server name.
    WrongName,
    Expired,
    NotYetValid,
    Revoked,
    Other { message: String },
}

impl From<ftp::CertificateIssue> for FtpCertificateIssue {
    fn from(issue: ftp::CertificateIssue) -> Self {
        use ftp::CertificateIssue as I;
        match issue {
            I::UnknownIssuer => Self::UnknownIssuer,
            I::WrongName => Self::WrongName,
            I::Expired => Self::Expired,
            I::NotYetValid => Self::NotYetValid,
            I::Revoked => Self::Revoked,
            I::Other(message) => Self::Other { message },
        }
    }
}

/// The FTP core's `Error`, field for field (see its documentation).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum FtpError {
    InvalidEndpoint,
    FolderHasParent,
    InvalidName { name: String },
    /// 530: wrong user name or password.
    AuthFailed,
    /// 421 at sign-in.
    TooManyConnections,
    /// An FTPS destination's server refused `AUTH TLS` or `PROT P`.
    NoTls,
    /// The certificate fails the system's check and none is stored: Test
    /// Connection asks to trust `seen` (`SHA256:...`); uploads say "Run
    /// Test Connection to review it."
    CertificateUntrusted { seen: String, issue: FtpCertificateIssue },
    /// Another certificate than the stored one, which fails the check:
    /// refused before `USER`. Test Connection shows both.
    CertificateChanged { stored: String, seen: String, issue: FtpCertificateIssue },
    Tls { message: String },
    PermissionDenied,
    FolderNotFound { path: String },
    FileNotFound,
    Refused { host: String },
    Timeout { host: String },
    HostNotFound { host: String },
    /// 425 or a data connection that couldn't be opened: the address the
    /// server announced and the one used.
    DataConnection { announced: Option<String>, used: Option<String> },
    Dropped { message: String },
    ServerTimeout,
    OutOfSpace,
    ServerAnswered { code: u32, message: String },
    TooLarge,
    AlreadyExists,
    Cancelled,
    Local { message: String },
    Other { message: String },
}

impl std::fmt::Display for FtpError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for FtpError {}

impl From<ftp::Error> for FtpError {
    fn from(error: ftp::Error) -> Self {
        use ftp::Error as E;
        match error {
            E::InvalidEndpoint => Self::InvalidEndpoint,
            E::FolderHasParent => Self::FolderHasParent,
            E::InvalidName(name) => Self::InvalidName { name },
            E::AuthFailed => Self::AuthFailed,
            E::TooManyConnections => Self::TooManyConnections,
            E::NoTls => Self::NoTls,
            E::CertificateUntrusted { seen, issue } => Self::CertificateUntrusted { seen, issue: issue.into() },
            E::CertificateChanged { stored, seen, issue } => Self::CertificateChanged { stored, seen, issue: issue.into() },
            E::Tls(message) => Self::Tls { message },
            E::PermissionDenied => Self::PermissionDenied,
            E::FolderNotFound(path) => Self::FolderNotFound { path },
            E::FileNotFound => Self::FileNotFound,
            E::Refused { host } => Self::Refused { host },
            E::Timeout { host } => Self::Timeout { host },
            E::HostNotFound { host } => Self::HostNotFound { host },
            E::DataConnection { announced, used } => Self::DataConnection { announced, used },
            E::Dropped(message) => Self::Dropped { message },
            E::ServerTimeout => Self::ServerTimeout,
            E::OutOfSpace => Self::OutOfSpace,
            E::ServerAnswered { code, message } => Self::ServerAnswered { code, message },
            E::TooLarge => Self::TooLarge,
            E::AlreadyExists => Self::AlreadyExists,
            E::Cancelled => Self::Cancelled,
            E::Local(message) => Self::Local { message },
            E::Other(message) => Self::Other { message },
        }
    }
}

/// Where and how to connect; see the FTP core's `ClientConfig`. `user`
/// empty is `anonymous`; `cert_fingerprint` is the destination's
/// `tlsCertFingerprint` (FTPS only).
#[derive(Debug, Clone, uniffi::Record)]
pub struct FtpConfig {
    pub endpoint: String,
    pub folder: String,
    pub user: String,
    pub secret: String,
    pub tls: FtpTlsMode,
    pub cert_fingerprint: Option<String>,
}

/// The addresses of a passive data connection: what the server announced
/// and what was connected to (the control connection's peer).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FtpPassiveAddress {
    pub announced: Option<String>,
    pub used: Option<String>,
    pub failed: bool,
}

/// Test Connection's own connection, signed in, with the folder looked at
/// and the test file written (when `writable`); `finish` deletes it and
/// closes.
#[derive(uniffi::Object)]
pub struct FtpTestSession {
    session: Mutex<Option<ftp::TestSession>>,
    encryption: Option<String>,
    certificate_fingerprint: Option<String>,
    certificate_pinned: bool,
    writable: bool,
    write_error: Option<FtpError>,
    test_key: String,
    passive: Option<FtpPassiveAddress>,
}

#[uniffi::export]
impl FtpTestSession {
    /// "TLS 1.3" / "TLS 1.2", None for plain FTP ("Not encrypted").
    pub fn encryption(&self) -> Option<String> {
        self.encryption.clone()
    }

    /// The server certificate's fingerprint (FTPS).
    pub fn certificate_fingerprint(&self) -> Option<String> {
        self.certificate_fingerprint.clone()
    }

    /// The certificate was taken as the stored one, not by the system.
    pub fn certificate_pinned(&self) -> bool {
        self.certificate_pinned
    }

    pub fn writable(&self) -> bool {
        self.writable
    }

    /// Why the test file couldn't be written (`PermissionDenied` reads as
    /// "can read but can't write"; `DataConnection` gets the passive line).
    pub fn write_error(&self) -> Option<FtpError> {
        self.write_error.clone()
    }

    pub fn test_key(&self) -> String {
        self.test_key.clone()
    }

    /// The test upload's data connection.
    pub fn passive(&self) -> Option<FtpPassiveAddress> {
        self.passive.clone()
    }

    pub async fn finish(&self) {
        let Some(session) = self.session.lock().unwrap().take() else { return };
        let _ = on_ftp_runtime(async move {
            session.finish().await;
            Ok(())
        })
        .await;
    }
}

/// One FTP or FTPS destination; cheap to make, connections come from the
/// core's shared pool (two per server, port, account and TLS mode).
#[derive(uniffi::Object)]
pub struct FtpClient(Arc<ftp::Client>);

#[uniffi::export]
impl FtpClient {
    /// Refuses a server or folder that can't be right before anything is
    /// sent.
    #[uniffi::constructor]
    pub fn new(config: FtpConfig) -> Result<Self, FtpError> {
        let client = ftp::Client::new(ftp::ClientConfig {
            endpoint: config.endpoint,
            folder: config.folder,
            user: config.user,
            secret: config.secret,
            tls: config.tls.into(),
            cert_fingerprint: config.cert_fingerprint,
        })?;
        Ok(Self(Arc::new(client)))
    }

    pub fn host(&self) -> String {
        self.0.host().to_string()
    }

    pub fn port(&self) -> u16 {
        self.0.port()
    }

    /// `host`, or `host:port` when the port isn't the mode's usual one.
    pub fn display_host(&self) -> String {
        self.0.display_host()
    }

    pub fn base(&self) -> String {
        self.0.base().to_string()
    }

    /// A fresh connection, signed in, with the folder looked at and a test
    /// file written. A certificate that fails the check and isn't the
    /// stored one is `CertificateUntrusted` (none stored) or
    /// `CertificateChanged`, before anything is sent: with its fingerprint
    /// saved in the config, Test Connection again signs in.
    pub async fn test_connection(&self) -> Result<Arc<FtpTestSession>, FtpError> {
        let client = self.0.clone();
        let outcome = on_ftp_runtime(async move { Ok(client.test_connection().await?) }).await?;
        match outcome {
            ftp::TestOutcome::CertificateUntrusted { stored: None, seen, issue } => Err(FtpError::CertificateUntrusted { seen, issue: issue.into() }),
            ftp::TestOutcome::CertificateUntrusted { stored: Some(stored), seen, issue } => {
                Err(FtpError::CertificateChanged { stored, seen, issue: issue.into() })
            }
            ftp::TestOutcome::Connected(session) => Ok(Arc::new(FtpTestSession {
                encryption: session.encryption.clone(),
                certificate_fingerprint: session.certificate_fingerprint.clone(),
                certificate_pinned: session.certificate_pinned,
                writable: session.writable,
                write_error: session.write_error.clone().map(FtpError::from),
                test_key: session.test_key.clone(),
                passive: session.passive.clone().map(|passive| FtpPassiveAddress { announced: passive.announced, used: passive.used, failed: passive.failed }),
                session: Mutex::new(Some(*session)),
            })),
        }
    }

    /// Uploads the local file at `path` to `key` through a part file;
    /// returns its size.
    pub async fn upload(&self, path: String, key: String, only_if_new: bool, progress: Option<Arc<dyn SftpProgress>>, cancel: Option<Arc<SftpCancel>>) -> Result<u64, FtpError> {
        let client = self.0.clone();
        on_ftp_runtime(async move {
            let progress = progress.map(|progress| Arc::new(ProgressBridge(progress)) as Arc<dyn ftp::Progress>);
            let token = cancel.map(|cancel| cancel.ftp.clone());
            Ok(client.upload(&PathBuf::from(path), &key, progress, only_if_new, token.as_deref()).await?)
        })
        .await
    }

    pub async fn put_bytes(&self, key: String, data: Vec<u8>) -> Result<(), FtpError> {
        let client = self.0.clone();
        on_ftp_runtime(async move { Ok(client.put_bytes(&key, &data).await?) }).await
    }

    /// None when there's no such file; over `max_bytes` is `TooLarge`.
    pub async fn get_small(&self, key: String, max_bytes: u64) -> Result<Option<SftpSmallFile>, FtpError> {
        let client = self.0.clone();
        on_ftp_runtime(async move {
            let file = client.get_small(&key, max_bytes).await?;
            Ok(file.map(|(data, last_modified_ms)| SftpSmallFile { data, last_modified_ms }))
        })
        .await
    }

    /// Downloads to the local `path`; false when there's no such file.
    pub async fn download(&self, key: String, path: String, max_bytes: u64, cancel: Option<Arc<SftpCancel>>) -> Result<bool, FtpError> {
        let client = self.0.clone();
        on_ftp_runtime(async move {
            let token = cancel.map(|cancel| cancel.ftp.clone());
            Ok(client.download(&key, &PathBuf::from(path), max_bytes, token.as_deref()).await?)
        })
        .await
    }

    pub async fn delete(&self, key: String) -> Result<(), FtpError> {
        let client = self.0.clone();
        on_ftp_runtime(async move { Ok(client.delete(&key).await?) }).await
    }

    pub async fn info(&self, key: String) -> Result<Option<SftpFileInfo>, FtpError> {
        let client = self.0.clone();
        on_ftp_runtime(async move {
            let info = client.info(&key).await?;
            Ok(info.map(|info| SftpFileInfo { size: info.size, last_modified_ms: info.last_modified }))
        })
        .await
    }

    /// The folder `prefix`'s entries; a missing folder is `FolderNotFound`.
    pub async fn list(&self, prefix: String) -> Result<Vec<SftpEntry>, FtpError> {
        let client = self.0.clone();
        on_ftp_runtime(async move {
            let entries = client.list(&prefix).await?;
            Ok(entries
                .into_iter()
                .map(|entry| SftpEntry { name: entry.name, is_folder: entry.is_folder, size: entry.size, last_modified_ms: entry.last_modified })
                .collect())
        })
        .await
    }

    /// Through the app (FTP has no server-side copy).
    pub async fn copy(&self, source: String, destination: String) -> Result<(), FtpError> {
        let client = self.0.clone();
        on_ftp_runtime(async move { Ok(client.copy(&source, &destination).await?) }).await
    }

    pub async fn rename(&self, source: String, destination: String) -> Result<(), FtpError> {
        let client = self.0.clone();
        on_ftp_runtime(async move { Ok(client.rename(&source, &destination).await?) }).await
    }

    pub async fn create_folder(&self, prefix: String) -> Result<(), FtpError> {
        let client = self.0.clone();
        on_ftp_runtime(async move { Ok(client.create_folder(&prefix).await?) }).await
    }
}

/// The server and its port (21, or 990 for implicit FTPS, when left out).
#[uniffi::export]
pub fn ftp_parse_endpoint(endpoint: String, tls: FtpTlsMode) -> Result<SftpEndpoint, FtpError> {
    let (host, port) = ftp::parse_endpoint(&endpoint)?;
    Ok(SftpEndpoint { host, port: port.unwrap_or(ftp::TlsMode::from(tls).default_port()) })
}

#[uniffi::export]
pub fn ftp_normalize_folder(folder: String) -> Result<String, FtpError> {
    Ok(ftp::normalize_folder(&folder)?)
}

/// A stored `tlsCertFingerprint` as it's compared (`SHA256:...`), or None
/// when empty.
#[uniffi::export]
pub fn ftp_normalize_fingerprint(fingerprint: String) -> Option<String> {
    ftp::normalize_fingerprint(&fingerprint)
}

/// Closes the idle pooled FTP connections (`QUIT`), for when the app goes
/// to sleep or quits.
#[uniffi::export]
pub async fn ftp_close_idle_connections() {
    let _ = on_ftp_runtime(async move {
        ftp::close_pooled_connections().await;
        Ok(())
    })
    .await;
}

// MARK: - GIF (docs/recording-tools.md, part 1)

/// gif-core's `GifError`, field for field; the app words it
/// (Capture/Recording/GIFMaker.swift).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Error)]
pub enum GifFfiError {
    InvalidSize { width: u32, height: u32 },
    FrameTooSmall { expected: u64, actual: u64 },
    NoFrames,
    TooLarge { limit_bytes: u64 },
    Cancelled,
    Io { message: String },
    /// `finish` or a frame after the writer was finished.
    Finished,
}

impl std::fmt::Display for GifFfiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for GifFfiError {}

impl From<gif::GifError> for GifFfiError {
    fn from(error: gif::GifError) -> Self {
        match error {
            gif::GifError::InvalidSize { width, height } => GifFfiError::InvalidSize { width, height },
            gif::GifError::FrameTooSmall { expected, actual } => GifFfiError::FrameTooSmall { expected, actual },
            gif::GifError::NoFrames => GifFfiError::NoFrames,
            gif::GifError::TooLarge { limit_bytes } => GifFfiError::TooLarge { limit_bytes },
            gif::GifError::Cancelled => GifFfiError::Cancelled,
            gif::GifError::Io { message } => GifFfiError::Io { message },
        }
    }
}

/// gif-core's `GifOptions`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct GifSettings {
    pub fps: u32,
    /// 0 for the source's width; never upscaled.
    pub max_width: u32,
    /// High: a palette per frame with dithering; else Standard.
    pub high_quality: bool,
    pub loop_forever: bool,
    /// 0 for no cap.
    pub max_bytes: u64,
}

/// gif-core's `GifSummary`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct GifResult {
    pub width: u32,
    pub height: u32,
    pub frames: u32,
    pub duration_ms: u64,
    pub bytes: u64,
}

/// One GIF being written: frames go in from one thread at a time;
/// `cancel` works from any thread, also during `add_frame`.
#[derive(uniffi::Object)]
pub struct GifWriter {
    encoder: Mutex<Option<gif::GifEncoder>>,
    cancel: gif::CancelFlag,
    width: u32,
    height: u32,
}

#[uniffi::export]
impl GifWriter {
    /// Creates (or replaces) the file at `path` for BGRA (`bgra`) or RGBA
    /// frames of `width` x `height` pixels.
    #[uniffi::constructor]
    pub fn new(path: String, width: u32, height: u32, bgra: bool, settings: GifSettings) -> Result<Arc<Self>, GifFfiError> {
        let options = gif::GifOptions {
            fps: settings.fps,
            max_width: settings.max_width,
            quality: if settings.high_quality { gif::Quality::High } else { gif::Quality::Standard },
            loop_forever: settings.loop_forever,
            max_bytes: settings.max_bytes,
        };
        let format = if bgra { gif::PixelFormat::Bgra } else { gif::PixelFormat::Rgba };
        let encoder = gif::GifEncoder::create(PathBuf::from(path), width, height, format, options)?;
        Ok(Arc::new(GifWriter {
            cancel: encoder.cancel_flag(),
            width: encoder.output_width(),
            height: encoder.output_height(),
            encoder: Mutex::new(Some(encoder)),
        }))
    }

    /// The GIF's size in pixels.
    pub fn output_width(&self) -> u32 {
        self.width
    }

    pub fn output_height(&self) -> u32 {
        self.height
    }

    /// Whether a frame at `timestamp_ms` would be used (ask before
    /// converting it).
    pub fn wants_frame(&self, timestamp_ms: u64) -> bool {
        let guard = self.encoder.lock().unwrap_or_else(|e| e.into_inner());
        guard.as_ref().is_some_and(|encoder| encoder.wants_frame(timestamp_ms))
    }

    /// Adds a frame shown from `timestamp_ms`; whether it was used.
    pub fn add_frame(&self, pixels: Vec<u8>, bytes_per_row: u32, timestamp_ms: u64) -> Result<bool, GifFfiError> {
        let mut guard = self.encoder.lock().unwrap_or_else(|e| e.into_inner());
        let encoder = guard.as_mut().ok_or(GifFfiError::Finished)?;
        Ok(encoder.add_frame(&pixels, bytes_per_row, timestamp_ms)?)
    }

    /// Writes the last frame up to `end_ms` and closes the file.
    pub fn finish(&self, end_ms: u64) -> Result<GifResult, GifFfiError> {
        let encoder = self.encoder.lock().unwrap_or_else(|e| e.into_inner()).take().ok_or(GifFfiError::Finished)?;
        let summary = encoder.finish(end_ms)?;
        Ok(GifResult {
            width: summary.width,
            height: summary.height,
            frames: summary.frames,
            duration_ms: summary.duration_ms,
            bytes: summary.bytes,
        })
    }

    /// Stops it; the partial file is removed.
    pub fn cancel(&self) {
        self.cancel.cancel();
    }
}

/// The GIF's size for a source and a maximum width (0: the source's).
#[uniffi::export]
pub fn gif_output_size(width: u32, height: u32, max_width: u32) -> Vec<u32> {
    let (w, h) = gif::output_size(width, height, max_width);
    vec![w, h]
}
