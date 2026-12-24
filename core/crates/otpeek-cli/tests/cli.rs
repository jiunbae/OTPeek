//! Integration tests for the `otpeek` CLI.
//!
//! These drive the real binary against a temp vault, using `$OTPEEK_VAULT` and
//! `$OTPEEK_VAULT_PASSWORD` so no keyring / interactive prompt is involved.
//! The no-terminal tests drop the password; those look a temp vault's key up in
//! the real keystore (and miss) but never write to it.

use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;

use assert_cmd::Command;
use predicates::prelude::*;
use tempfile::TempDir;

const PW: &str = "test-password-123";
const SECRET: &str = "JBSWY3DPEHPK3PXP";

fn otp(vault: &Path) -> Command {
    let mut cmd = Command::cargo_bin("otpeek").expect("binary builds");
    cmd.env("OTPEEK_VAULT", vault)
        .env("OTPEEK_VAULT_PASSWORD", PW)
        .env_remove("OTPEEK_BACKUP_PASSWORD");
    // Keep the developer's own sync settings out of the tests.
    let home = vault.parent().expect("vault is in a directory");
    cmd.env("HOME", home).env("XDG_CONFIG_HOME", home);
    cmd
}

fn vault_in(dir: &TempDir) -> PathBuf {
    dir.path().join("vault.otpvault")
}

fn init(vault: &Path) {
    otp(vault).arg("init").assert().success();
}

#[test]
fn init_creates_vault_and_lists_empty() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    assert!(v.exists(), "vault file should exist after init");
    otp(&v).arg("list").assert().success();
}

#[test]
fn init_twice_fails() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v).arg("init").assert().failure().code(1);
}

#[test]
fn add_from_uri_then_list_and_code() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v)
        .args([
            "add",
            "otpauth://totp/GitHub:me@example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub",
        ])
        .assert()
        .success();
    otp(&v)
        .arg("list")
        .assert()
        .success()
        .stdout(predicate::str::contains("GitHub"));
    otp(&v)
        .args(["code", "GitHub"])
        .assert()
        .success()
        .stdout(predicate::str::is_match(r"^\d{6}\n$").unwrap());
    otp(&v)
        .args(["code", "GitHub", "--advance"])
        .assert()
        .failure()
        .stdout("")
        .stderr(predicate::str::contains(
            "--advance requires a HOTP account",
        ));
}

#[test]
fn add_manual_and_code() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v)
        .args([
            "add",
            "--issuer",
            "Acme",
            "--account",
            "bob",
            "--secret",
            SECRET,
        ])
        .assert()
        .success();
    otp(&v)
        .args(["code", "Acme"])
        .assert()
        .success()
        .stdout(predicate::str::is_match(r"^\d{6}\n$").unwrap());
}

#[test]
fn list_json_output() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v)
        .args([
            "add",
            "--issuer",
            "Acme",
            "--account",
            "bob",
            "--secret",
            SECRET,
        ])
        .assert()
        .success();
    otp(&v)
        .args(["list", "--json"])
        .assert()
        .success()
        .stdout(predicate::str::contains("accountName"))
        .stdout(predicate::str::contains("Acme"))
        .stdout(predicate::str::contains("\"secret\"").not())
        .stdout(predicate::str::contains(SECRET).not());
}

fn add_hotp(vault: &Path) {
    otp(vault)
        .args([
            "add",
            "otpauth://hotp/Example?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=0",
        ])
        .assert()
        .success();
}

#[test]
fn hotp_peek_and_advance() {
    let dir = TempDir::new().unwrap();
    let vault = vault_in(&dir);
    init(&vault);
    add_hotp(&vault);
    let before = std::fs::read(&vault).unwrap();
    for _ in 0..2 {
        otp(&vault)
            .args(["code", "Example"])
            .assert()
            .success()
            .stdout("755224\n");
    }
    assert_eq!(std::fs::read(&vault).unwrap(), before);
    otp(&vault)
        .args(["code", "Example", "--advance", "--watch"])
        .assert()
        .code(2)
        .stdout("");
    otp(&vault)
        .args(["code", "Example", "--watch"])
        .timeout(Duration::from_secs(30))
        .assert()
        .code(1)
        .stdout("")
        .stderr(predicate::str::contains("--watch requires a TOTP account"));
    otp(&vault)
        .args(["code", "Example", "--advance"])
        .assert()
        .success()
        .stdout("755224\n");
    otp(&vault)
        .args(["code", "Example"])
        .assert()
        .success()
        .stdout("287082\n");

    otp(&vault)
        .args([
            "add",
            "otpauth://hotp/Exhausted?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=18446744073709551615",
        ])
        .assert()
        .success();
    otp(&vault)
        .args(["code", "Exhausted", "--advance"])
        .assert()
        .failure()
        .stdout("")
        .stderr(predicate::str::contains("HOTP counter is exhausted"));
}

