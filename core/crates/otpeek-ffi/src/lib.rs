//! otpeek-ffi: UniFFI facade exposed to Swift (apple/) and C# (windows/).
//! See docs/ARCHITECTURE.md §7 (frozen contract). Namespace: `otp`.
//!
//! All FFI types are defined here and converted from otpeek-core/otpeek-vault types.
//! This crate is a thin adapter layer: it owns the FFI record/enum definitions,
//! maps Core/Vault/Sync errors onto `OtpError`, and drives `otpeek_vault::Vault` +
//! `otpeek_sync::SyncEngine`. The exported SURFACE is frozen.
#![allow(unused_variables, dead_code)]

use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard};

uniffi::setup_scaffolding!("otpeek");

// ---------------------------------------------------------------------------
// Enums / records (mirror docs/ARCHITECTURE.md §3)
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum OtpType {
    Totp,
    Hotp,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum HashAlgorithm {
    Sha1,
    Sha256,
    Sha512,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct OtpAccount {
    pub id: String,
    pub otp_type: OtpType,
    pub secret: String,
    pub issuer: Option<String>,
    pub account_name: String,
    pub algorithm: HashAlgorithm,
    pub digits: u32,
    pub period: u32,
    pub counter: u64,
    pub folder_id: Option<String>,
    pub is_favorite: bool,
    pub sort_order: i32,
    pub icon: Option<String>,
    pub color: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct OtpFolder {
    pub id: String,
    pub name: String,
    pub icon: Option<String>,
    pub color: Option<String>,
    pub sort_order: i32,
    pub created_at: i64,
    pub updated_at: i64,
    pub deleted_at: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OtpCode {
    pub code: String,
    pub valid_from: i64,
    pub valid_until: i64,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct AccountCode {
    pub account: OtpAccount,
    pub code: OtpCode,
}

/// One QR code of a Google Authenticator export; `number` counts from 1. Codes of the same
/// export share `export_id`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct ExportQrCode {
    pub number: u32,
    pub total: u32,
    pub accounts: u32,
    pub export_id: i32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RemoteBlob {
    pub data: Vec<u8>,
    pub etag: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct SyncOutcome {
    pub pushed: bool,
    pub pulled: bool,
    pub merged_changes: u32,
}

// ---------------------------------------------------------------------------
// Errors — flattened union of Core/Vault/Sync errors
// ---------------------------------------------------------------------------

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum OtpError {
    #[error("invalid secret: {msg}")]
    InvalidSecret { msg: String },
    #[error("invalid uri: {msg}")]
    InvalidUri { msg: String },
    #[error("invalid parameter: {msg}")]
    InvalidParameter { msg: String },
    #[error("wrong password")]
    WrongPassword,
    #[error("wrong key")]
    WrongKey,
    #[error("vault corrupt: {msg}")]
    Corrupt { msg: String },
    #[error("io error: {msg}")]
    Io { msg: String },
    #[error("crypto error: {msg}")]
    Crypto { msg: String },
    #[error("account or folder not found: {id}")]
    NotFound { id: String },
    #[error("sync not configured")]
    NotConfigured,
    #[error("network error: {msg}")]
    Network { msg: String },
    #[error("auth error: {msg}")]
    Auth { msg: String },
    #[error("sync conflict")]
    Conflict,
    #[error("backend error: {msg}")]
    Backend { msg: String },
}

// ---------------------------------------------------------------------------
// Error conversions (Core / Vault / Sync -> OtpError)
// ---------------------------------------------------------------------------

impl From<otpeek_core::CoreError> for OtpError {
    fn from(e: otpeek_core::CoreError) -> Self {
        match e {
            otpeek_core::CoreError::InvalidSecret(msg) => OtpError::InvalidSecret { msg },
            otpeek_core::CoreError::InvalidUri(msg) => OtpError::InvalidUri { msg },
            otpeek_core::CoreError::InvalidParameter(msg) => OtpError::InvalidParameter { msg },
        }
    }
}

impl From<otpeek_vault::VaultError> for OtpError {
    fn from(e: otpeek_vault::VaultError) -> Self {
        match e {
            otpeek_vault::VaultError::WrongPassword => OtpError::WrongPassword,
            otpeek_vault::VaultError::WrongKey => OtpError::WrongKey,
            otpeek_vault::VaultError::Corrupt(msg) => OtpError::Corrupt { msg },
            otpeek_vault::VaultError::Io(msg) => OtpError::Io { msg },
            error @ otpeek_vault::VaultError::StaleFile => OtpError::Io {
                msg: error.to_string(),
            },
            otpeek_vault::VaultError::Crypto(msg) => OtpError::Crypto { msg },
            otpeek_vault::VaultError::Core(c) => c.into(),
        }
    }
}

impl From<otpeek_sync::SyncError> for OtpError {
    fn from(e: otpeek_sync::SyncError) -> Self {
        match e {
            otpeek_sync::SyncError::NotConfigured => OtpError::NotConfigured,
            otpeek_sync::SyncError::Network(msg) => OtpError::Network { msg },
            otpeek_sync::SyncError::Auth(msg) => OtpError::Auth { msg },
            otpeek_sync::SyncError::Conflict => OtpError::Conflict,
            otpeek_sync::SyncError::Backend(msg) => OtpError::Backend { msg },
            otpeek_sync::SyncError::Vault(v) => v.into(),
        }
    }
}

impl From<uniffi::UnexpectedUniFFICallbackError> for OtpError {
    fn from(_: uniffi::UnexpectedUniFFICallbackError) -> Self {
        OtpError::Backend {
            msg: "sync backend callback failed".into(),
        }
    }
}

// ---------------------------------------------------------------------------
// Type conversions (FFI <-> otpeek-core)
// ---------------------------------------------------------------------------

impl From<OtpType> for otpeek_core::OtpType {
    fn from(t: OtpType) -> Self {
        match t {
            OtpType::Totp => otpeek_core::OtpType::Totp,
            OtpType::Hotp => otpeek_core::OtpType::Hotp,
        }
    }
}

impl From<otpeek_core::OtpType> for OtpType {
    fn from(t: otpeek_core::OtpType) -> Self {
        match t {
            otpeek_core::OtpType::Totp => OtpType::Totp,
            otpeek_core::OtpType::Hotp => OtpType::Hotp,
        }
    }
}

impl From<HashAlgorithm> for otpeek_core::HashAlgorithm {
    fn from(a: HashAlgorithm) -> Self {
        match a {
            HashAlgorithm::Sha1 => otpeek_core::HashAlgorithm::Sha1,
            HashAlgorithm::Sha256 => otpeek_core::HashAlgorithm::Sha256,
            HashAlgorithm::Sha512 => otpeek_core::HashAlgorithm::Sha512,
        }
    }
}

impl From<otpeek_core::HashAlgorithm> for HashAlgorithm {
    fn from(a: otpeek_core::HashAlgorithm) -> Self {
        match a {
            otpeek_core::HashAlgorithm::Sha1 => HashAlgorithm::Sha1,
            otpeek_core::HashAlgorithm::Sha256 => HashAlgorithm::Sha256,
            otpeek_core::HashAlgorithm::Sha512 => HashAlgorithm::Sha512,
        }
    }
}

impl From<OtpAccount> for otpeek_core::OtpAccount {
    fn from(a: OtpAccount) -> Self {
        otpeek_core::OtpAccount {
            id: a.id,
            otp_type: a.otp_type.into(),
            secret: a.secret,
            issuer: a.issuer,
            account_name: a.account_name,
            algorithm: a.algorithm.into(),
            digits: a.digits,
            period: a.period,
            counter: a.counter,
            folder_id: a.folder_id,
            is_favorite: a.is_favorite,
            sort_order: a.sort_order,
            icon: a.icon,
            color: a.color,
            created_at: a.created_at,
            updated_at: a.updated_at,
            deleted_at: a.deleted_at,
        }
    }
}

impl From<otpeek_core::OtpAccount> for OtpAccount {
    fn from(a: otpeek_core::OtpAccount) -> Self {
        OtpAccount {
            id: a.id,
            otp_type: a.otp_type.into(),
            secret: a.secret,
            issuer: a.issuer,
            account_name: a.account_name,
            algorithm: a.algorithm.into(),
            digits: a.digits,
            period: a.period,
            counter: a.counter,
            folder_id: a.folder_id,
            is_favorite: a.is_favorite,
            sort_order: a.sort_order,
            icon: a.icon,
            color: a.color,
            created_at: a.created_at,
            updated_at: a.updated_at,
            deleted_at: a.deleted_at,
        }
    }
}

impl From<OtpFolder> for otpeek_core::OtpFolder {
    fn from(f: OtpFolder) -> Self {
        otpeek_core::OtpFolder {
            id: f.id,
            name: f.name,
            icon: f.icon,
            color: f.color,
            sort_order: f.sort_order,
            created_at: f.created_at,
            updated_at: f.updated_at,
            deleted_at: f.deleted_at,
        }
    }
}

impl From<otpeek_core::OtpFolder> for OtpFolder {
    fn from(f: otpeek_core::OtpFolder) -> Self {
        OtpFolder {
            id: f.id,
            name: f.name,
            icon: f.icon,
            color: f.color,
            sort_order: f.sort_order,
            created_at: f.created_at,
            updated_at: f.updated_at,
            deleted_at: f.deleted_at,
        }
    }
}

impl From<otpeek_core::OtpCode> for OtpCode {
    fn from(c: otpeek_core::OtpCode) -> Self {
        OtpCode {
            code: c.code,
            valid_from: c.valid_from,
            valid_until: c.valid_until,
        }
    }
}

// ---------------------------------------------------------------------------
// Time helper: OS wall-clock in Unix epoch milliseconds.
// ---------------------------------------------------------------------------

fn now_ms() -> i64 {
    use std::time::{SystemTime, UNIX_EPOCH};
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

// ---------------------------------------------------------------------------
// Sync backend — foreign-implementable (CloudKit in Swift, etc.)
// ---------------------------------------------------------------------------

#[uniffi::export(with_foreign)]
pub trait SyncBackend: Send + Sync {
    /// `None` = no remote vault exists yet.
    fn fetch(&self) -> Result<Option<RemoteBlob>, OtpError>;
    /// `if_match`: Some(etag) → fail with Conflict if remote changed;
    /// None → create-only. Returns the new etag.
    fn store(&self, data: Vec<u8>, if_match: Option<String>) -> Result<String, OtpError>;
}

/// Adapts a foreign (FFI) `SyncBackend` into the `otpeek_sync::SyncBackend` the
/// engine consumes, translating `OtpError` back into `SyncError`.
struct BackendAdapter {
    inner: Arc<dyn SyncBackend>,
}

fn otp_error_to_sync(e: OtpError) -> otpeek_sync::SyncError {
    match e {
        OtpError::NotConfigured => otpeek_sync::SyncError::NotConfigured,
        OtpError::Network { msg } => otpeek_sync::SyncError::Network(msg),
        OtpError::Auth { msg } => otpeek_sync::SyncError::Auth(msg),
        OtpError::Conflict => otpeek_sync::SyncError::Conflict,
        OtpError::Backend { msg } => otpeek_sync::SyncError::Backend(msg),
        OtpError::WrongKey => otpeek_sync::SyncError::Vault(otpeek_vault::VaultError::WrongKey),
        OtpError::WrongPassword => {
            otpeek_sync::SyncError::Vault(otpeek_vault::VaultError::WrongPassword)
        }
        OtpError::Corrupt { msg } => {
            otpeek_sync::SyncError::Vault(otpeek_vault::VaultError::Corrupt(msg))
        }
        OtpError::Io { msg } => otpeek_sync::SyncError::Vault(otpeek_vault::VaultError::Io(msg)),
        OtpError::Crypto { msg } => {
            otpeek_sync::SyncError::Vault(otpeek_vault::VaultError::Crypto(msg))
        }
        other => otpeek_sync::SyncError::Backend(other.to_string()),
    }
}

impl otpeek_sync::SyncBackend for BackendAdapter {
    fn fetch(&self) -> Result<Option<otpeek_sync::RemoteBlob>, otpeek_sync::SyncError> {
        match self.inner.fetch().map_err(otp_error_to_sync)? {
            Some(b) => Ok(Some(otpeek_sync::RemoteBlob {
                data: b.data,
                etag: b.etag,
            })),
            None => Ok(None),
        }
    }

    fn store(
        &self,
        data: Vec<u8>,
        if_match: Option<String>,
    ) -> Result<String, otpeek_sync::SyncError> {
        self.inner.store(data, if_match).map_err(otp_error_to_sync)
    }
}

// ---------------------------------------------------------------------------
// OtpClient — the facade. Every mutating call persists atomically to vault_path.
// ---------------------------------------------------------------------------

struct ClientState {
    vault: otpeek_vault::Vault,
    vault_path: String,
    backend: Option<Arc<dyn SyncBackend>>,
}

#[derive(uniffi::Object)]
pub struct OtpClient {
    inner: Mutex<ClientState>,
}

impl OtpClient {
    fn from_vault(vault: otpeek_vault::Vault, vault_path: String) -> Arc<Self> {
        Arc::new(OtpClient {
            inner: Mutex::new(ClientState {
                vault,
                vault_path,
                backend: None,
            }),
        })
    }

    /// Lock the inner state, recovering from a poisoned mutex (no panic).
    fn lock(&self) -> MutexGuard<'_, ClientState> {
        match self.inner.lock() {
            Ok(g) => g,
            Err(p) => p.into_inner(),
        }
    }

    fn mutate<T>(
        &self,
        now: i64,
        change: impl FnOnce(&mut otpeek_vault::Vault) -> Result<T, OtpError>,
    ) -> Result<T, OtpError> {
        let mut state = self.lock();
        let mut staged = state.vault.clone();
        let result = change(&mut staged)?;
        staged.save_to_file(Path::new(&state.vault_path), now)?;
        state.vault = staged;
        Ok(result)
    }
}

#[uniffi::export]
impl OtpClient {
    // --- lifecycle ---

    #[uniffi::constructor]
    pub fn create(vault_path: String, master_password: String) -> Result<Arc<Self>, OtpError> {
        let mut vault = otpeek_vault::Vault::create(&master_password)?;
        vault.save_to_file(Path::new(&vault_path), now_ms())?;
        Ok(OtpClient::from_vault(vault, vault_path))
    }

    #[uniffi::constructor]
    pub fn open_with_key(vault_path: String, vmk: Vec<u8>) -> Result<Arc<Self>, OtpError> {
        let data = otpeek_vault::read_vault_file(Path::new(&vault_path))?;
        let vault = otpeek_vault::Vault::open_with_key(&data, &vmk)?;
        Ok(OtpClient::from_vault(vault, vault_path))
    }

    #[uniffi::constructor]
    pub fn open_with_password(
        vault_path: String,
        master_password: String,
    ) -> Result<Arc<Self>, OtpError> {
        let data = otpeek_vault::read_vault_file(Path::new(&vault_path))?;
        let vault = otpeek_vault::Vault::open_with_password(&data, &master_password)?;
        Ok(OtpClient::from_vault(vault, vault_path))
    }

    /// Bootstrap from a remote/backup blob onto this device (writes vault_path).
    #[uniffi::constructor]
    pub fn restore(
        vault_path: String,
        blob: Vec<u8>,
        master_password: String,
    ) -> Result<Arc<Self>, OtpError> {
        let mut vault = otpeek_vault::Vault::open_with_password(&blob, &master_password)?;
        // Every caller restores to an unused path. A vault that appeared there since the
        // app last looked holds accounts that nothing else may have.
        vault.restore_to_new_file(Path::new(&vault_path), now_ms())?;
        Ok(OtpClient::from_vault(vault, vault_path))
    }

    /// The raw 32-byte vault master key, for the platform keystore.
    pub fn vault_key(&self) -> Vec<u8> {
        self.lock().vault.vmk()
    }

    /// Re-read the vault file (app ↔ widget coherence).
    pub fn reload(&self) -> Result<(), OtpError> {
        let mut state = self.lock();
        let data = otpeek_vault::read_vault_file(Path::new(&state.vault_path))?;
        state.vault = state.vault.open_peer(&data)?;
        Ok(())
    }

    pub fn change_password(&self, old: String, new: String) -> Result<(), OtpError> {
        self.mutate(now_ms(), |vault| {
            vault.change_password(&old, &new)?;
            Ok(())
        })
    }

    // --- accounts (lists exclude tombstones; sorted by sort_order, then issuer) ---

    pub fn list_accounts(&self) -> Vec<OtpAccount> {
        let state = self.lock();
        let mut accounts: Vec<otpeek_core::OtpAccount> = state
            .vault
            .payload()
            .accounts
            .iter()
            .filter(|a| a.deleted_at.is_none())
            .cloned()
            .collect();
        sort_accounts(&mut accounts);
        accounts.into_iter().map(Into::into).collect()
    }

    pub fn get_account(&self, id: String) -> Option<OtpAccount> {
        let state = self.lock();
        state
            .vault
            .payload()
            .accounts
            .iter()
            .find(|a| a.id == id && a.deleted_at.is_none())
            .cloned()
            .map(Into::into)
    }

    /// `account.id` may be "" → assigned. created_at/updated_at always set by core.
    pub fn add_account(&self, account: OtpAccount) -> Result<OtpAccount, OtpError> {
        let now = now_ms();
        let mut core: otpeek_core::OtpAccount = account.into();
        if core.id.trim().is_empty() {
            core.id = uuid::Uuid::new_v4().to_string();
        }
        core.secret = otpeek_core::normalize_secret(&core.secret)?;
        if core.created_at == 0 {
            core.created_at = now;
        }
        core.updated_at = now;

        self.mutate(now, |vault| {
            vault.payload_mut().accounts.push(core.clone());
            Ok(core.into())
        })
    }

    /// Accepts otpauth:// (1 account) or otpauth-migration:// (many).
    pub fn add_from_uri(&self, uri: String) -> Result<Vec<OtpAccount>, OtpError> {
        let now = now_ms();
        let is_export = uri.starts_with("otpauth-migration://");
        let parsed: Vec<otpeek_core::OtpAccount> = if is_export {
            otpeek_core::parse_migration_uri(&uri, now)?
        } else {
            vec![otpeek_core::parse_otpauth_uri(&uri, now)?]
        };

        self.mutate(now, |vault| {
            let accounts = &mut vault.payload_mut().accounts;
            let mut result = Vec::with_capacity(parsed.len());
            for account in parsed {
                // A code of an export is easily scanned twice, or again after the export was
                // restarted. The account that is already here stays.
                let same = accounts
                    .iter_mut()
                    .find(|a| is_export && is_same_login(a, &account));
                if let Some(same) = same {
                    // HOTP codes used in either app must not come back.
                    if account.counter > same.counter {
                        same.counter = account.counter;
                        same.updated_at = otpeek_vault::next_updated_at(same.updated_at, now);
                    }
                    result.push(same.clone().into());
                } else {
                    accounts.push(account.clone());
                    result.push(account.into());
                }
            }
            Ok(result)
        })
    }

    pub fn update_account(&self, account: OtpAccount) -> Result<OtpAccount, OtpError> {
        let now = now_ms();
        let mut core: otpeek_core::OtpAccount = account.into();
        core.secret = otpeek_core::normalize_secret(&core.secret)?;

        self.mutate(now, |vault| {
            let existing = vault
                .payload_mut()
                .accounts
                .iter_mut()
                .find(|a| a.id == core.id && a.deleted_at.is_none());
            let slot = match existing {
                Some(s) => s,
                None => return Err(OtpError::NotFound { id: core.id }),
            };
            if core.created_at == 0 {
                core.created_at = slot.created_at;
            }
            // Saving without a change must not win over an edit on another device.
            core.updated_at = slot.updated_at;
            if core != *slot {
                core.updated_at = otpeek_vault::next_updated_at(slot.updated_at, now);
                *slot = core.clone();
            }
            Ok(core.into())
        })
    }

    /// Sets a tombstone (deleted_at = now).
    pub fn delete_account(&self, id: String) -> Result<(), OtpError> {
        let now = now_ms();
        self.mutate(now, |vault| {
            let existing = vault
                .payload_mut()
                .accounts
                .iter_mut()
                .find(|a| a.id == id && a.deleted_at.is_none());
            match existing {
                Some(a) => {
                    a.deleted_at = Some(now);
                    a.updated_at = otpeek_vault::next_updated_at(a.updated_at, now);
                }
                None => return Err(OtpError::NotFound { id }),
            }
            Ok(())
        })
    }

    // --- folders ---

    pub fn list_folders(&self) -> Vec<OtpFolder> {
        let state = self.lock();
        let mut folders: Vec<otpeek_core::OtpFolder> = state
            .vault
            .payload()
            .folders
            .iter()
            .filter(|f| f.deleted_at.is_none())
            .cloned()
            .collect();
        folders.sort_by(|a, b| {
            a.sort_order
                .cmp(&b.sort_order)
                .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
        });
        folders.into_iter().map(Into::into).collect()
    }

    pub fn add_folder(&self, folder: OtpFolder) -> Result<OtpFolder, OtpError> {
        let now = now_ms();
        let mut core: otpeek_core::OtpFolder = folder.into();
        if core.id.trim().is_empty() {
            core.id = uuid::Uuid::new_v4().to_string();
        }
        if core.created_at == 0 {
            core.created_at = now;
        }
        core.updated_at = now;

        self.mutate(now, |vault| {
            vault.payload_mut().folders.push(core.clone());
            Ok(core.into())
        })
    }

    pub fn update_folder(&self, folder: OtpFolder) -> Result<OtpFolder, OtpError> {
        let now = now_ms();
        let mut core: otpeek_core::OtpFolder = folder.into();

        self.mutate(now, |vault| {
            let existing = vault
                .payload_mut()
                .folders
                .iter_mut()
                .find(|f| f.id == core.id && f.deleted_at.is_none());
            let slot = match existing {
                Some(s) => s,
                None => return Err(OtpError::NotFound { id: core.id }),
            };
            if core.created_at == 0 {
                core.created_at = slot.created_at;
            }
            core.updated_at = slot.updated_at;
            if core != *slot {
                core.updated_at = otpeek_vault::next_updated_at(slot.updated_at, now);
                *slot = core.clone();
            }
            Ok(core.into())
        })
    }

    /// Accounts in the folder survive with folder_id cleared.
    pub fn delete_folder(&self, id: String) -> Result<(), OtpError> {
        let now = now_ms();
        self.mutate(now, |vault| {
            let payload = vault.payload_mut();
            let existing = payload
                .folders
                .iter_mut()
                .find(|f| f.id == id && f.deleted_at.is_none());
            match existing {
                Some(f) => {
                    f.deleted_at = Some(now);
                    f.updated_at = otpeek_vault::next_updated_at(f.updated_at, now);
                }
                None => return Err(OtpError::NotFound { id }),
            }
            for a in payload.accounts.iter_mut() {
                if a.folder_id.as_deref() == Some(id.as_str()) {
                    a.folder_id = None;
                    // Newer than a stale copy elsewhere, but older than any real edit or
                    // deletion made since: the user did not touch this account.
                    a.updated_at = a.updated_at.saturating_add(1);
                }
            }
            Ok(())
        })
    }

    // --- codes ---

    /// Current code for a TOTP account (or HOTP peek without increment).
    pub fn code(&self, id: String, unix_time_ms: i64) -> Result<OtpCode, OtpError> {
        let state = self.lock();
        let account = state
            .vault
            .payload()
            .accounts
            .iter()
            .find(|a| a.id == id && a.deleted_at.is_none());
        let account = match account {
            Some(a) => a,
            None => return Err(OtpError::NotFound { id }),
        };
        let code = otpeek_core::generate_code(account, unix_time_ms)?;
        Ok(code.into())
    }

    /// HOTP: increments the counter and persists, then returns the code.
    pub fn next_hotp(&self, id: String) -> Result<OtpCode, OtpError> {
        let now = now_ms();
        self.mutate(now, |vault| {
            let account = vault
                .payload_mut()
                .accounts
                .iter_mut()
                .find(|a| a.id == id && a.deleted_at.is_none());
            let account = match account {
                Some(a) => a,
                None => return Err(OtpError::NotFound { id }),
            };
            if account.otp_type != otpeek_core::OtpType::Hotp {
                return Err(OtpError::InvalidParameter {
                    msg: "account is not HOTP".to_string(),
                });
            }
            // Code corresponds to the current counter; stored counter becomes +1.
            let next =
                account
                    .counter
                    .checked_add(1)
                    .ok_or_else(|| OtpError::InvalidParameter {
                        msg: "HOTP counter exhausted".into(),
                    })?;
            let code = otpeek_core::generate_code(account, now)?;
            account.counter = next;
            account.updated_at = account.updated_at.max(now);
            Ok(code.into())
        })
    }

    /// Codes for all (non-deleted) TOTP accounts — for widget timelines.
    pub fn codes_at(&self, unix_time_ms: i64) -> Vec<AccountCode> {
        let state = self.lock();
        let mut accounts: Vec<otpeek_core::OtpAccount> = state
            .vault
            .payload()
            .accounts
            .iter()
            .filter(|a| a.deleted_at.is_none() && a.otp_type == otpeek_core::OtpType::Totp)
            .cloned()
            .collect();
        sort_accounts(&mut accounts);
        accounts
            .into_iter()
            .filter_map(|a| {
                otpeek_core::generate_code(&a, unix_time_ms)
                    .ok()
                    .map(|code| AccountCode {
                        account: a.into(),
                        code: code.into(),
                    })
            })
            .collect()
    }

    // --- backup / sync ---

    /// v2 container encrypted under `password` (independent salt/KEK).
    pub fn export_backup(&self, password: String) -> Result<Vec<u8>, OtpError> {
        let now = now_ms();
        let payload_clone = self.lock().vault.payload().clone();
        let mut container = otpeek_vault::Vault::create(&password)?;
        *container.payload_mut() = payload_clone;
        let bytes = container.to_bytes(now)?;
        Ok(bytes)
    }

    // The return value is the number of accounts added or restored (folders are
    // imported but not counted). Keep the `///` line below byte-for-byte: UniFFI
    // hashes exported docstrings into the API checksum, so editing it breaks the
    // committed C# and Swift bindings until they are regenerated.
    /// Returns number of imported (non-skipped) entities.
    pub fn import_backup(
        &self,
        data: Vec<u8>,
        password: String,
        merge: bool,
    ) -> Result<u32, OtpError> {
        let imported = otpeek_vault::Vault::open_with_password(&data, &password)?;
        let payload = imported.payload().clone();
        self.apply_import(payload, merge, false)
    }

    /// Legacy v1 .otpbackup import.
    pub fn import_backup_v1(
        &self,
        data: Vec<u8>,
        password: String,
        merge: bool,
    ) -> Result<u32, OtpError> {
        let now = now_ms();
        let payload = otpeek_vault::import_backup_v1(&data, &password, now)?;
        self.apply_import(payload, merge, true)
    }

    pub fn set_sync_backend(&self, backend: Arc<dyn SyncBackend>) {
        let old = self.lock().backend.replace(backend);
        drop(old);
    }

    pub fn clear_sync_backend(&self) {
        let old = self.lock().backend.take();
        drop(old);
    }

    pub fn sync(&self, unix_time_ms: i64) -> Result<SyncOutcome, OtpError> {
        let (backend, mut candidate) = {
            let state = self.lock();
            let backend = state.backend.clone().ok_or(OtpError::NotConfigured)?;
            state
                .vault
                .check_file_revision(Path::new(&state.vault_path))?;
            (backend, state.vault.clone())
        };
        let adapter = BackendAdapter { inner: backend };
        let outcome = otpeek_sync::SyncEngine::sync(&mut candidate, &adapter, unix_time_ms)?;

        let mut state = self.lock();
        if !state
            .backend
            .as_ref()
            .is_some_and(|active| Arc::ptr_eq(active, &adapter.inner))
        {
            return Err(OtpError::Conflict);
        }
        candidate.save_to_file(Path::new(&state.vault_path), unix_time_ms)?;
        state.vault = candidate;
        Ok(SyncOutcome {
            pushed: outcome.pushed,
            pulled: outcome.pulled,
            merged_changes: outcome.merged_changes,
        })
    }
}

impl OtpClient {
    /// Shared import merge logic; returns the number of accounts added or restored.
    /// `merge = false` replaces the payload entirely;
    /// `merge = true` adds unknown ids and resurrects locally-tombstoned
    /// entities that are live in the backup (updated_at is bumped so a later
    /// sync doesn't re-delete them via LWW). An account that is live on both sides
    /// stays as it is; a different secret in the backup becomes a second account.
    fn apply_import(
        &self,
        mut payload: otpeek_vault::VaultPayload,
        merge: bool,
        legacy_v1: bool,
    ) -> Result<u32, OtpError> {
        let now = now_ms();
        self.mutate(now, |vault| {
            let local = vault.payload_mut();
            if merge && legacy_v1 {
                otpeek_vault::drop_v1_duplicates(&mut payload, local);
            }
            if !merge {
                let live_accounts = payload
                    .accounts
                    .iter()
                    .filter(|a| a.deleted_at.is_none())
                    .count();
                *local = payload;
                return Ok(live_accounts as u32);
            }

            let mut imported_accounts = 0;
            for mut folder in payload
                .folders
                .into_iter()
                .filter(|f| f.deleted_at.is_none())
            {
                match local
                    .folders
                    .iter()
                    .position(|existing| existing.id == folder.id)
                {
                    Some(i) if local.folders[i].deleted_at.is_some() => {
                        folder.updated_at =
                            otpeek_vault::next_updated_at(local.folders[i].updated_at, now);
                        local.folders[i] = folder;
                    }
                    Some(_) => continue,
                    None => local.folders.push(folder),
                }
            }
            for mut account in payload
                .accounts
                .into_iter()
                .filter(|a| a.deleted_at.is_none())
            {
                match local
                    .accounts
                    .iter()
                    .position(|existing| existing.id == account.id)
                {
                    Some(i) if local.accounts[i].deleted_at.is_some() => {
                        account.updated_at =
                            otpeek_vault::next_updated_at(local.accounts[i].updated_at, now);
                        // Codes used after the backup was made must not come back.
                        account.counter = account.counter.max(local.accounts[i].counter);
                        local.accounts[i] = account;
                    }
                    Some(_) => {
                        match otpeek_vault::account_with_other_secret(
                            &local.accounts,
                            &account,
                            now,
                        ) {
                            Some(other) => local.accounts.push(other),
                            None => continue,
                        }
                    }
                    None => local.accounts.push(account),
                }
                imported_accounts += 1;
            }
            Ok(imported_accounts)
        })
    }
}

/// Sort accounts by `sort_order`, then issuer (case-insensitive).
fn sort_accounts(accounts: &mut [otpeek_core::OtpAccount]) {
    accounts.sort_by(|a, b| {
        a.sort_order.cmp(&b.sort_order).then_with(|| {
            a.issuer
                .as_deref()
                .unwrap_or("")
                .to_lowercase()
                .cmp(&b.issuer.as_deref().unwrap_or("").to_lowercase())
        })
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Weak;

    const HOTP_URI: &str = "otpauth://hotp/Test?secret=JBSWY3DPEHPK3PXP&counter=0";

    #[test]
    fn unexpected_foreign_callback_error_uses_public_backend_error() {
        let error = OtpError::from(uniffi::UnexpectedUniFFICallbackError::new(
            "foreign details",
        ));
        assert!(
            matches!(error, OtpError::Backend { msg } if msg == "sync backend callback failed")
        );
    }

    #[test]
    fn import_counts_accounts_not_folders_or_tombstones() {
        let (source_dir, source) = client();
        source
            .add_from_uri("otpauth://totp/A:a@example.com?secret=JBSWY3DPEHPK3PXP&issuer=A".into())
            .unwrap();
        source
            .add_from_uri("otpauth://totp/B:b@example.com?secret=GEZDGNBVGY3TQOJQ&issuer=B".into())
            .unwrap();
        let gone = source
            .add_from_uri("otpauth://totp/C:c@example.com?secret=KRSXG5CTMVRXEZLU&issuer=C".into())
            .unwrap();
        source.delete_account(gone[0].id.clone()).unwrap();
        source
            .add_folder(OtpFolder {
                id: String::new(),
                name: "Work".into(),
                icon: None,
                color: None,
                sort_order: 0,
                created_at: 0,
                updated_at: 0,
                deleted_at: None,
            })
            .unwrap();
        let backup = source.export_backup("backup-pass".into()).unwrap();

        let (target_dir, target) = client();
        // Two live accounts; the folder and the tombstoned account are not counted.
        assert_eq!(
            target
                .import_backup(backup.clone(), "backup-pass".into(), true)
                .unwrap(),
            2
        );
        assert_eq!(target.list_folders().len(), 1);
        // Nothing new on a second merge.
        assert_eq!(
            target
                .import_backup(backup.clone(), "backup-pass".into(), true)
                .unwrap(),
            0
        );
        // Replace reports the live accounts it restored.
        assert_eq!(
            target
                .import_backup(backup, "backup-pass".into(), false)
                .unwrap(),
            2
        );
        assert_eq!(target.list_accounts().len(), 2);
        // An account deleted locally and merged back from the backup counts once.
        let first = target.list_accounts()[0].id.clone();
        target.delete_account(first).unwrap();
        let backup = source.export_backup("backup-pass".into()).unwrap();
        assert_eq!(
            target
                .import_backup(backup, "backup-pass".into(), true)
                .unwrap(),
            1
        );
        assert_eq!(target.list_accounts().len(), 2);

        std::fs::remove_dir_all(source_dir).unwrap();
        std::fs::remove_dir_all(target_dir).unwrap();
    }

    #[test]
    fn backup_merge_keeps_both_secrets_of_one_account() {
        let (directory, client) = client();
        let old = client
            .add_from_uri("otpauth://totp/A:me?secret=JBSWY3DPEHPK3PXP&issuer=A".into())
            .unwrap()
            .remove(0);
        // Another device got a new secret for the account; this one still has the old one.
        let mut newer = old.clone();
        newer.secret = "GEZDGNBVGY3TQOJQ".into();
        client.update_account(newer).unwrap();
        let backup = client.export_backup("backup-pass".into()).unwrap();
        client.update_account(old.clone()).unwrap();

        let merge = || {
            client
                .import_backup(backup.clone(), "backup-pass".into(), true)
                .unwrap()
        };
        assert_eq!(merge(), 1);
        let accounts = client.list_accounts();
        assert_eq!(accounts.len(), 2);
        let kept = accounts.iter().find(|a| a.id == old.id).unwrap();
        assert_eq!(
            (kept.secret.as_str(), kept.account_name.as_str()),
            ("JBSWY3DPEHPK3PXP", "me")
        );
        let added = accounts.iter().find(|a| a.id != old.id).unwrap();
        assert_eq!(added.secret, "GEZDGNBVGY3TQOJQ");
        assert_eq!(added.account_name, "me (from backup)");
        // The same backup again adds nothing.
        assert_eq!(merge(), 0);
        assert_eq!(client.list_accounts().len(), 2);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn restore_does_not_replace_a_vault_that_is_already_there() {
        let (source_dir, source) = client();
        let backup = source.export_backup("backup-pass".into()).unwrap();
        let (directory, client) = client();
        client.add_from_uri(HOTP_URI.into()).unwrap();
        let path = directory.join("vault.otpvault");
        let before = std::fs::read(&path).unwrap();

        let restored = OtpClient::restore(
            path.to_str().unwrap().into(),
            backup.clone(),
            "backup-pass".into(),
        );
        assert!(matches!(restored, Err(OtpError::Io { .. })));
        assert!(std::fs::read(&path).unwrap() == before);

        let unused = directory.join("new.otpvault");
        OtpClient::restore(
            unused.to_str().unwrap().into(),
            backup,
            "backup-pass".into(),
        )
        .unwrap();
        std::fs::remove_dir_all(source_dir).unwrap();
        std::fs::remove_dir_all(directory).unwrap();
    }

    fn client() -> (std::path::PathBuf, Arc<OtpClient>) {
        let directory = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        std::fs::create_dir(&directory).unwrap();
        let path = directory.join("vault.otpvault");
        let client = OtpClient::create(path.to_str().unwrap().into(), "password".into()).unwrap();
        (directory, client)
    }

    #[test]
    fn scanning_an_export_code_twice_adds_its_accounts_once() {
        let (directory, client) = client();
        let part = "otpauth-migration://offline?data=ChsKFDEyMzQ1Njc4OTAxMjM0NTY3ODkwEgFhKAIYAyAB";
        let first = client.add_from_uri(part.into()).unwrap();
        let again = client.add_from_uri(part.into()).unwrap();
        assert_eq!(again, first);
        assert_eq!(client.list_accounts().len(), 1);
        // A deleted account comes back when its code is scanned again.
        client.delete_account(first[0].id.clone()).unwrap();
        client.add_from_uri(part.into()).unwrap();
        assert_eq!(client.list_accounts().len(), 1);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn scanning_an_export_again_keeps_the_higher_hotp_counter() {
        let (directory, client) = client();
        // Public test secret. The same HOTP account at counter 5, then at 20.
        let at_5 = "otpauth-migration://offline?data=Ch0KFDEyMzQ1Njc4OTAxMjM0NTY3ODkwEgFhMAE4BQ==";
        let at_20 = "otpauth-migration://offline?data=Ch0KFDEyMzQ1Njc4OTAxMjM0NTY3ODkwEgFhMAE4FA==";
        let first = client.add_from_uri(at_5.into()).unwrap().remove(0);
        assert_eq!(first.counter, 5);
        let later = client.add_from_uri(at_20.into()).unwrap().remove(0);
        assert_eq!((&later.id, later.counter), (&first.id, 20));
        assert!(later.updated_at > first.updated_at);
        // An older code changes nothing.
        let again = client.add_from_uri(at_5.into()).unwrap().remove(0);
        assert_eq!(again, later);
        assert_eq!(client.list_accounts(), [later]);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn export_qr_code_tells_which_part_it_is() {
        // Public test secret. One account "a", then batch_size 3 and batch_index 1.
        let part = "otpauth-migration://offline?data=ChsKFDEyMzQ1Njc4OTAxMjM0NTY3ODkwEgFhKAIYAyAB";
        let single = "otpauth-migration://offline?data=ChsKFDEyMzQ1Njc4OTAxMjM0NTY3ODkwEgFhKAI=";
        let code = |number, total| {
            Some(ExportQrCode {
                number,
                total,
                accounts: 1,
                export_id: 0,
            })
        };
        assert_eq!(export_qr_code(part.into()), code(2, 3));
        assert_eq!(export_qr_code(single.into()), code(1, 1));
        assert_eq!(export_qr_code("otpauth://totp/a?secret=AAAA".into()), None);
    }

    #[test]
    fn stale_hotp_write_does_not_advance_the_cached_counter() {
        let (directory, client) = client();
        let account = client.add_from_uri(HOTP_URI.into()).unwrap().remove(0);
        let second = OtpClient::open_with_key(
            directory.join("vault.otpvault").to_str().unwrap().into(),
            client.vault_key(),
        )
        .unwrap();
        second.next_hotp(account.id.clone()).unwrap();

        assert!(matches!(
            client.next_hotp(account.id.clone()),
            Err(OtpError::Io { .. })
        ));
        assert_eq!(client.get_account(account.id.clone()).unwrap().counter, 0);
        client.reload().unwrap();
        assert_eq!(client.get_account(account.id.clone()).unwrap().counter, 1);
        client.next_hotp(account.id.clone()).unwrap();
        assert_eq!(client.get_account(account.id).unwrap().counter, 2);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn hotp_increment_preserves_future_timestamp_and_rejects_overflow() {
        let (directory, client) = client();
        let account = client.add_from_uri(HOTP_URI.into()).unwrap().remove(0);
        client
            .mutate(now_ms(), |vault| {
                let stored = &mut vault.payload_mut().accounts[0];
                stored.updated_at = i64::MAX;
                stored.counter = u64::MAX - 1;
                Ok(())
            })
            .unwrap();

        client.next_hotp(account.id.clone()).unwrap();
        assert!(matches!(
            client.next_hotp(account.id.clone()),
            Err(OtpError::InvalidParameter { .. })
        ));
        client.reload().unwrap();
        let stored = client.get_account(account.id).unwrap();
        assert_eq!(stored.updated_at, i64::MAX);
        assert_eq!(stored.counter, u64::MAX);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn changes_are_newer_than_a_record_from_a_fast_clock() {
        let (directory, client) = client();
        let id = client.add_from_uri(HOTP_URI.into()).unwrap().remove(0).id;
        let future = now_ms() + 86_400_000;
        client
            .mutate(now_ms(), |vault| {
                vault.payload_mut().accounts[0].updated_at = future;
                Ok(())
            })
            .unwrap();
        let mut account = client.get_account(id.clone()).unwrap();
        account.is_favorite = true;
        assert_eq!(
            client.update_account(account).unwrap().updated_at,
            future + 1
        );
        client.delete_account(id).unwrap();
        assert_eq!(
            client.lock().vault.payload().accounts[0].updated_at,
            future + 2
        );
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn backup_merge_can_restore_an_account_from_a_compacted_tombstone() {
        let (directory, client) = client();
        let account = client.add_from_uri(HOTP_URI.into()).unwrap().remove(0);
        let backup = client.lock().vault.payload().clone();
        client.next_hotp(account.id.clone()).unwrap();
        client.delete_account(account.id.clone()).unwrap();
        let deletion_time = client.lock().vault.payload().accounts[0].updated_at;
        assert!(client.get_account(account.id.clone()).is_none());

        assert_eq!(client.apply_import(backup, true, false).unwrap(), 1);
        let restored = client.get_account(account.id).unwrap();
        assert_eq!(restored.secret, account.secret);
        assert_eq!(restored.counter, 1);
        assert!(restored.updated_at > deletion_time);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn legacy_merge_skips_accounts_the_vault_already_has() {
        let (directory, client) = client();
        client
            .add_from_uri("otpauth://totp/A:a@example.com?secret=JBSWY3DPEHPK3PXP&issuer=A".into())
            .unwrap();
        // A v1 import mints fresh ids, so simulate that: same accounts, new ids,
        // plus one account the vault does not have yet.
        let mut legacy = client.lock().vault.payload().clone();
        for account in &mut legacy.accounts {
            account.id = uuid::Uuid::new_v4().to_string();
            account.secret = account.secret.to_lowercase();
        }
        let mut extra = legacy.accounts[0].clone();
        extra.id = uuid::Uuid::new_v4().to_string();
        extra.account_name = "b@example.com".into();
        legacy.accounts.push(extra);

        assert_eq!(client.apply_import(legacy.clone(), true, true).unwrap(), 1);
        assert_eq!(client.list_accounts().len(), 2);
        // Importing the same v1 backup again adds nothing.
        assert_eq!(client.apply_import(legacy.clone(), true, true).unwrap(), 0);
        assert_eq!(client.list_accounts().len(), 2);
        // A v2 payload is still merged by id only, as before: the re-id'd copy of A
        // is new by id (b@example.com already came in with its id above).
        assert_eq!(client.apply_import(legacy, true, false).unwrap(), 1);
        std::fs::remove_dir_all(directory).unwrap();
    }

    struct EditingBackend {
        client: Weak<OtpClient>,
        remote: Vec<u8>,
    }

    impl SyncBackend for EditingBackend {
        fn fetch(&self) -> Result<Option<RemoteBlob>, OtpError> {
            let client = self.client.upgrade().unwrap();
            assert!(client.inner.try_lock().is_ok());
            client.add_from_uri(HOTP_URI.into())?;
            Ok(Some(RemoteBlob {
                data: self.remote.clone(),
                etag: Some("revision".into()),
            }))
        }

        fn store(&self, _: Vec<u8>, if_match: Option<String>) -> Result<String, OtpError> {
            assert_eq!(if_match.as_deref(), Some("revision"));
            assert!(self.client.upgrade().unwrap().inner.try_lock().is_ok());
            Ok("updated".into())
        }
    }

    #[test]
    fn sync_callbacks_can_edit_locally_and_stale_sync_cannot_commit() {
        let (directory, client) = client();
        let mut remote = client.lock().vault.clone();
        remote
            .payload_mut()
            .accounts
            .push(otpeek_core::parse_otpauth_uri(HOTP_URI, now_ms()).unwrap());
        let data = remote.to_bytes(now_ms()).unwrap();
        client.set_sync_backend(Arc::new(EditingBackend {
            client: Arc::downgrade(&client),
            remote: data,
        }));

        assert!(matches!(client.sync(now_ms()), Err(OtpError::Io { .. })));
        assert_eq!(client.list_accounts().len(), 1);
        assert_ne!(
            client.list_accounts()[0].id,
            remote.payload().accounts[0].id
        );
        client.reload().unwrap();
        assert_eq!(client.list_accounts().len(), 1);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn totp_codes_match_the_rfc_for_every_algorithm_after_an_edit() {
        let (directory, client) = client();
        let cases = [
        ("SHA1", "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", "94287082"),
        (
            "SHA256",
            "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA",
            "46119246",
        ),
        (
            "SHA512",
            "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA",
            "90693936",
        ),
    ];
        for (algorithm, secret, expected) in cases {
            let uri = format!(
                "otpauth://totp/{algorithm}?secret={secret}&algorithm={algorithm}&digits=8"
            );
            let mut account = client.add_from_uri(uri).unwrap().remove(0);
            // Check the conversion out of the core separately from the round trip.
            let expected_algorithm = match algorithm {
                "SHA1" => HashAlgorithm::Sha1,
                "SHA256" => HashAlgorithm::Sha256,
                _ => HashAlgorithm::Sha512,
            };
            assert_eq!(account.algorithm, expected_algorithm);
            account.account_name = format!("edited {algorithm}");
            client.update_account(account.clone()).unwrap();
            client.reload().unwrap();
            assert_eq!(
                client.code(account.id.clone(), 59_000).unwrap().code,
                expected
            );
            let batch = client.codes_at(59_000);
            let row = batch
                .iter()
                .find(|row| row.account.id == account.id)
                .unwrap();
            assert_eq!(row.code.code, expected);
        }
        std::fs::remove_dir_all(directory).unwrap();
    }

    struct MemoryBackend(Mutex<Vec<u8>>);

    impl SyncBackend for MemoryBackend {
        fn fetch(&self) -> Result<Option<RemoteBlob>, OtpError> {
            Ok(Some(RemoteBlob {
                data: self.0.lock().unwrap().clone(),
                etag: Some("revision".into()),
            }))
        }
        fn store(&self, data: Vec<u8>, if_match: Option<String>) -> Result<String, OtpError> {
            assert_eq!(if_match.as_deref(), Some("revision"));
            *self.0.lock().unwrap() = data;
            Ok("updated".into())
        }
    }

    #[test]
    fn a_successful_sync_reaches_memory_the_file_and_the_remote() {
        let (directory, client) = client();
        let mut other = client.lock().vault.clone();
        let theirs = otpeek_core::parse_otpauth_uri(HOTP_URI, now_ms()).unwrap();
        other.payload_mut().accounts.push(theirs.clone());
        let backend = Arc::new(MemoryBackend(Mutex::new(other.to_bytes(now_ms()).unwrap())));
        let mine = client.add_from_uri(HOTP_URI.into()).unwrap().remove(0);

        client.set_sync_backend(backend.clone());
        let outcome = client.sync(now_ms()).unwrap();
        assert!(outcome.pushed && outcome.pulled);

        let path = directory.join("vault.otpvault");
        let reopened =
            OtpClient::open_with_key(path.to_str().unwrap().into(), client.vault_key()).unwrap();
        for vault in [&client, &reopened] {
            assert!(vault.get_account(mine.id.clone()).is_some());
            assert!(vault.get_account(theirs.id.clone()).is_some());
            assert_eq!(vault.list_accounts().len(), 2);
        }
        let remote = client
            .lock()
            .vault
            .open_peer(&backend.0.lock().unwrap())
            .unwrap();
        assert_eq!(remote.payload().accounts.len(), 2);
        // The new file revision is remembered, so the next edit is not stale.
        client.next_hotp(mine.id).unwrap();
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn deleting_a_folder_keeps_its_accounts() {
        let (directory, client) = client();
        let folder = client
            .add_folder(OtpFolder {
                id: String::new(),
                name: "Work".into(),
                icon: None,
                color: None,
                sort_order: 0,
                created_at: 0,
                updated_at: 0,
                deleted_at: None,
            })
            .unwrap();
        let mut account = client.add_from_uri(HOTP_URI.into()).unwrap().remove(0);
        account.folder_id = Some(folder.id.clone());
        client.update_account(account.clone()).unwrap();

        client.delete_folder(folder.id).unwrap();
        client.reload().unwrap();
        assert!(client.list_folders().is_empty());
        let kept = client.get_account(account.id).unwrap();
        assert_eq!(kept.folder_id, None);
        assert_eq!(kept.secret, account.secret);
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn deleting_a_folder_does_not_undo_a_deletion_on_another_device() {
        let (directory, client) = client();
        let mut account = client.add_from_uri(HOTP_URI.into()).unwrap().remove(0);
        let folder = client
            .add_folder(OtpFolder {
                id: String::new(),
                name: "Work".into(),
                icon: None,
                color: None,
                sort_order: 0,
                created_at: 0,
                updated_at: 0,
                deleted_at: None,
            })
            .unwrap();
        account.folder_id = Some(folder.id.clone());
        let account = client.update_account(account).unwrap();
        // The other device deletes the account a little later, before this one
        // removes the folder.
        let mut other = client.lock().vault.payload().clone();
        other.accounts[0].deleted_at = Some(account.updated_at + 5);
        other.accounts[0].updated_at = account.updated_at + 5;
        std::thread::sleep(std::time::Duration::from_millis(20));
        client.delete_folder(folder.id).unwrap();

        let local = client.lock().vault.payload().clone();
        let (merged, _) = otpeek_sync::SyncEngine::merge(&local, &other);
        assert!(merged.accounts[0].deleted_at.is_some());
        std::fs::remove_dir_all(directory).unwrap();
    }

    #[test]
    fn saving_an_unchanged_record_is_not_an_edit() {
        let (directory, client) = client();
        let account = client.add_from_uri(HOTP_URI.into()).unwrap().remove(0);
        std::thread::sleep(std::time::Duration::from_millis(5));
        client.update_account(account.clone()).unwrap();
        let saved = client.get_account(account.id.clone()).unwrap();
        assert_eq!(saved.updated_at, account.updated_at);

        let folder = client
            .add_folder(OtpFolder {
                id: String::new(),
                name: "Work".into(),
                icon: None,
                color: None,
                sort_order: 0,
                created_at: 0,
                updated_at: 0,
                deleted_at: None,
            })
            .unwrap();
        std::thread::sleep(std::time::Duration::from_millis(5));
        let saved = client.update_folder(folder.clone()).unwrap();
        assert_eq!(saved.updated_at, folder.updated_at);
        std::fs::remove_dir_all(directory).unwrap();
    }
}

fn is_same_login(existing: &otpeek_core::OtpAccount, new: &otpeek_core::OtpAccount) -> bool {
    existing.deleted_at.is_none()
        && existing.secret == new.secret
        && existing.issuer == new.issuer
        && existing.account_name == new.account_name
        && existing.otp_type == new.otp_type
        && existing.algorithm == new.algorithm
        && existing.digits == new.digits
        && existing.period == new.period
}

// ---------------------------------------------------------------------------
// Free functions (widget preview, validation UX)
// ---------------------------------------------------------------------------

#[uniffi::export]
pub fn parse_otpauth_uri(uri: String, now_ms: i64) -> Result<OtpAccount, OtpError> {
    let account = otpeek_core::parse_otpauth_uri(&uri, now_ms)?;
    Ok(account.into())
}

/// Which QR code of a Google Authenticator export this is, or nothing for any other text.
/// A large export is split into several codes, and each holds only its own accounts.
#[uniffi::export]
pub fn export_qr_code(uri: String) -> Option<ExportQrCode> {
    let batch = otpeek_core::parse_migration_batch(&uri, 0).ok()?;
    let clamp = |n: u64| u32::try_from(n).unwrap_or(u32::MAX);
    let number = clamp(batch.batch_index.saturating_add(1));
    Some(ExportQrCode {
        number,
        total: clamp(batch.batch_size).max(number),
        accounts: clamp(batch.accounts.len() as u64),
        export_id: batch.batch_id,
    })
}

#[uniffi::export]
pub fn account_to_uri(account: OtpAccount) -> String {
    let core: otpeek_core::OtpAccount = account.into();
    otpeek_core::to_otpauth_uri(&core)
}

#[uniffi::export]
pub fn validate_secret(secret: String) -> bool {
    otpeek_core::validate_secret(&secret)
}

#[uniffi::export]
pub fn generate_totp_now(
    secret: String,
    algorithm: HashAlgorithm,
    digits: u32,
    period: u32,
    unix_time_secs: i64,
) -> Result<String, OtpError> {
    let code =
        otpeek_core::generate_totp(&secret, algorithm.into(), digits, period, unix_time_secs)?;
    Ok(code)
}
