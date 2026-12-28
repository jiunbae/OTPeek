//! `otpeek` — CLI for the OTPeek vault.
//! See docs/ARCHITECTURE.md §8 (frozen contract).
//!
//! Depends only on otpeek-core / otpeek-vault / otpeek-sync (never otpeek-ffi).

use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{anyhow, bail, Context, Result};
use clap::{Args, Parser, Subcommand};
use otpeek_core::{HashAlgorithm, OtpAccount, OtpFolder, OtpType};
use otpeek_sync::SyncError;
use otpeek_vault::{next_updated_at, Vault, VaultError, VaultPayload};
use serde::{Deserialize, Serialize};

const KEYRING_SERVICE: &str = "otpeek";
const KEYRING_WEBDAV: &str = "otpeek-webdav";
const SYNC_SETUP: &str = "`otpeek sync setup webdav <URL> --user <USER>`";
const QUERY_HELP: &str = "Row number from `otpeek list`, or part of the issuer or account name";

// ---------------------------------------------------------------------------
// CLI definition
// ---------------------------------------------------------------------------

#[derive(Parser)]
#[command(name = "otpeek", version, about = "OTPeek CLI")]
struct Cli {
    /// Path to the vault file (overridden by $OTPEEK_VAULT; default: XDG data dir).
    #[arg(long, global = true)]
    vault: Option<String>,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Create a new vault (prompts for a master password twice).
    #[command(after_help = "Set OTPEEK_VAULT_PASSWORD to skip the prompts.")]
    Init,
    /// Add an account from an otpauth:// URI or from explicit flags.
    Add(AddArgs),
    /// List accounts.
    List(ListArgs),
    /// Print (or copy/watch) the current code for an account.
    Code(CodeArgs),
    /// Print the otpauth:// URI for an account.
    Uri {
        #[arg(help = QUERY_HELP)]
        query: String,
    },
    /// Render the account's otpauth:// URI as a QR code in the terminal.
    Qr {
        #[arg(help = QUERY_HELP)]
        query: String,
    },
    /// Delete (tombstone) an account.
    Rm {
        #[arg(help = QUERY_HELP)]
        query: String,
        /// Delete without asking.
        #[arg(long)]
        yes: bool,
    },
    /// Edit account metadata.
    Edit(EditArgs),
    /// Manage folders.
    Folder {
        #[command(subcommand)]
        action: FolderCmd,
    },
    /// Export a v2 encrypted backup to an unused file path.
    #[command(
        after_help = "The backup password comes from --password-stdin, OTPEEK_BACKUP_PASSWORD, or a prompt."
    )]
    Export {
        /// Path of the backup to create; an existing file is not replaced.
        file: String,
        /// Read the backup password from standard input.
        #[arg(long = "password-stdin")]
        password_stdin: bool,
    },
    /// Import a backup (v2 by default, or legacy v1 with --legacy). Replaces the
    /// whole vault unless --merge is given, after asking if it has accounts.
    #[command(
        after_help = "The backup password comes from OTPEEK_BACKUP_PASSWORD, then OTPEEK_VAULT_PASSWORD, or a prompt."
    )]
    Import {
        /// Backup file to read.
        file: String,
        /// Add the backup's accounts to the vault instead of replacing it.
        #[arg(long)]
        merge: bool,
        /// Replace the vault's accounts without asking.
        #[arg(long, conflicts_with = "merge")]
        yes: bool,
        /// The file is a legacy v1 backup.
        #[arg(long)]
        legacy: bool,
    },
    /// Configure and run sync.
    Sync {
        #[command(subcommand)]
        action: SyncCmd,
    },
    /// Restore a backup file or HTTPS WebDAV URL to an unused vault path.
    #[command(
        after_help = "The backup password comes from OTPEEK_VAULT_PASSWORD (not OTPEEK_BACKUP_PASSWORD) or a prompt, and becomes the master password of the restored vault. Choose an unused destination with OTPEEK_VAULT or --vault. For WebDAV, supply --user or OTP_WEBDAV_USER, and set OTP_WEBDAV_PASSWORD for headless use."
    )]
    Restore(RestoreArgs),
    /// Change the master password.
    #[command(
        after_help = "For unattended use, set OTPEEK_VAULT_PASSWORD to the current password and OTPEEK_NEW_PASSWORD to the new one."
    )]
    Passwd,
    /// Internal: keep `code --copy` available after the command exits.
    #[cfg(target_os = "linux")]
    #[command(hide = true)]
    HoldClipboard,
}

#[derive(Args)]
struct AddArgs {
    /// otpauth:// or otpauth-migration:// URI, or `-` to read one from stdin, which
    /// keeps the secret out of the shell history and the process list.
    uri: Option<String>,
    /// Service name, such as GitHub.
    #[arg(long)]
    issuer: Option<String>,
    /// Account name, such as an email address (required without a URI).
    #[arg(long)]
    account: Option<String>,
    /// Base32 secret, or `-` to read from stdin.
    #[arg(long)]
    secret: Option<String>,
    /// Make a counter-based (HOTP) account instead of a time-based (TOTP) one.
    #[arg(long)]
    hotp: bool,
    /// Code length [default: 6].
    #[arg(long)]
    digits: Option<u32>,
    /// Seconds each TOTP code lasts [default: 30].
    #[arg(long)]
    period: Option<u32>,
    /// sha1, sha256 or sha512 [default: sha1].
    #[arg(long)]
    algorithm: Option<String>,
}

#[derive(Args)]
struct ListArgs {
    /// Show only the accounts in this folder.
    #[arg(long)]
    folder: Option<String>,
    /// Print account metadata as JSON without OTP secrets.
    #[arg(long)]
    json: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct AccountMetadata<'a> {
    id: &'a str,
    #[serde(rename = "type")]
    otp_type: OtpType,
    #[serde(skip_serializing_if = "Option::is_none")]
    issuer: Option<&'a str>,
    account_name: &'a str,
    algorithm: HashAlgorithm,
    digits: u32,
    period: u32,
    counter: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    folder_id: Option<&'a str>,
    is_favorite: bool,
    sort_order: i32,
    #[serde(skip_serializing_if = "Option::is_none")]
    icon: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    color: Option<&'a str>,
    created_at: i64,
    updated_at: i64,
}

impl<'a> From<&'a OtpAccount> for AccountMetadata<'a> {
    fn from(account: &'a OtpAccount) -> Self {
        Self {
            id: &account.id,
            otp_type: account.otp_type,
            issuer: account.issuer.as_deref(),
            account_name: &account.account_name,
            algorithm: account.algorithm,
            digits: account.digits,
            period: account.period,
            counter: account.counter,
            folder_id: account.folder_id.as_deref(),
            is_favorite: account.is_favorite,
            sort_order: account.sort_order,
            icon: account.icon.as_deref(),
            color: account.color.as_deref(),
            created_at: account.created_at,
            updated_at: account.updated_at,
        }
    }
}

#[derive(Args)]
struct CodeArgs {
    #[arg(help = QUERY_HELP)]
    query: String,
    /// Also copy the code to the clipboard.
    #[arg(long)]
    copy: bool,
    /// Keep showing the code and the seconds left until Ctrl-C (ignores --copy and --json).
    #[arg(long)]
    watch: bool,
    /// Print the code and its timing as JSON.
    #[arg(long)]
    json: bool,
    /// Save the next HOTP counter before releasing the current code.
    /// By default, HOTP only peeks at the current code.
    #[arg(long, conflicts_with = "watch")]
    advance: bool,
}

#[derive(Args)]
struct RestoreArgs {
    /// Backup file path or HTTPS WebDAV URL.
    target: String,
    /// WebDAV username. Overrides OTP_WEBDAV_USER and the matching sync configuration.
    #[arg(long, value_parser = clap::builder::NonEmptyStringValueParser::new())]
    user: Option<String>,
}

#[derive(Args)]
struct EditArgs {
    #[arg(help = QUERY_HELP)]
    query: String,
    /// New service name.
    #[arg(long)]
    issuer: Option<String>,
    /// New account name.
    #[arg(long)]
    account: Option<String>,
    /// Move to this existing folder.
    #[arg(long)]
    folder: Option<String>,
    /// Take the account out of its folder.
    #[arg(long = "no-folder")]
    no_folder: bool,
    /// Mark as a favorite.
    #[arg(long)]
    favorite: bool,
    /// Remove the favorite mark.
    #[arg(long = "no-favorite")]
    no_favorite: bool,
}

#[derive(Subcommand)]
enum FolderCmd {
    /// List folders.
    List,
    /// Create a folder.
    Add {
        /// Name of the new folder.
        name: String,
    },
    /// Delete a folder; its accounts are kept.
    Rm {
        /// Name of the folder.
        name: String,
    },
}