#[test]
fn concurrent_hotp_advances_use_consecutive_counters() {
    let dir = TempDir::new().unwrap();
    let vault = vault_in(&dir);
    init(&vault);
    add_hotp(&vault);

    let start = || {
        std::process::Command::new(env!("CARGO_BIN_EXE_otpeek"))
            .env("OTPEEK_VAULT", &vault)
            .env("OTPEEK_VAULT_PASSWORD", PW)
            .args(["code", "Example", "--advance"])
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap()
    };
    let first = start();
    let second = start();
    let mut codes = Vec::new();
    for child in [first, second] {
        let output = child.wait_with_output().unwrap();
        if output.status.success() {
            codes.push(String::from_utf8(output.stdout).unwrap());
        } else {
            assert!(output.stdout.is_empty(), "{output:?}");
            assert!(
                String::from_utf8_lossy(&output.stderr).contains("vault file changed"),
                "{output:?}"
            );
        }
    }
    if codes.len() == 1 {
        let output = otp(&vault)
            .args(["code", "Example", "--advance"])
            .assert()
            .success();
        codes.push(String::from_utf8(output.get_output().stdout.clone()).unwrap());
    }
    codes.sort();
    assert_eq!(codes, ["287082\n", "755224\n"]);
    otp(&vault)
        .args(["code", "Example"])
        .assert()
        .success()
        .stdout("359152\n");
}

#[test]
fn restore_creates_only_a_new_vault() {
    let dir = TempDir::new().unwrap();
    let source = dir.path().join("backup.otpvault");
    init(&source);
    add_hotp(&source);

    let occupied = vault_in(&dir);
    init(&occupied);
    let before = std::fs::read(&occupied).unwrap();
    otp(&occupied)
        .arg("restore")
        .arg(&source)
        .assert()
        .failure()
        .stderr(predicate::str::contains("choose an unused path"));
    assert_eq!(std::fs::read(&occupied).unwrap(), before);

    let fresh = dir.path().join("fresh").join("vault.otpvault");
    otp(&fresh)
        .env_remove("OTPEEK_VAULT")
        .arg("--vault")
        .arg(&fresh)
        .arg("restore")
        .arg(&source)
        .assert()
        .success();
    otp(&fresh)
        .args(["code", "Example"])
        .assert()
        .success()
        .stdout("755224\n");
}

#[test]
fn webdav_restore_rejects_http() {
    let dir = TempDir::new().unwrap();
    let vault = vault_in(&dir);
    otp(&vault)
        .timeout(Duration::from_secs(5))
        .env("OTP_WEBDAV_PASSWORD", "demo")
        .args([
            "restore",
            "http://example.test/backup.otpvault",
            "--user",
            "alice",
        ])
        .assert()
        .failure()
        .stderr(predicate::str::contains("WebDAV requires an HTTPS URL"));
    assert!(!vault.exists());
}

#[test]
fn remove_account() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v)
        .args([
            "add",
            "--issuer",
            "Acme",
            "--account",
            "bob",
            "--secret",
            SECRET,
        ])
        .assert()
        .success();
    otp(&v).args(["rm", "Acme", "--yes"]).assert().success();
    otp(&v)
        .arg("list")
        .assert()
        .success()
        .stdout(predicate::str::contains("Acme").not());
}

#[test]
fn folder_lifecycle() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v).args(["folder", "add", "Work"]).assert().success();
    otp(&v)
        .args(["folder", "list"])
        .assert()
        .success()
        .stdout(predicate::str::contains("Work"));
    otp(&v).args(["folder", "rm", "Work"]).assert().success();
    otp(&v)
        .args(["folder", "list"])
        .assert()
        .success()
        .stdout(predicate::str::contains("Work").not());
}

#[test]
fn numbers_in_a_folder_listing_select_the_same_account() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v).args(["folder", "add", "Work"]).assert().success();
    for issuer in ["Home", "Office"] {
        otp(&v)
            .args(["add", "--issuer", issuer, "--account", "a"])
            .args(["--secret", SECRET])
            .assert()
            .success();
    }
    otp(&v)
        .args(["edit", "Office", "--folder", "Work"])
        .assert()
        .success();

    let out = otp(&v).args(["list", "--folder", "Work"]).output().unwrap();
    let table = String::from_utf8(out.stdout).unwrap();
    let row = table.lines().find(|l| l.contains("Office")).unwrap();
    let number: String = row.chars().filter(char::is_ascii_digit).collect();
    otp(&v).args(["rm", &number, "--yes"]).assert().success();

    otp(&v)
        .arg("list")
        .assert()
        .success()
        .stdout(predicate::str::contains("Home").and(predicate::str::contains("Office").not()));
}

#[test]
fn ambiguous_query_exits_2() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v)
        .args([
            "add",
            "--issuer",
            "GitHub",
            "--account",
            "a",
            "--secret",
            SECRET,
        ])
        .assert()
        .success();
    otp(&v)
        .args([
            "add",
            "--issuer",
            "GitLab",
            "--account",
            "b",
            "--secret",
            SECRET,
        ])
        .assert()
        .success();
    otp(&v).args(["code", "Git"]).assert().code(2);
}

#[test]
fn missing_query_exits_1() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v).args(["code", "nope"]).assert().failure().code(1);
}

/// Runs `otpeek` with no controlling terminal and no password, as a GUI app,
/// widget or launcher does, and returns stderr. The run must fail at once.
#[cfg(unix)]
fn fails_without_terminal(vault: &Path, envs: &[(&str, &str)], args: &[&str]) -> String {
    use std::os::unix::process::CommandExt;

    let mut cmd = std::process::Command::new(assert_cmd::cargo::cargo_bin("otpeek"));
    cmd.env("OTPEEK_VAULT", vault)
        .env_remove("OTPEEK_VAULT_PASSWORD")
        .env_remove("OTPEEK_BACKUP_PASSWORD")
        .envs(envs.iter().copied())
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    // SAFETY: setsid and last_os_error are async-signal-safe.
    unsafe {
        cmd.pre_exec(|| {
            if libc::setsid() == -1 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let out = cmd.output().expect("otpeek runs");
    let stderr = String::from_utf8_lossy(&out.stderr).into_owned();
    assert_eq!(out.status.code(), Some(1), "stderr: {stderr}");
    assert!(out.stdout.is_empty(), "nothing printed without a password");
    assert!(stderr.contains("no terminal"), "stderr: {stderr}");
    stderr
}

#[cfg(unix)]
#[test]
fn without_a_terminal_errors_say_what_to_do() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);

    let stderr = fails_without_terminal(&v, &[], &["code", "alice", "--json"]);
    assert!(stderr.contains("otpeek list"), "stderr: {stderr}");
    assert!(
        stderr.contains("$OTPEEK_VAULT_PASSWORD"),
        "stderr: {stderr}"
    );

    // Restoring has no saved key to fall back on, so only the variable helps.
    let fresh = dir.path().join("fresh.otpvault");
    let stderr = fails_without_terminal(&fresh, &[], &["restore", v.to_str().unwrap()]);
    assert!(
        stderr.contains("$OTPEEK_VAULT_PASSWORD"),
        "stderr: {stderr}"
    );
    assert!(!stderr.contains("otpeek list"), "stderr: {stderr}");
    assert!(!fresh.exists());

    // The vault opens here; it is the backup password that is missing.
    let backup = dir.path().join("backup.otpvault");
    let stderr = fails_without_terminal(
        &v,
        &[("OTPEEK_VAULT_PASSWORD", PW)],
        &["export", backup.to_str().unwrap()],
    );
    assert!(
        stderr.contains("$OTPEEK_BACKUP_PASSWORD"),
        "stderr: {stderr}"
    );
    assert!(!backup.exists());
}

#[test]
fn export_then_import_roundtrip() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v)
        .args([
            "add",
            "--issuer",
            "Acme",
            "--account",
            "bob",
            "--secret",
            SECRET,
        ])
        .assert()
        .success();

    let backup = dir.path().join("backup.otpvault");
    otp(&v)
        .args(["export", backup.to_str().unwrap(), "--password-stdin"])
        .write_stdin(PW)
        .assert()
        .success();
    assert!(backup.exists());

    let dir2 = TempDir::new().unwrap();
    let v2 = vault_in(&dir2);
    init(&v2);
    otp(&v2)
        .args(["import", backup.to_str().unwrap(), "--merge"])
        .assert()
        .success();
    otp(&v2)
        .arg("list")
        .assert()
        .success()
        .stdout(predicate::str::contains("Acme"));
}