#[derive(Subcommand)]
enum SyncCmd {
    /// Choose where to sync.
    Setup {
        #[command(subcommand)]
        backend: SyncBackendCmd,
    },
    /// Merge this vault with the remote one and upload the result.
    #[command(
        after_help = "Set OTP_WEBDAV_PASSWORD to use a WebDAV password other than the saved one."
    )]
    Now,
    /// Show the sync settings.
    Status,
}

#[derive(Subcommand)]
enum SyncBackendCmd {
    /// Sync with a file on a WebDAV server (asks for the password in a terminal).
    Webdav {
        /// HTTPS URL of the vault file.
        url: String,
        /// WebDAV username.
        #[arg(long)]
        user: String,
    },
}

// ---------------------------------------------------------------------------
// Config (sync settings only — never secrets)
// ---------------------------------------------------------------------------

#[derive(Debug, Default, Serialize, Deserialize)]
struct Config {
    #[serde(skip_serializing_if = "Option::is_none")]
    sync: Option<SyncConfig>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct SyncConfig {
    backend: String,
    url: String,
    user: String,
    /// Older versions saved the WebDAV password under the URL alone. Such an
    /// entry belongs to the username configured back then, so this is set once the
    /// URL or username changes or the username has an entry of its own. Absent in
    /// configs written by versions up to 2.1.1.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    ignore_url_only_password: bool,
}

/// What to do with a WebDAV password saved under the URL alone.
#[derive(Debug, Clone, Copy, PartialEq)]
enum UrlOnlyEntry {
    /// The configured username is the one it was saved for.
    Use,
    /// It may belong to another user: say why the password is asked for again.
    Refuse,
    /// The username did not come from the config, so do not even read it.
    Skip,
}

impl SyncConfig {
    fn url_only_entry(&self) -> UrlOnlyEntry {
        if self.ignore_url_only_password {
            UrlOnlyEntry::Refuse
        } else {
            UrlOnlyEntry::Use
        }
    }
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

fn main() {
    let cli = Cli::parse();
    match run(cli) {
        Ok(()) => std::process::exit(0),
        Err(e) => {
            eprintln!("error: {e:#}");
            std::process::exit(1);
        }
    }
}

fn run(cli: Cli) -> Result<()> {
    let vault_flag = cli.vault.clone();
    match cli.command {
        Command::Init => cmd_init(&vault_flag),
        Command::Add(args) => cmd_add(&vault_flag, args),
        Command::List(args) => cmd_list(&vault_flag, args),
        Command::Code(args) => cmd_code(&vault_flag, args),
        Command::Uri { query } => cmd_uri(&vault_flag, &query),
        Command::Qr { query } => cmd_qr(&vault_flag, &query),
        Command::Rm { query, yes } => cmd_rm(&vault_flag, &query, yes),
        Command::Edit(args) => cmd_edit(&vault_flag, args),
        Command::Folder { action } => cmd_folder(&vault_flag, action),
        Command::Export {
            file,
            password_stdin,
        } => cmd_export(&vault_flag, &file, password_stdin),
        Command::Import {
            file,
            merge,
            yes,
            legacy,
        } => cmd_import(&vault_flag, &file, merge, yes, legacy),
        Command::Sync { action } => cmd_sync(&vault_flag, action),
        Command::Restore(args) => cmd_restore(&vault_flag, args),
        Command::Passwd => cmd_passwd(&vault_flag),
        #[cfg(target_os = "linux")]
        Command::HoldClipboard => cmd_hold_clipboard(),
    }
}

// ---------------------------------------------------------------------------
// Path / config helpers
// ---------------------------------------------------------------------------

fn resolve_vault_path(flag: &Option<String>) -> Result<PathBuf> {
    if let Ok(p) = std::env::var("OTPEEK_VAULT") {
        if !p.is_empty() {
            return Ok(PathBuf::from(p));
        }
    }
    if let Some(p) = flag {
        return Ok(PathBuf::from(p));
    }
    let base = dirs::data_dir().ok_or_else(|| anyhow!("cannot determine data directory"))?;
    Ok(base.join("otpeek").join("vault.otpvault"))
}

fn check_new_vault_path(path: &Path) -> Result<()> {
    match path.symlink_metadata() {
        Ok(_) => bail!(
            "vault path already exists at {}; choose an unused path with OTPEEK_VAULT or --vault",
            path.display()
        ),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(err) => Err(err).with_context(|| format!("checking {}", path.display())),
    }
}

fn config_path() -> Result<PathBuf> {
    let base = dirs::config_dir().ok_or_else(|| anyhow!("cannot determine config directory"))?;
    Ok(base.join("otpeek").join("config.toml"))
}

fn read_config() -> Result<Config> {
    let path = config_path()?;
    if !path.exists() {
        return Ok(Config::default());
    }
    let text =
        std::fs::read_to_string(&path).with_context(|| format!("reading {}", path.display()))?;
    // The full error quotes the line, which can be a URL with an access token.
    toml::from_str(&text).map_err(|e| anyhow!("parsing {}: {}", path.display(), e.message()))
}

fn write_config(cfg: &Config) -> Result<()> {
    let path = config_path()?;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let text = toml::to_string_pretty(cfg).context("serializing config")?;
    replace_file(&path, &text).with_context(|| format!("writing {}", path.display()))
}

/// Replaces the file in one step, so an interrupted write cannot leave it empty and
/// a run at the same time never reads half of it. Follows a symlinked config. Where a
/// file can be written but not replaced, such as a bind mount, writes it in place.
fn replace_file(path: &Path, text: &str) -> Result<()> {
    if let Ok(target) = path.canonicalize() {
        use std::io::ErrorKind::{QuotaExceeded, StorageFull};
        match swap_file(&target, text) {
            Ok(()) => return Ok(()),
            // Writing in place would empty the good file first.
            Err(e)
                if e.downcast_ref::<std::io::Error>()
                    .is_some_and(|e| matches!(e.kind(), StorageFull | QuotaExceeded)) =>
            {
                return Err(e)
            }
            Err(_) => {}
        }
    }
    Ok(std::fs::write(path, text)?)
}

fn swap_file(target: &Path, text: &str) -> Result<()> {
    let permissions = target.metadata()?.permissions();
    let dir = target.parent().context("no parent directory")?;
    let mut tmp = tempfile::NamedTempFile::new_in(dir)?;
    tmp.write_all(text.as_bytes())?;
    tmp.as_file().set_permissions(permissions)?;
    tmp.as_file().sync_all()?;
    tmp.persist(target).map_err(|e| e.error)?;
    Ok(())
}

/// The config to write once `used` turned out to have an entry of its own, or None
/// if `sync setup` has changed the settings since they were read.
fn with_own_entry_marker(current: Config, used: &SyncConfig) -> Option<Config> {
    let mut sync = current.sync.filter(|now| now == used)?;
    sync.ignore_url_only_password = true;
    Some(Config { sync: Some(sync) })
}

// ---------------------------------------------------------------------------
// Time / misc helpers
// ---------------------------------------------------------------------------

fn now_ms() -> Result<i64> {
    epoch_ms(SystemTime::now())
}

fn epoch_ms(time: SystemTime) -> Result<i64> {
    let elapsed = time
        .duration_since(UNIX_EPOCH)
        .map_err(|_| anyhow!("the system clock is set to a time before 1970; correct it first"))?;
    Ok(elapsed.as_millis() as i64)
}

fn uuid_new() -> String {
    uuid::Uuid::new_v4().to_string()
}

fn env_password() -> Option<String> {
    std::env::var("OTPEEK_VAULT_PASSWORD")
        .ok()
        .filter(|s| !s.is_empty())
}

/// Password protecting a backup container. Kept separate from the vault
/// password so headless export/import works when the two differ:
/// $OTPEEK_BACKUP_PASSWORD → $OTPEEK_VAULT_PASSWORD → prompt.
fn env_backup_password() -> Option<String> {
    std::env::var("OTPEEK_BACKUP_PASSWORD")
        .ok()
        .filter(|s| !s.is_empty())
}

fn read_stdin_line() -> Result<String> {
    let mut buf = String::new();
    std::io::stdin()
        .read_to_string(&mut buf)
        .context("reading stdin")?;
    Ok(buf.trim_end_matches(['\r', '\n']).to_string())
}

/// The URL parser drops line breaks, so several URIs would be joined into one.
fn read_stdin_uri() -> Result<String> {
    let text = read_stdin_line()?;
    let uri = text.trim();
    if uri.contains(['\r', '\n']) {
        bail!("expected a single URI on stdin");
    }
    Ok(uri.to_string())
}

fn parse_algorithm(s: Option<&str>) -> Result<HashAlgorithm> {
    match s {
        None => Ok(HashAlgorithm::Sha1),
        Some(v) => match v.to_ascii_lowercase().as_str() {
            "sha1" => Ok(HashAlgorithm::Sha1),
            "sha256" => Ok(HashAlgorithm::Sha256),
            "sha512" => Ok(HashAlgorithm::Sha512),
            _ => bail!("unknown algorithm (expected sha1|sha256|sha512)"),
        },
    }
}

// ---------------------------------------------------------------------------
// Master password acquisition
// ---------------------------------------------------------------------------

/// Ask on the terminal. A menu-bar widget, a launcher or a cron job has none
/// and would otherwise see only the tty layer's "Device not configured", so
/// `hint` names what to do instead for this particular password.
fn ask_password(prompt: &str, hint: &str) -> Result<String> {
    rpassword::prompt_password(prompt)
        .with_context(|| format!("could not ask for a password (no terminal?); {hint}"))
}

/// Password for opening an existing vault: $OTPEEK_VAULT_PASSWORD or a prompt.
fn open_password(prompt: &str, hint: &str) -> Result<String> {
    if let Some(p) = env_password() {
        return Ok(p);
    }
    ask_password(prompt, hint)
}

/// A new password protects a new vault or backup, so an empty one is always a mistake,
/// such as a secret manager that printed nothing.
fn not_empty(pw: String, name: &str) -> Result<String> {
    if pw.is_empty() {
        bail!("the {name} password is empty");
    }
    Ok(pw)
}

/// A brand-new master password (init): env fallback for headless use, else
/// prompt twice and confirm.
fn new_master_password() -> Result<String> {
    if let Some(p) = env_password() {
        return Ok(p);
    }
    const HINT: &str = "set $OTPEEK_VAULT_PASSWORD";
    let pw = not_empty(ask_password("New master password: ", HINT)?, "master")?;
    let confirm = ask_password("Confirm master password: ", HINT)?;
    if pw != confirm {
        bail!("passwords do not match");
    }
    Ok(pw)
}

// ---------------------------------------------------------------------------
// Keyring (VMK) — best effort; a failure just falls back to a password prompt.
// ---------------------------------------------------------------------------

fn keyring_get_vmk(path: &Path) -> Option<Vec<u8>> {
    let user = path.to_string_lossy();
    let entry = keyring::Entry::new(KEYRING_SERVICE, &user).ok()?;
    entry.get_secret().ok()
}

fn keyring_store_vmk(path: &Path, vmk: &[u8]) {
    // Skip storing in headless/CI mode (password came from the environment) so
    // integration tests never touch the real platform keystore.
    if env_password().is_some() {
        return;
    }
    let user = path.to_string_lossy();
    if let Ok(entry) = keyring::Entry::new(KEYRING_SERVICE, &user) {
        let _ = entry.set_secret(vmk);
    }
}

fn webdav_keyring_entry(url: &str, user: &str) -> Result<keyring::Entry, keyring::Error> {
    let account = format!("{}:{url}:{user}", url.len());
    keyring::Entry::new(KEYRING_WEBDAV, &account)
}

/// Point `cfg` at the WebDAV vault and save the password with `store`. Without a
/// keystore the settings are still useful, because every sync can take the
/// password from the environment; the returned warning says so. The password
/// must never be written anywhere else.
fn configure_webdav(
    cfg: &mut Config,
    url: String,
    user: String,
    store: impl FnOnce() -> Result<(), keyring::Error>,
) -> Option<String> {
    let same_user = cfg.sync.as_ref().is_some_and(|old| {
        old.backend == "webdav"
            && old.url == url
            && old.user == user
            && !old.ignore_url_only_password
    });
    let saved = store();
    cfg.sync = Some(SyncConfig {
        backend: "webdav".to_string(),
        url,
        user,
        ignore_url_only_password: saved.is_ok() || !same_user,
    });
    let err = match saved.err()? {
        // Its text lists the entries, and their names contain the whole URL.
        keyring::Error::Ambiguous(_) => "it has more than one entry for this login".to_string(),
        err => err.to_string(),
    };
    Some(format!(
        "warning: the WebDAV password was not saved, because the OS keystore did not accept it: {err}\n\
         Set $OTP_WEBDAV_PASSWORD when you run `otpeek sync now`. Without it, sync uses an older password \
         saved for this username, if the keystore still has one, or asks in a terminal.\n\
         Unattended runs also need $OTPEEK_VAULT_PASSWORD when the keystore is unavailable."
    ))
}

/// The entry older versions saved under the URL alone, whoever it belongs to.
fn url_only_webdav_password(url: &str) -> Option<String> {
    keyring::Entry::new(KEYRING_WEBDAV, url)
        .and_then(|entry| entry.get_password())
        .ok()
}

#[derive(Debug, PartialEq)]
enum SavedPassword {
    ForUser(String),
    UrlOnly(String),
}

/// Falls back to the URL-only entry only if `user_entry` does not exist. After any
/// other error this user's own entry may be there but unreadable.
fn choose_saved_password(
    user_entry: Result<String, keyring::Error>,
    policy: UrlOnlyEntry,
    url_only: impl FnOnce() -> Option<String>,
) -> Option<SavedPassword> {
    match user_entry {
        Ok(p) => Some(SavedPassword::ForUser(p)),
        Err(keyring::Error::NoEntry) if policy == UrlOnlyEntry::Use => {
            url_only().map(SavedPassword::UrlOnly)
        }
        Err(_) => None,
    }
}

/// Returns the password and whether it came from the username's own entry.
fn webdav_password(url: &str, user: &str, policy: UrlOnlyEntry) -> Result<(String, bool)> {
    if let Ok(p) = std::env::var("OTP_WEBDAV_PASSWORD") {
        if !p.is_empty() {
            return Ok((p, false));
        }
    }
    let user_entry = webdav_keyring_entry(url, user).and_then(|entry| entry.get_password());
    match choose_saved_password(user_entry, policy, || url_only_webdav_password(url)) {
        Some(SavedPassword::ForUser(p)) => return Ok((p, true)),
        Some(SavedPassword::UrlOnly(p)) => return Ok((p, false)),
        None => {}
    }
    if policy == UrlOnlyEntry::Refuse && url_only_webdav_password(url).is_some() {
        eprintln!(
            "note: an older version saved a WebDAV password for this URL without a username. \
             It may belong to another user, so it is not used. Enter the password for {user} again; \
             {SYNC_SETUP} saves it."
        );
    }
    let p = ask_password("WebDAV password: ", "set $OTP_WEBDAV_PASSWORD")?;
    Ok((p, false))
}

// ---------------------------------------------------------------------------
// Vault session
// ---------------------------------------------------------------------------

struct Session {
    vault: Vault,
    path: PathBuf,
}

impl Session {
    fn save(&mut self) -> Result<()> {
        self.vault.save_to_file(&self.path, now_ms()?)?;
        Ok(())
    }
}

fn open_session(flag: &Option<String>) -> Result<Session> {
    let path = resolve_vault_path(flag)?;
    if !path.exists() {
        bail!("vault not found at {} (run `otpeek init`)", path.display());
    }
    let data = otpeek_vault::read_vault_file(&path)?;

    // An explicit password keeps headless commands independent of the keyring.
    if let Some(pw) = env_password() {
        let vault = Vault::open_with_password(&data, &pw)?;
        return Ok(Session { vault, path });
    }
    if let Some(vmk) = keyring_get_vmk(&path) {
        if let Ok(vault) = Vault::open_with_key(&data, &vmk) {
            return Ok(Session { vault, path });
        }
    }
    let pw = open_password(
        "Master password: ",
        "run `otpeek list` once in a terminal to save the vault key in the OS keystore, \
         or set $OTPEEK_VAULT_PASSWORD",
    )?;
    let vault = Vault::open_with_password(&data, &pw)?;
    keyring_store_vmk(&path, &vault.vmk());
    Ok(Session { vault, path })
}

// ---------------------------------------------------------------------------
// Payload query helpers
// ---------------------------------------------------------------------------

fn live_accounts_sorted(payload: &VaultPayload) -> Vec<OtpAccount> {
    let mut accounts: Vec<OtpAccount> = payload
        .accounts
        .iter()
        .filter(|a| a.deleted_at.is_none())
        .cloned()
        .collect();
    accounts.sort_by(|a, b| {
        a.sort_order.cmp(&b.sort_order).then_with(|| {
            a.issuer
                .as_deref()
                .unwrap_or("")
                .to_lowercase()
                .cmp(&b.issuer.as_deref().unwrap_or("").to_lowercase())
        })
    });
    accounts
}

fn live_folders_sorted(payload: &VaultPayload) -> Vec<OtpFolder> {
    let mut folders: Vec<OtpFolder> = payload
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
    folders
}

fn find_folder_id_by_name(payload: &VaultPayload, name: &str) -> Option<String> {
    payload
        .folders
        .iter()
        .find(|f| f.deleted_at.is_none() && f.name.eq_ignore_ascii_case(name))
        .map(|f| f.id.clone())
}

fn next_sort_order(items: impl Iterator<Item = i32>) -> i32 {
    items.max().map(|m| m + 1).unwrap_or(0)
}

/// Resolve a query (1-based index or fuzzy issuer/account substring) to an
/// index into `accounts`. On ambiguity, print matches and exit(2).
fn resolve_query(accounts: &[OtpAccount], query: &str) -> Result<usize> {
    if let Ok(n) = query.parse::<usize>() {
        if n >= 1 && n <= accounts.len() {
            return Ok(n - 1);
        }
    }
    let q = query.to_lowercase();
    let matches: Vec<usize> = accounts
        .iter()
        .enumerate()
        .filter(|(_, a)| {
            a.issuer
                .as_deref()
                .unwrap_or("")
                .to_lowercase()
                .contains(&q)
                || a.account_name.to_lowercase().contains(&q)
        })
        .map(|(i, _)| i)
        .collect();
    match matches.len() {
        0 => bail!("no account matches '{query}'"),
        1 => Ok(matches[0]),
        _ => {
            eprintln!("ambiguous query '{query}', {} matches:", matches.len());
            for &i in &matches {
                let a = &accounts[i];
                eprintln!(
                    "  {}  {} ({})",
                    i + 1,
                    a.issuer.as_deref().unwrap_or("-"),
                    a.account_name
                );
            }
            std::process::exit(2);
        }
    }
}

// ---------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------

fn cmd_init(flag: &Option<String>) -> Result<()> {
    let path = resolve_vault_path(flag)?;
    check_new_vault_path(&path)?;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let pw = new_master_password()?;
    let mut vault = Vault::create(&pw)?;
    vault.save_to_file(&path, now_ms()?)?;
    keyring_store_vmk(&path, &vault.vmk());
    println!("Created vault at {}", path.display());
    Ok(())
}

fn cmd_add(flag: &Option<String>, args: AddArgs) -> Result<()> {
    let mut session = open_session(flag)?;
    let now = now_ms()?;

    if let Some(uri) = args.uri {
        let uri = if uri == "-" { read_stdin_uri()? } else { uri };
        let mut other_codes = None;
        let accounts = if uri.starts_with("otpauth-migration://") {
            let batch = otpeek_core::parse_migration_batch(&uri, now)?;
            if batch.batch_size > 1 {
                other_codes = Some(format!(
                    "This was QR code {} of {} in the export. Add the other codes too.",
                    batch.batch_index.saturating_add(1),
                    batch.batch_size
                ));
            }
            batch.accounts
        } else {
            vec![otpeek_core::parse_otpauth_uri(&uri, now)?]
        };
        let n = accounts.len();
        for a in accounts {
            session.vault.payload_mut().accounts.push(a);
        }
        session.save()?;
        println!("Added {n} account(s)");
        if let Some(message) = other_codes {
            eprintln!("{message}");
        }
        return Ok(());
    }

    let account_name = args
        .account
        .ok_or_else(|| anyhow!("--account is required (or provide an otpauth:// URI)"))?;
    let secret_raw = match args.secret.as_deref() {
        Some("-") => read_stdin_line()?,
        Some(s) => s.to_string(),
        None => bail!("--secret is required for manual add (use `-` to read from stdin)"),
    };
    let secret = otpeek_core::normalize_secret(&secret_raw)?;
    let algorithm = parse_algorithm(args.algorithm.as_deref())?;
    let otp_type = if args.hotp {
        OtpType::Hotp
    } else {
        OtpType::Totp
    };
    let digits = args.digits.unwrap_or(6);
    let period = args.period.unwrap_or(30);
    otpeek_core::check_code_settings(otp_type, digits, period)?;
    let sort_order = next_sort_order(
        session
            .vault
            .payload()
            .accounts
            .iter()
            .map(|a| a.sort_order),
    );

    let account = OtpAccount {
        id: uuid_new(),
        otp_type,
        secret,
        issuer: args.issuer,
        account_name,
        algorithm,
        digits,
        period,
        counter: 0,
        folder_id: None,
        is_favorite: false,
        sort_order,
        icon: None,
        color: None,
        created_at: now,
        updated_at: now,
        deleted_at: None,
    };
    session.vault.payload_mut().accounts.push(account);
    session.save()?;
    println!("Added account");
    Ok(())
}

fn cmd_list(flag: &Option<String>, args: ListArgs) -> Result<()> {
    let session = open_session(flag)?;
    let payload = session.vault.payload();
    // Number the rows before filtering: `code`, `edit` and `rm` count in the full list.
    let mut accounts: Vec<(usize, OtpAccount)> = (1..).zip(live_accounts_sorted(payload)).collect();

    if let Some(folder_name) = &args.folder {
        let fid = find_folder_id_by_name(payload, folder_name)
            .ok_or_else(|| anyhow!("no folder named '{folder_name}'"))?;
        accounts.retain(|(_, a)| a.folder_id.as_deref() == Some(fid.as_str()));
    }

    if args.json {
        let metadata: Vec<_> = accounts
            .iter()
            .map(|(_, a)| AccountMetadata::from(a))
            .collect();
        println!("{}", serde_json::to_string_pretty(&metadata)?);
        return Ok(());
    }

    let folder_names: std::collections::HashMap<String, String> = payload
        .folders
        .iter()
        .map(|f| (f.id.clone(), f.name.clone()))
        .collect();

    let mut table = comfy_table::Table::new();
    table.set_header(vec!["#", "Issuer", "Account", "Folder", "Fav"]);
    for (number, a) in &accounts {
        let folder = a
            .folder_id
            .as_ref()
            .and_then(|id| folder_names.get(id))
            .cloned()
            .unwrap_or_default();
        table.add_row(vec![
            number.to_string(),
            a.issuer.clone().unwrap_or_default(),
            a.account_name.clone(),
            folder,
            if a.is_favorite {
                "*".to_string()
            } else {
                String::new()
            },
        ]);
    }
    println!("{table}");
    Ok(())
}

fn cmd_code(flag: &Option<String>, args: CodeArgs) -> Result<()> {
    let mut session = open_session(flag)?;
    let accounts = live_accounts_sorted(session.vault.payload());
    let idx = resolve_query(&accounts, &args.query)?;
    let account = &accounts[idx];

    if args.watch {
        return watch_code(account);
    }

    let now = now_ms()?;
    let code = if args.advance {
        if account.otp_type != OtpType::Hotp {
            bail!("--advance requires a HOTP account");
        }
        let next = account
            .counter
            .checked_add(1)
            .ok_or_else(|| anyhow!("HOTP counter is exhausted"))?;
        let code = otpeek_core::generate_code(account, now)?;
        let stored = session
            .vault
            .payload_mut()
            .accounts
            .iter_mut()
            .find(|a| *a == account)
            .ok_or_else(|| anyhow!("account no longer exists"))?;
        stored.counter = next;
        stored.updated_at = stored.updated_at.max(now);
        session.save()?;
        code
    } else {
        otpeek_core::generate_code(account, now)?
    };
    drop(session);
    if args.copy && !args.advance {
        copy_to_clipboard(&code.code)
            .context("could not copy; run without --copy to print the code")?;
    }
    if args.json {
        println!("{}", serde_json::to_string(&code)?);
    } else {
        println!("{}", code.code);
    }
    if args.copy && args.advance {
        copy_to_clipboard(&code.code).context("HOTP counter advanced; use the printed code")?;
    }
    Ok(())
}

fn watch_code(account: &OtpAccount) -> Result<()> {
    if account.otp_type != OtpType::Totp {
        bail!("--watch requires a TOTP account; a HOTP code does not change with time");
    }
    let mut stdout = std::io::stdout();
    loop {
        let now = now_ms()?;
        let code = otpeek_core::generate_code(account, now)?;
        let (remaining, wait) = watch_step(now, code.valid_until);
        write!(stdout, "\r{}  ({remaining:>2}s left) ", code.code)?;
        stdout.flush()?;
        std::thread::sleep(wait);
    }
}

/// Seconds left, rounded up, and how long to wait before the next refresh. Codes
/// change on a whole second, so waking there never leaves an expired code on screen.
fn watch_step(now_ms: i64, valid_until: i64) -> (i64, std::time::Duration) {
    let remaining = ((valid_until - now_ms).max(0) + 999) / 1000;
    let wait = 1000 - now_ms.rem_euclid(1000);
    (remaining, std::time::Duration::from_millis(wait as u64))
}

fn cmd_uri(flag: &Option<String>, query: &str) -> Result<()> {
    let session = open_session(flag)?;
    let accounts = live_accounts_sorted(session.vault.payload());
    let idx = resolve_query(&accounts, query)?;
    println!("{}", otpeek_core::to_otpauth_uri(&accounts[idx]));
    Ok(())
}

fn cmd_qr(flag: &Option<String>, query: &str) -> Result<()> {
    use qrcode::render::unicode;
    let session = open_session(flag)?;
    let accounts = live_accounts_sorted(session.vault.payload());
    let idx = resolve_query(&accounts, query)?;
    let uri = otpeek_core::to_otpauth_uri(&accounts[idx]);
    let code = qrcode::QrCode::new(uri.as_bytes()).context("building QR code")?;
    let rendered = code.render::<unicode::Dense1x2>().quiet_zone(true).build();
    println!("{rendered}");
    Ok(())
}

fn cmd_rm(flag: &Option<String>, query: &str, yes: bool) -> Result<()> {
    let mut session = open_session(flag)?;
    let (id, label) = {
        let accounts = live_accounts_sorted(session.vault.payload());
        let idx = resolve_query(&accounts, query)?;
        let a = &accounts[idx];
        (
            a.id.clone(),
            format!(
                "{} ({})",
                a.issuer.as_deref().unwrap_or("-"),
                a.account_name
            ),
        )
    };

    if !yes {
        print!("Delete {label}? [y/N] ");
        std::io::stdout().flush()?;
        let mut line = String::new();
        std::io::stdin().read_line(&mut line)?;
        if !matches!(line.trim().to_lowercase().as_str(), "y" | "yes") {
            println!("Aborted; nothing was deleted");
            return Ok(());
        }
    }

    let now = now_ms()?;
    if let Some(a) = session
        .vault
        .payload_mut()
        .accounts
        .iter_mut()
        .find(|a| a.id == id && a.deleted_at.is_none())
    {
        a.deleted_at = Some(now);
        a.updated_at = next_updated_at(a.updated_at, now);
    }
    session.save()?;
    println!("Deleted {label}");
    Ok(())
}

fn cmd_edit(flag: &Option<String>, args: EditArgs) -> Result<()> {
    if args.favorite && args.no_favorite {
        bail!("--favorite and --no-favorite are mutually exclusive");
    }
    if args.folder.is_some() && args.no_folder {
        bail!("--folder and --no-folder are mutually exclusive");
    }

    let mut session = open_session(flag)?;

    // Resolve the target id and the new folder id (if any) before mutating.
    let id = {
        let accounts = live_accounts_sorted(session.vault.payload());
        let idx = resolve_query(&accounts, &args.query)?;
        accounts[idx].id.clone()
    };
    let new_folder_id = match (&args.folder, args.no_folder) {
        (Some(name), _) => Some(
            find_folder_id_by_name(session.vault.payload(), name)
                .ok_or_else(|| anyhow!("no folder named '{name}'"))?,
        ),
        _ => None,
    };

    let now = now_ms()?;
    let account = session
        .vault
        .payload_mut()
        .accounts
        .iter_mut()
        .find(|a| a.id == id && a.deleted_at.is_none())
        .ok_or_else(|| anyhow!("account not found"))?;
    let before = account.clone();

    if let Some(issuer) = args.issuer {
        account.issuer = Some(issuer);
    }
    if let Some(name) = args.account {
        account.account_name = name;
    }
    if args.no_folder {
        account.folder_id = None;
    } else if let Some(fid) = new_folder_id {
        account.folder_id = Some(fid);
    }
    if args.favorite {
        account.is_favorite = true;
    }
    if args.no_favorite {
        account.is_favorite = false;
    }
    if *account == before {
        // Saving it anyway could win over a real edit on another device.
        println!("Nothing to change");
        return Ok(());
    }
    account.updated_at = next_updated_at(account.updated_at, now);

    session.save()?;
    println!("Updated account");
    Ok(())
}

fn cmd_folder(flag: &Option<String>, action: FolderCmd) -> Result<()> {
    match action {
        FolderCmd::List => {
            let session = open_session(flag)?;
            let folders = live_folders_sorted(session.vault.payload());
            if folders.is_empty() {
                println!("(no folders)");
            } else {
                for f in folders {
                    println!("{}", f.name);
                }
            }
            Ok(())
        }
        FolderCmd::Add { name } => {
            let mut session = open_session(flag)?;
            if find_folder_id_by_name(session.vault.payload(), &name).is_some() {
                bail!("folder '{name}' already exists");
            }
            let now = now_ms()?;
            let sort_order =
                next_sort_order(session.vault.payload().folders.iter().map(|f| f.sort_order));
            let folder = OtpFolder {
                id: uuid_new(),
                name: name.clone(),
                icon: None,
                color: None,
                sort_order,
                created_at: now,
                updated_at: now,
                deleted_at: None,
            };
            session.vault.payload_mut().folders.push(folder);
            session.save()?;
            println!("Added folder '{name}'");
            Ok(())
        }
        FolderCmd::Rm { name } => {
            let mut session = open_session(flag)?;
            let id = find_folder_id_by_name(session.vault.payload(), &name)
                .ok_or_else(|| anyhow!("no folder named '{name}'"))?;
            let now = now_ms()?;
            let payload = session.vault.payload_mut();
            if let Some(f) = payload
                .folders
                .iter_mut()
                .find(|f| f.id == id && f.deleted_at.is_none())
            {
                f.deleted_at = Some(now);
                f.updated_at = next_updated_at(f.updated_at, now);
            }
            for a in payload.accounts.iter_mut() {
                if a.folder_id.as_deref() == Some(id.as_str()) {
                    a.folder_id = None;
                    // Newer than a stale copy elsewhere, but older than any real edit or
                    // deletion made since: the user did not touch this account.
                    a.updated_at = a.updated_at.saturating_add(1);
                }
            }
            session.save()?;
            println!("Removed folder '{name}'");
            Ok(())
        }
    }
}

fn cmd_export(flag: &Option<String>, file: &str, password_stdin: bool) -> Result<()> {
    if is_url(file)? {
        bail!("export writes a file, not a URL");
    }
    let session = open_session(flag)?;
    let pw = if password_stdin {
        not_empty(read_stdin_line()?, "backup")?
    } else if let Some(pw) = env_backup_password() {
        pw
    } else {
        const HINT: &str = "set $OTPEEK_BACKUP_PASSWORD or use --password-stdin";
        let pw = not_empty(ask_password("Backup password: ", HINT)?, "backup")?;
        let confirm = ask_password("Confirm backup password: ", HINT)?;
        if pw != confirm {
            bail!("passwords do not match");
        }
        pw
    };

    let payload = session.vault.payload().clone();
    let mut container = Vault::create(&pw)?;
    *container.payload_mut() = payload;
    match container.save_to_file(Path::new(file), now_ms()?) {
        // For a new file this means that something is already there.
        Err(VaultError::StaleFile) => {
            bail!("the output file already exists; choose an unused output path")
        }
        saved => saved.context("creating the backup file")?,
    }
    println!("Exported backup to {file}");
    Ok(())
}

/// The errors do not repeat the name: it can be a mistyped URL with a password or
/// token in it.
fn read_backup_file(file: &str) -> Result<Vec<u8>> {
    otpeek_vault::read_vault_file(Path::new(file)).context("reading the backup file")
}

fn cmd_import(
    flag: &Option<String>,
    file: &str,
    merge: bool,
    yes: bool,
    legacy: bool,
) -> Result<()> {
    if is_url(file)? {
        bail!("import reads a file; `otpeek restore` takes a URL");
    }
    let mut session = open_session(flag)?;
    let replaced = live_accounts_sorted(session.vault.payload()).len();
    if !merge && read_config()?.sync.is_some() {
        // The server still has the replaced accounts, and its deletions are newer than the
        // backup, so a sync would undo the import even if this vault is empty now.
        bail!(
            "sync is set up, so the next sync could undo this import; nothing was changed\n\
             Use --merge to add the backup's accounts, or `otpeek restore` with an unused --vault path."
        );
    }
    let data = read_backup_file(file)?;
    let pw = match env_backup_password() {
        Some(p) => p,
        None => open_password("Backup password: ", "set $OTPEEK_BACKUP_PASSWORD")?,
    };

    let payload = if legacy {
        let mut payload = otpeek_vault::import_backup_v1(&data, &pw, now_ms()?)?;
        if merge {
            // v1 has no account ids; skip accounts this vault already has.
            otpeek_vault::drop_v1_duplicates(&mut payload, session.vault.payload());
        }
        payload
    } else {
        Vault::open_with_password(&data, &pw)?.payload().clone()
    };

    if !merge && replaced > 0 && !yes {
        let new = live_accounts_sorted(&payload).len();
        print!(
            "Replace the {replaced} account(s) in this vault with {new} from the backup? [y/N] "
        );
        std::io::stdout().flush()?;
        let mut line = String::new();
        std::io::stdin().read_line(&mut line)?;
        if !matches!(line.trim().to_lowercase().as_str(), "y" | "yes") {
            bail!("nothing was changed; use --yes to replace the vault, or --merge to add to it");
        }
    }

    let count = apply_import(session.vault.payload_mut(), payload, merge, now_ms()?);
    session.save()?;
    println!("Imported {count} entities");
    Ok(())
}

/// merge=false replaces the payload; merge=true adds unknown ids and
/// resurrects locally-tombstoned entities that are live in the backup
/// (updated_at is bumped so a later sync doesn't re-delete them via LWW). An account that
/// is live on both sides stays as it is; a different secret becomes a second account.
fn apply_import(local: &mut VaultPayload, payload: VaultPayload, merge: bool, now_ms: i64) -> u32 {
    if !merge {
        let accounts = payload.accounts.iter().filter(|a| a.deleted_at.is_none());
        let folders = payload.folders.iter().filter(|f| f.deleted_at.is_none());
        let live = accounts.count() + folders.count();
        *local = payload;
        return live as u32;
    }
    let mut imported = 0u32;
    for f in payload.folders {
        if f.deleted_at.is_some() {
            continue;
        }
        match local.folders.iter().position(|e| e.id == f.id) {
            Some(i) => {
                if local.folders[i].deleted_at.is_some() {
                    let mut restored = f;
                    restored.updated_at = next_updated_at(local.folders[i].updated_at, now_ms);
                    local.folders[i] = restored;
                    imported += 1;
                }
            }
            None => {
                local.folders.push(f);
                imported += 1;
            }
        }
    }
    for a in payload.accounts {
        if a.deleted_at.is_some() {
            continue;
        }
        match local.accounts.iter().position(|e| e.id == a.id) {
            Some(i) => {
                if local.accounts[i].deleted_at.is_some() {
                    let mut restored = a;
                    // Codes used after the backup was made must not come back.
                    restored.counter = restored.counter.max(local.accounts[i].counter);
                    restored.updated_at = next_updated_at(local.accounts[i].updated_at, now_ms);
                    local.accounts[i] = restored;
                    imported += 1;
                } else if let Some(other) =
                    otpeek_vault::account_with_other_secret(&local.accounts, &a, now_ms)
                {
                    local.accounts.push(other);
                    imported += 1;
                }
            }
            None => {
                local.accounts.push(a);
                imported += 1;
            }
        }
    }
    imported
}

fn cmd_sync(flag: &Option<String>, action: SyncCmd) -> Result<()> {
    match action {
        SyncCmd::Setup { backend } => match backend {
            SyncBackendCmd::Webdav { url, user } => {
                otpeek_sync::webdav::WebDavBackend::validate_url(&url)?;
                let pw = ask_password("WebDAV password: ", "run this command in a terminal")?;
                let mut cfg = read_config()?;
                let warning = configure_webdav(&mut cfg, url.clone(), user.clone(), || {
                    webdav_keyring_entry(&url, &user)?.set_password(&pw)
                });
                write_config(&cfg)?;
                println!("Configured WebDAV sync -> {}", server_of(&url));
                if let Some(warning) = warning {
                    eprintln!("{warning}");
                }
                Ok(())
            }
        },
        SyncCmd::Now => {
            let cfg = read_config()?;
            let sc = cfg
                .sync
                .ok_or_else(|| anyhow!("sync not configured (run {SYNC_SETUP})"))?;
            let backend = build_backend(&sc)?;
            let mut session = open_session(flag)?;
            session.vault.check_file_revision(&session.path)?;
            let outcome =
                otpeek_sync::SyncEngine::sync(&mut session.vault, backend.as_ref(), now_ms()?)
                    .map_err(|err| with_advice(err, sync_advice))?;
            if let Err(err) = session.save() {
                if matches!(
                    err.downcast_ref::<VaultError>(),
                    Some(VaultError::StaleFile)
                ) {
                    return Err(err.context(
                        "local save conflicted after remote sync; rerun `otpeek sync now`",
                    ));
                }
                return Err(err);
            }
            println!(
                "Sync complete: pushed={} pulled={} merged_changes={}",
                outcome.pushed, outcome.pulled, outcome.merged_changes
            );
            Ok(())
        }
        SyncCmd::Status => {
            let cfg = read_config()?;
            match cfg.sync {
                Some(sc) => {
                    println!("Sync backend: {}", sc.backend);
                    println!("Server:       {}", server_of(&sc.url));
                    println!("User:         {}", sc.user);
                }
                None => println!("Sync not configured"),
            }
            Ok(())
        }
    }
}

/// Scheme, host and port: a share link has its access token in the rest of the URL.
fn server_of(url: &str) -> String {
    let (scheme, rest) = url.split_once("://").unwrap_or(("", url));
    let authority = rest.split(['/', '?', '#']).next().unwrap_or_default();
    let host = authority.rsplit('@').next().unwrap_or_default();
    format!("{scheme}://{host}")
}

fn with_advice(err: SyncError, advice: fn(&SyncError) -> Option<String>) -> anyhow::Error {
    match advice(&err) {
        Some(advice) => anyhow!("{err}\n{advice}"),
        None => err.into(),
    }
}

/// The status in the WebDAV backend's "http <code>" error.
fn http_status(err: &SyncError) -> Option<u16> {
    match err {
        SyncError::Backend(msg) => msg.strip_prefix("http ")?.parse().ok(),
        _ => None,
    }
}

/// What to do about a failed `sync now`.
fn sync_advice(err: &SyncError) -> Option<String> {
    if let SyncError::Vault(VaultError::WrongKey) = err {
        return Some(format!(
            "The remote file does not open with this vault's key: it was probably made by a separate \
             `otpeek init`, or is damaged. To use the remote vault, run `otpeek restore <URL> --user <USER>` \
             with an unused --vault path. To keep this one, give it an unused URL with {SYNC_SETUP}."
        ));
    }
    if let SyncError::Auth(_) = err {
        return Some(format!(
            "The server refused the login. Check the username with `otpeek sync status` and that it may \
             read and write this file. Save the password again with {SYNC_SETUP}; \
             $OTP_WEBDAV_PASSWORD, if set, is used instead of the saved one."
        ));
    }
    if matches!(err, SyncError::Conflict) {
        return Some("Run `otpeek sync now` again.".to_string());
    }
    match http_status(err)? {
        409 => Some(
            "The server reported a conflict. Check that the folder in the URL exists on the server, \
             then run `otpeek sync now` again."
                .to_string(),
        ),
        300..=399 => Some(format!(
            "The server redirected the request, and redirects are not followed. \
             Set the final address of the file with {SYNC_SETUP}."
        )),
        _ => None,
    }
}

/// What to do about a failed `restore` from a URL, which only downloads.
fn restore_advice(err: &SyncError) -> Option<String> {
    if let SyncError::Auth(_) = err {
        return Some(
            "The server refused the login. Check --user or $OTP_WEBDAV_USER, and set \
             $OTP_WEBDAV_PASSWORD to the password for that user."
                .to_string(),
        );
    }
    match http_status(err)? {
        300..=399 => Some(
            "The server redirected the request, and redirects are not followed. \
             Use the final address of the file."
                .to_string(),
        ),
        _ => None,
    }
}

fn build_backend(sc: &SyncConfig) -> Result<Box<dyn otpeek_sync::SyncBackend>> {
    match sc.backend.as_str() {
        "webdav" => {
            otpeek_sync::webdav::WebDavBackend::validate_url(&sc.url)?;
            let (pw, own_entry) = webdav_password(&sc.url, &sc.user, sc.url_only_entry())?;
            if own_entry && !sc.ignore_url_only_password {
                // Versions 2.1.0 and 2.1.1 could change the username without leaving
                // a marker. Best effort: sync itself does not depend on it.
                // The keystore may have waited for the user, so read the settings again.
                if let Some(cfg) = read_config()
                    .ok()
                    .and_then(|cfg| with_own_entry_marker(cfg, sc))
                {
                    let _ = write_config(&cfg);
                }
            }
            Ok(Box::new(otpeek_sync::webdav::WebDavBackend::new(
                sc.url.clone(),
                sc.user.clone(),
                pw,
            )))
        }
        other => bail!("unknown sync backend '{other}'"),
    }
}

fn restore_webdav_user(
    target: &str,
    user: Option<String>,
    env_user: Option<String>,
    load_config: impl FnOnce() -> Result<Config>,
) -> Result<(String, UrlOnlyEntry)> {
    if let Some(user) = user.or_else(|| env_user.filter(|user| !user.is_empty())) {
        return Ok((user, UrlOnlyEntry::Skip));
    }

    load_config()?
        .sync
        .filter(|sc| sc.backend == "webdav" && sc.url == target && !sc.user.is_empty())
        .map(|sc| {
            let policy = sc.url_only_entry();
            (sc.user, policy)
        })
        .ok_or_else(|| anyhow!("WebDAV user unknown; pass --user or set OTP_WEBDAV_USER"))
}

/// A mistyped URL must not be taken for a file name: the "cannot read" error
/// would repeat it, along with any password or token in it.
fn is_url(target: &str) -> Result<bool> {
    let Some((scheme, _)) = target.split_once("://") else {
        return Ok(false);
    };
    if scheme.eq_ignore_ascii_case("https") || scheme.eq_ignore_ascii_case("http") {
        return Ok(true);
    }
    bail!("expected a backup file or an https:// URL");
}

fn cmd_restore(flag: &Option<String>, args: RestoreArgs) -> Result<()> {
    let path = resolve_vault_path(flag)?;
    check_new_vault_path(&path)?;
    let target = args.target.as_str();

    let blob = if is_url(target)? {
        otpeek_sync::webdav::WebDavBackend::validate_url(target)?;
        let (user, policy) = restore_webdav_user(
            target,
            args.user,
            std::env::var("OTP_WEBDAV_USER").ok(),
            read_config,
        )?;
        let (pw, _) = webdav_password(target, &user, policy)?;
        let backend = otpeek_sync::webdav::WebDavBackend::new(target.to_string(), user, pw);
        let remote = otpeek_sync::SyncBackend::fetch(&backend)
            .map_err(|err| with_advice(err, restore_advice))?
            .ok_or_else(|| anyhow!("no remote vault found"))?;
        remote.data
    } else {
        if args.user.is_some() {
            bail!("--user requires a WebDAV URL");
        }
        read_backup_file(target)?
    };

    let pw = open_password(
        "Master password of the backup: ",
        "set $OTPEEK_VAULT_PASSWORD to the master password of the backup",
    )?;
    let mut vault = Vault::open_with_password(&blob, &pw)?;
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    vault.restore_to_new_file(&path, now_ms()?)?;
    keyring_store_vmk(&path, &vault.vmk());
    println!("Restored vault to {}", path.display());
    Ok(())
}

fn cmd_passwd(flag: &Option<String>) -> Result<()> {
    let mut session = open_session(flag)?;
    let old = if let Some(p) = env_password() {
        p
    } else {
        ask_password("Current master password: ", "set $OTPEEK_VAULT_PASSWORD")?
    };
    let new = if let Ok(p) = std::env::var("OTPEEK_NEW_PASSWORD") {
        if p.is_empty() {
            bail!("OTPEEK_NEW_PASSWORD is empty");
        }
        p
    } else {
        const HINT: &str = "set $OTPEEK_NEW_PASSWORD";
        let pw = not_empty(ask_password("New master password: ", HINT)?, "master")?;
        let confirm = ask_password("Confirm new master password: ", HINT)?;
        if pw != confirm {
            bail!("passwords do not match");
        }
        pw
    };

    session.vault.change_password(&old, &new)?;
    session.save()?;
    println!("Master password changed");
    Ok(())
}

#[cfg(not(target_os = "linux"))]
fn copy_to_clipboard(text: &str) -> Result<()> {
    let mut clipboard = arboard::Clipboard::new().context("opening clipboard")?;
    let set = clipboard.set();
    // Ask clipboard history tools and Windows cloud sync not to keep the code.
    #[cfg(target_os = "macos")]
    let set = {
        use arboard::SetExtApple;
        set.exclude_from_history()
    };
    #[cfg(windows)]
    let set = {
        use arboard::SetExtWindows;
        set.exclude_from_history().exclude_from_cloud()
    };
    set.text(text.to_string()).context("writing clipboard")?;
    Ok(())
}

/// On Linux the clipboard is served by the process that wrote it, so the text would
/// be gone as soon as this command exits. A background copy of `otpeek` keeps it.
#[cfg(target_os = "linux")]
fn copy_to_clipboard(text: &str) -> Result<()> {
    use std::os::unix::process::CommandExt;
    use std::process::{Command, Stdio};

    let mut clipboard = arboard::Clipboard::new().context("opening clipboard")?;
    // This path still works if an upgrade has just replaced the binary.
    let mut command = Command::new("/proc/self/exe");
    // The code goes through stdin: arguments are visible to other users. The holder
    // needs none of the passwords, and must not keep the caller's pipes open.
    for name in [
        "OTPEEK_VAULT_PASSWORD",
        "OTPEEK_BACKUP_PASSWORD",
        "OTPEEK_NEW_PASSWORD",
        "OTP_WEBDAV_PASSWORD",
    ] {
        command.env_remove(name);
    }
    let mut holder = command
        .arg("hold-clipboard")
        .current_dir("/")
        .process_group(0)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .context("keeping the clipboard")?;
    if let Some(mut stdin) = holder.stdin.take() {
        stdin
            .write_all(text.as_bytes())
            .context("writing clipboard")?;
    }
    for _ in 0..40 {
        // Checked first: a clipboard manager may take the text over and end the holder.
        let exited = holder.try_wait()?.is_some();
        if clipboard.get_text().is_ok_and(|current| current == text) {
            return Ok(());
        }
        if exited {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    let _ = holder.kill();
    let _ = holder.wait();
    bail!("the clipboard did not accept the code");
}

/// Serves the text on stdin until something else is copied or a minute has passed.
#[cfg(target_os = "linux")]
fn cmd_hold_clipboard() -> Result<()> {
    use arboard::SetExtLinux;
    use std::time::{Duration, Instant};

    let text = std::io::read_to_string(std::io::stdin())?;
    arboard::Clipboard::new()?
        .set()
        .exclude_from_history()
        .wait_until(Instant::now() + Duration::from_secs(60))
        .text(text)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_clock_before_1970_is_an_error() {
        let ms = std::time::Duration::from_millis;
        assert_eq!(epoch_ms(UNIX_EPOCH + ms(1500)).unwrap(), 1500);
        assert!(epoch_ms(UNIX_EPOCH - ms(1)).is_err());
    }

    #[test]
    fn watch_refreshes_when_the_code_expires() {
        let ms = std::time::Duration::from_millis;
        assert_eq!(watch_step(30_000, 60_000), (30, ms(1000)));
        assert_eq!(watch_step(58_700, 60_000), (2, ms(300)));
        assert_eq!(watch_step(59_700, 60_000), (1, ms(300)));
    }

    #[test]
    fn merge_import_keeps_both_secrets_of_one_account() {
        let now = 1_700_000_000_000;
        let account =
            otpeek_core::parse_otpauth_uri("otpauth://totp/a?secret=JBSWY3DPEHPK3PXP", now)
                .unwrap();
        let mut local = VaultPayload {
            accounts: vec![account],
            folders: vec![],
        };
        let mut backup = local.clone();
        backup.accounts[0].secret = "GEZDGNBVGY3TQOJQ".into();

        assert_eq!(apply_import(&mut local, backup.clone(), true, now), 1);
        assert_eq!(apply_import(&mut local, backup, true, now), 0);
        let secrets: Vec<_> = local.accounts.iter().map(|a| a.secret.as_str()).collect();
        assert_eq!(secrets, ["JBSWY3DPEHPK3PXP", "GEZDGNBVGY3TQOJQ"]);
        assert_ne!(local.accounts[0].id, local.accounts[1].id);
    }

    #[test]
    fn merge_import_outlives_a_deletion_from_a_fast_clock() {
        let now = 1_700_000_000_000;
        let account =
            otpeek_core::parse_otpauth_uri("otpauth://totp/a?secret=JBSWY3DPEHPK3PXP", now)
                .unwrap();
        let folder = OtpFolder {
            id: "f".into(),
            name: "F".into(),
            icon: None,
            color: None,
            sort_order: 0,
            created_at: now,
            updated_at: now,
            deleted_at: None,
        };
        let backup = VaultPayload {
            accounts: vec![account],
            folders: vec![folder],
        };
        let deleted = now + 86_400_000;
        let mut remote = backup.clone();
        remote.accounts[0].deleted_at = Some(deleted);
        remote.accounts[0].updated_at = deleted;
        remote.folders[0].deleted_at = Some(deleted);
        remote.folders[0].updated_at = deleted;

        let mut local = remote.clone();
        assert_eq!(apply_import(&mut local, backup, true, now), 2);
        let (merged, _) = otpeek_sync::SyncEngine::merge(&local, &remote);
        assert_eq!(merged.accounts[0].deleted_at, None);
        assert_eq!(merged.accounts[0].secret, "JBSWY3DPEHPK3PXP");
        assert_eq!(merged.folders[0].deleted_at, None);
    }

    #[test]
    fn webdav_restore_user_prefers_explicit_then_env_then_matching_config() {
        let url = "https://example.test/backup.otpvault";
        let unavailable = || bail!("config is unavailable");
        assert_eq!(
            restore_webdav_user(url, Some("flag".into()), Some("env".into()), unavailable).unwrap(),
            ("flag".into(), UrlOnlyEntry::Skip)
        );
        assert_eq!(
            restore_webdav_user(url, None, Some("env".into()), unavailable).unwrap(),
            ("env".into(), UrlOnlyEntry::Skip)
        );
        let configured = || {
            Ok(Config {
                sync: Some(SyncConfig {
                    backend: "webdav".into(),
                    url: url.into(),
                    user: "configured".into(),
                    ignore_url_only_password: false,
                }),
            })
        };
        assert_eq!(
            restore_webdav_user(url, None, Some(String::new()), configured).unwrap(),
            ("configured".into(), UrlOnlyEntry::Use)
        );
        assert!(restore_webdav_user("https://other.test/vault", None, None, configured).is_err());
    }

    #[test]
    fn webdav_settings_survive_a_keystore_failure_without_the_password() {
        use keyring::credential::CredentialApi;

        let url = "https://example.test/vault.otpvault";
        let secret = "do-not-save-me";
        let mock = keyring::mock::MockCredential::default();
        let mut cfg = Config::default();
        let mut configure = || {
            configure_webdav(&mut cfg, url.into(), "me".into(), || {
                mock.set_password(secret)
            })
        };

        assert_eq!(configure(), None);
        assert_eq!(mock.get_password().unwrap(), secret);

        mock.set_error(keyring::Error::NoStorageAccess("locked".into()));
        let warning = configure().expect("a failed save is reported");
        assert!(warning.contains("locked"), "{warning}");
        assert!(warning.contains("$OTP_WEBDAV_PASSWORD"), "{warning}");
        assert!(!warning.contains(secret), "{warning}");
        assert_eq!(
            toml::to_string(&cfg).unwrap(),
            format!("[sync]\nbackend = \"webdav\"\nurl = \"{url}\"\nuser = \"me\"\nignore_url_only_password = true\n")
        );
    }

    #[test]
    fn url_only_password_is_used_only_for_the_username_it_was_saved_for() {
        let url = "https://example.test/vault.otpvault";
        // As written by the released versions, which have no marker.
        let mut cfg: Config = toml::from_str(&format!(
            "[sync]\nbackend = \"webdav\"\nurl = \"{url}\"\nuser = \"alice\"\n"
        ))
        .unwrap();
        let allowed = |cfg: &Config| {
            restore_webdav_user(url, None, None, || {
                Ok(toml::from_str(&toml::to_string(cfg).unwrap()).unwrap())
            })
            .unwrap()
        };
        let mut setup = |user: &str, saved: bool| {
            configure_webdav(&mut cfg, url.into(), user.into(), || {
                saved.then_some(()).ok_or(keyring::Error::NoEntry)
            });
            allowed(&cfg)
        };
        use UrlOnlyEntry::{Refuse, Use};
        assert_eq!(setup("alice", false), ("alice".into(), Use));
        assert_eq!(setup("bob", false), ("bob".into(), Refuse));
        // Nothing records whose entry it is any more, so going back asks again.
        assert_eq!(setup("alice", false), ("alice".into(), Refuse));

        // With an entry of their own the URL-only one is no longer needed.
        cfg.sync.as_mut().unwrap().ignore_url_only_password = false;
        configure_webdav(&mut cfg, url.into(), "alice".into(), || Ok(()));
        assert_eq!(allowed(&cfg), ("alice".into(), Refuse));

        let mut fresh = Config::default();
        configure_webdav(&mut fresh, url.into(), "alice".into(), || {
            Err(keyring::Error::NoEntry)
        });
        assert_eq!(allowed(&fresh), ("alice".into(), Refuse));
    }

    #[test]
    fn marking_an_own_entry_keeps_settings_changed_meanwhile() {
        let sync = |user: &str| SyncConfig {
            backend: "webdav".into(),
            url: "https://example.test/vault.otpvault".into(),
            user: user.into(),
            ignore_url_only_password: false,
        };
        let config = |user| Config {
            sync: Some(sync(user)),
        };
        let marked = with_own_entry_marker(config("alice"), &sync("alice")).unwrap();
        assert!(marked.sync.unwrap().ignore_url_only_password);
        assert!(with_own_entry_marker(config("bob"), &sync("alice")).is_none());
        assert!(with_own_entry_marker(Config::default(), &sync("alice")).is_none());
    }

    #[test]
    fn sync_errors_say_what_to_do_next() {
        let http = |code: u16| SyncError::Backend(format!("http {code}"));
        let auth = || SyncError::Auth("unauthorized".into());
        let advice = |err| sync_advice(&err).unwrap_or_default();

        assert!(advice(SyncError::Vault(VaultError::WrongKey)).contains("otpeek restore"));
        assert!(advice(auth()).contains("sync setup webdav <URL> --user <USER>"));
        assert!(advice(http(409)).contains("folder"));
        assert!(advice(http(301)).contains("redirect"));
        assert!(advice(SyncError::Conflict).contains("sync now"));
        assert_eq!(sync_advice(&http(500)), None);

        assert!(restore_advice(&auth()).unwrap().contains("--user"));
        assert!(restore_advice(&http(302)).unwrap().contains("redirect"));
        assert_eq!(restore_advice(&http(409)), None);

        let message = format!("{:#}", with_advice(http(409), sync_advice));
        assert!(
            message.starts_with("backend error: http 409\n"),
            "{message}"
        );
    }

    #[test]
    fn replacing_the_config_leaves_no_other_file() {
        let dir = tempfile::TempDir::new().unwrap();
        let path = dir.path().join("config.toml");
        replace_file(&path, "old").unwrap();
        replace_file(&path, "new").unwrap();
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "new");
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);

        #[cfg(unix)]
        {
            use std::os::unix::fs::{MetadataExt, PermissionsExt};
            std::fs::set_permissions(&path, PermissionsExt::from_mode(0o640)).unwrap();
            let before = path.metadata().unwrap();
            replace_file(&path, "newer").unwrap();
            let after = path.metadata().unwrap();
            assert_ne!(before.ino(), after.ino(), "replaced, not rewritten");
            assert_eq!(after.permissions().mode() & 0o777, 0o640);

            let link = dir.path().join("link.toml");
            std::os::unix::fs::symlink(&path, &link).unwrap();
            replace_file(&link, "through the link").unwrap();
            assert!(link.is_symlink());
            assert_eq!(std::fs::read_to_string(&path).unwrap(), "through the link");
        }
    }

    #[test]
    fn url_only_password_needs_permission_and_no_entry_for_the_user() {
        use keyring::Error::{NoEntry, NoStorageAccess};
        use UrlOnlyEntry::{Refuse, Skip, Use};

        let old = || Some("old".to_string());
        let unread = || -> Option<String> { panic!("the URL-only entry must not be read") };
        assert_eq!(
            choose_saved_password(Err(NoEntry), Use, old),
            Some(SavedPassword::UrlOnly("old".into()))
        );
        for policy in [Use, Refuse, Skip] {
            assert_eq!(
                choose_saved_password(Ok("own".into()), policy, unread),
                Some(SavedPassword::ForUser("own".into()))
            );
            let locked = Err(NoStorageAccess("locked".into()));
            assert_eq!(choose_saved_password(locked, policy, unread), None);
        }
        for policy in [Refuse, Skip] {
            assert_eq!(choose_saved_password(Err(NoEntry), policy, unread), None);
        }
    }
}