#[test]
fn export_refuses_an_empty_password() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    let backup = dir.path().join("backup.otpvault");
    for input in ["", "\n"] {
        otp(&v)
            .args(["export", backup.to_str().unwrap(), "--password-stdin"])
            .write_stdin(input)
            .assert()
            .failure()
            .code(1)
            .stderr(predicate::str::contains("backup password is empty"));
    }
    assert!(!backup.exists(), "no backup is written");
}

#[test]
fn export_cannot_replace_the_active_vault() {
    let dir = TempDir::new().unwrap();
    let vault = vault_in(&dir);
    init(&vault);
    add_hotp(&vault);
    let original = std::fs::read(&vault).unwrap();

    otp(&vault)
        .arg("export")
        .arg(&vault)
        .env("OTPEEK_BACKUP_PASSWORD", "backup-only-pw")
        .assert()
        .failure()
        .stderr(predicate::str::contains(
            "already exists; choose an unused output path",
        ))
        .stderr(predicate::str::contains("reload").not());
    assert_eq!(std::fs::read(&vault).unwrap(), original);
}

#[test]
fn change_password() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v)
        .args([
            "add",
            "--issuer",
            "Acme",
            "--account",
            "bob",
            "--secret",
            SECRET,
        ])
        .assert()
        .success();

    // old = $OTPEEK_VAULT_PASSWORD, new = $OTPEEK_NEW_PASSWORD
    otp(&v)
        .env("OTPEEK_NEW_PASSWORD", "brand-new-pw-456")
        .arg("passwd")
        .assert()
        .success();

    // Opening with the new password succeeds and still shows the account.
    Command::cargo_bin("otpeek")
        .unwrap()
        .env("OTPEEK_VAULT", &v)
        .env("OTPEEK_VAULT_PASSWORD", "brand-new-pw-456")
        .arg("list")
        .assert()
        .success()
        .stdout(predicate::str::contains("Acme"));
}

#[test]
fn uri_roundtrip() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v)
        .args([
            "add",
            "otpauth://totp/GitHub:me@example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub",
        ])
        .assert()
        .success();
    otp(&v)
        .args(["uri", "GitHub"])
        .assert()
        .success()
        .stdout(predicate::str::contains("otpauth://totp/"));
}

#[test]
fn sync_status_when_unconfigured() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    otp(&v)
        .args(["sync", "status"])
        .assert()
        .success()
        .stdout("Sync not configured\n");
}

#[test]
fn merge_import_resurrects_deleted_account() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v)
        .args([
            "add",
            "--issuer",
            "Acme",
            "--account",
            "bob",
            "--secret",
            SECRET,
        ])
        .assert()
        .success();

    // Export with a password DIFFERENT from the vault password, then delete.
    let backup = dir.path().join("backup.otpvault");
    otp(&v)
        .args(["export", backup.to_str().unwrap(), "--password-stdin"])
        .write_stdin("backup-only-pw")
        .assert()
        .success();
    otp(&v).args(["rm", "acme", "--yes"]).assert().success();
    otp(&v)
        .arg("list")
        .assert()
        .success()
        .stdout(predicate::str::contains("Acme").not());

    // Merge import must resurrect the tombstoned account, decrypting the
    // backup via $OTPEEK_BACKUP_PASSWORD (vault stays on $OTPEEK_VAULT_PASSWORD).
    otp(&v)
        .env("OTPEEK_BACKUP_PASSWORD", "backup-only-pw")
        .args(["import", backup.to_str().unwrap(), "--merge"])
        .assert()
        .success()
        .stdout(predicate::str::contains("Imported 1"));
    otp(&v)
        .arg("list")
        .assert()
        .success()
        .stdout(predicate::str::contains("Acme"));
}

#[test]
fn add_reads_a_uri_from_stdin() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    let uri = format!("otpauth://totp/Stdin:me?secret={SECRET}");
    otp(&v)
        .args(["add", "-"])
        .write_stdin(format!("{uri}\n"))
        .assert()
        .success();
    otp(&v)
        .args(["add", "-"])
        .write_stdin(format!("{uri}\n{uri}\n"))
        .assert()
        .failure()
        .stderr(predicate::str::contains("single URI"))
        .stderr(predicate::str::contains(SECRET).not());
    otp(&v).args(["code", "Stdin"]).assert().success();
}

#[test]
fn rejected_values_are_not_repeated_in_errors() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    let mut cases: Vec<Vec<String>> = [
        "otpauth://totp/x?digits=6?secret=",
        "otpauth://totp/x?period=30;secret=",
        "otpauth://totp/x?counter=0;secret=",
        "otpauth://totp/x?algorithm=SHA1;secret=",
        "otpauth://",
    ]
    .iter()
    .map(|prefix| vec!["add".into(), format!("{prefix}{SECRET}")])
    .collect();
    cases.push(
        [
            "add",
            "--account",
            "a",
            "--secret",
            SECRET,
            "--algorithm",
            SECRET,
        ]
        .map(String::from)
        .to_vec(),
    );
    for args in cases {
        let output = otp(&v).args(&args).assert().failure().code(1);
        let stderr = String::from_utf8_lossy(&output.get_output().stderr).to_uppercase();
        assert!(!stderr.contains(SECRET), "{args:?}: {stderr}");
    }
}

#[test]
fn restore_does_not_repeat_a_url_with_a_password() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    for url in [
        "HTTPS://u:url-password@example.invalid/vault",
        "davs://u:url-password@example.invalid/vault",
        "https:/u:url-password@example.invalid/vault",
        "example.invalid/vault?token=url-password",
    ] {
        otp(&v)
            .args(["restore", url])
            .assert()
            .failure()
            .stderr(predicate::str::contains("url-password").not());
    }
}

#[test]
fn one_code_of_a_split_google_export_says_there_are_more() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    // One TOTP account, batch_size = 3, batch_index = 0.
    otp(&v)
        .args([
            "add",
            "otpauth-migration://offline?data=ChkKCkhlbGxvId6tvu8SBWJhdGNoIAEoATACEAEYAyAAKAc%3D",
        ])
        .assert()
        .success()
        .stdout("Added 1 account(s)\n")
        .stderr(predicate::str::contains("QR code 1 of 3"));
}

#[test]
fn merge_import_keeps_the_counter_of_a_deleted_hotp_account() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    add_hotp(&v);
    let backup = dir.path().join("backup.otpvault");
    let backup = backup.to_str().unwrap();
    otp(&v)
        .env("OTPEEK_BACKUP_PASSWORD", PW)
        .args(["export", backup])
        .assert()
        .success();
    for code in ["755224\n", "287082\n"] {
        otp(&v)
            .args(["code", "Example", "--advance"])
            .assert()
            .success()
            .stdout(code);
    }
    otp(&v).args(["rm", "Example", "--yes"]).assert().success();
    otp(&v)
        .env("OTPEEK_BACKUP_PASSWORD", PW)
        .args(["import", backup, "--merge"])
        .assert()
        .success();
    // The next unused code, not the first one again.
    otp(&v)
        .args(["code", "Example"])
        .assert()
        .success()
        .stdout("359152\n");
}

#[test]
fn edits_and_deletions_are_newer_than_records_from_a_fast_clock() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    for uri in [
        "otpauth://totp/gone?secret=JBSWY3DPEHPK3PXP",
        "otpauth://totp/kept?secret=JBSWY3DPEHPK3PXP",
    ] {
        otp(&v).args(["add", uri]).assert().success();
    }
    otp(&v).args(["folder", "add", "Work"]).assert().success();

    let open = || otpeek_vault::Vault::open_with_password(&std::fs::read(&v).unwrap(), PW).unwrap();
    let future = 4_000_000_000_000; // year 2096
    let mut vault = open();
    for account in &mut vault.payload_mut().accounts {
        account.updated_at = future;
    }
    vault.payload_mut().folders[0].updated_at = future;
    vault.save_to_file(&v, future).unwrap();

    otp(&v).args(["rm", "gone", "--yes"]).assert().success();
    otp(&v)
        .args(["edit", "kept", "--folder", "Work"])
        .assert()
        .success();
    let times = |vault: &otpeek_vault::Vault| {
        let payload = vault.payload();
        (
            payload.accounts[0].updated_at,
            payload.accounts[1].updated_at,
            payload.folders[0].updated_at,
        )
    };
    assert_eq!(times(&open()), (future + 1, future + 1, future));
    otp(&v).args(["folder", "rm", "Work"]).assert().success();
    assert_eq!(times(&open()), (future + 1, future + 2, future + 1));
}

#[test]
fn add_refuses_settings_that_cannot_give_a_code() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    let before = std::fs::read(&v).unwrap();
    for (option, value) in [("--digits", "0"), ("--digits", "10"), ("--period", "0")] {
        otp(&v)
            .args(["add", "--account", "x", "--secret", SECRET, option, value])
            .assert()
            .code(1)
            .stdout("")
            .stderr(predicate::str::contains(&option[2..]));
    }
    assert_eq!(std::fs::read(&v).unwrap(), before);
}

#[test]
fn replacing_import_does_not_count_deleted_accounts() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    for uri in [
        "otpauth://totp/gone?secret=JBSWY3DPEHPK3PXP",
        "otpauth://totp/kept?secret=JBSWY3DPEHPK3PXP",
    ] {
        otp(&v).args(["add", uri]).assert().success();
    }
    otp(&v).args(["rm", "gone", "--yes"]).assert().success();
    let backup = dir.path().join("backup.otpvault");
    let backup = backup.to_str().unwrap();
    for args in [&["export", backup][..], &["import", backup, "--yes"]] {
        otp(&v)
            .env("OTPEEK_BACKUP_PASSWORD", PW)
            .args(args)
            .assert()
            .success();
    }
    otp(&v)
        .env("OTPEEK_BACKUP_PASSWORD", PW)
        .args(["import", backup, "--yes"])
        .assert()
        .success()
        .stdout("Imported 1 entities\n");
}

#[test]
fn declined_removal_says_nothing_was_deleted() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    add_hotp(&v);
    let before = std::fs::read(&v).unwrap();

    otp(&v)
        .args(["rm", "1"])
        .write_stdin("n\n")
        .assert()
        .success()
        .stdout(predicate::str::contains("Aborted; nothing was deleted"));
    assert_eq!(std::fs::read(&v).unwrap(), before);
}

#[test]
fn help_describes_commands_and_flags() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    for (args, expected) in [
        (&["passwd"][..], "OTPEEK_NEW_PASSWORD"),
        (&["export"], "OTPEEK_BACKUP_PASSWORD"),
        (&["code"], "Also copy the code"),
        (&["rm"], "Delete without asking"),
        (&["folder"], "Delete a folder; its accounts are kept"),
        (&["sync"], "Show the sync settings"),
        (&["sync", "setup", "webdav"], "HTTPS URL of the vault file"),
    ] {
        otp(&v)
            .args(args)
            .arg("--help")
            .assert()
            .success()
            .stdout(predicate::str::contains(expected));
    }
}

#[test]
fn removing_a_folder_keeps_its_accounts() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    add_hotp(&v);
    otp(&v).args(["folder", "add", "Work"]).assert().success();
    otp(&v)
        .args(["edit", "Example", "--folder", "Work"])
        .assert()
        .success();
    otp(&v).args(["folder", "rm", "Work"]).assert().success();
    otp(&v)
        .args(["code", "Example"])
        .assert()
        .success()
        .stdout("755224\n");
}

#[test]
fn import_and_export_do_not_repeat_a_url_with_a_password() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    for command in ["import", "export"] {
        for url in [
            "https://u:url-password@example.invalid/vault",
            "example.invalid/vault?token=url-password",
        ] {
            otp(&v)
                .env("OTPEEK_BACKUP_PASSWORD", PW)
                .args([command, url])
                .assert()
                .failure()
                .stdout(predicate::str::contains("url-password").not())
                .stderr(predicate::str::contains("url-password").not());
        }
    }
}

/// Writes config.toml where both macOS and Linux look for it.
fn write_config(home: &TempDir, text: &str) {
    for parent in ["Library/Application Support", ""] {
        let folder = home.path().join(parent).join("otpeek");
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::write(folder.join("config.toml"), text).unwrap();
    }
}

#[test]
fn sync_settings_are_shown_without_the_url_token() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    let sync = "[sync]\nbackend = \"webdav\"\nuser = \"me\"\nurl = \"https://example.invalid:8443/s/url-token/v?k=url-token";
    write_config(&dir, &format!("{sync}\"\n"));
    otp(&v)
        .args(["sync", "status"])
        .assert()
        .success()
        .stdout(predicate::str::contains("https://example.invalid:8443"))
        .stdout(predicate::str::contains("url-token").not());
    // A missing closing quote must not print the line either.
    write_config(&dir, &format!("{sync}\n"));
    otp(&v)
        .args(["sync", "status"])
        .assert()
        .failure()
        .stderr(predicate::str::contains("config.toml"))
        .stderr(predicate::str::contains("url-token").not());
}

/// A vault with one account, and a backup that holds a different one.
fn vault_and_other_backup(dir: &TempDir) -> (PathBuf, String) {
    let other = dir.path().join("other.otpvault");
    init(&other);
    otp(&other)
        .args(["add", "otpauth://totp/from-backup?secret=JBSWY3DPEHPK3PXP"])
        .assert()
        .success();
    let backup = dir.path().join("backup.otpvault");
    let backup = backup.to_str().unwrap().to_string();
    otp(&other)
        .env("OTPEEK_BACKUP_PASSWORD", PW)
        .args(["export", &backup])
        .assert()
        .success();
    let v = vault_in(dir);
    init(&v);
    otp(&v)
        .args(["add", "otpauth://totp/mine?secret=JBSWY3DPEHPK3PXP"])
        .assert()
        .success();
    (v, backup)
}

#[test]
fn a_replacing_import_needs_confirmation() {
    let dir = TempDir::new().unwrap();
    let (v, backup) = vault_and_other_backup(&dir);
    let before = std::fs::read(&v).unwrap();
    let import = |extra: &[&str]| {
        let mut cmd = otp(&v);
        cmd.env("OTPEEK_BACKUP_PASSWORD", PW)
            .args(["import", &backup])
            .args(extra);
        cmd
    };
    for answer in ["", "n\n"] {
        import(&[])
            .write_stdin(answer)
            .assert()
            .code(1)
            .stderr(predicate::str::contains("--yes"))
            .stderr(predicate::str::contains("--merge"));
        assert_eq!(std::fs::read(&v).unwrap(), before);
    }
    import(&["--yes"]).assert().success();
    otp(&v)
        .arg("list")
        .assert()
        .success()
        .stdout(predicate::str::contains("from-backup"))
        .stdout(predicate::str::contains("mine").not());
}

#[test]
fn a_replacing_import_is_refused_while_sync_is_set_up() {
    let dir = TempDir::new().unwrap();
    let (v, backup) = vault_and_other_backup(&dir);
    write_config(
        &dir,
        "[sync]\nbackend = \"webdav\"\nurl = \"https://example.invalid/v\"\nuser = \"me\"\n",
    );
    let before = std::fs::read(&v).unwrap();
    otp(&v)
        .env("OTPEEK_BACKUP_PASSWORD", PW)
        .args(["import", &backup, "--yes"])
        .assert()
        .code(1)
        .stderr(predicate::str::contains("sync"))
        .stderr(predicate::str::contains("--merge"));
    assert_eq!(std::fs::read(&v).unwrap(), before);
    otp(&v)
        .env("OTPEEK_BACKUP_PASSWORD", PW)
        .args(["import", &backup, "--merge"])
        .assert()
        .success();

    // Without accounts here, the server's newer deletions would still undo the import.
    for name in ["mine", "from-backup"] {
        otp(&v).args(["rm", name, "--yes"]).assert().success();
    }
    let emptied = std::fs::read(&v).unwrap();
    otp(&v)
        .env("OTPEEK_BACKUP_PASSWORD", PW)
        .args(["import", &backup])
        .assert()
        .code(1)
        .stderr(predicate::str::contains("sync"));
    assert_eq!(std::fs::read(&v).unwrap(), emptied);
}

#[test]
fn an_edit_without_a_change_does_not_touch_the_vault() {
    let dir = TempDir::new().unwrap();
    let v = vault_in(&dir);
    init(&v);
    otp(&v)
        .args(["add", "otpauth://totp/mine?secret=JBSWY3DPEHPK3PXP"])
        .assert()
        .success();
    otp(&v)
        .args(["edit", "mine", "--favorite"])
        .assert()
        .success();
    let before = std::fs::read(&v).unwrap();
    for args in [&["edit", "mine"][..], &["edit", "mine", "--favorite"]] {
        otp(&v).args(args).assert().success();
        assert_eq!(std::fs::read(&v).unwrap(), before);
    }
}
