//! otpauth-migration:// decode against a synthetic protobuf payload built byte-by-byte.

use data_encoding::{BASE32_NOPAD, BASE64};
use otpeek_core::{parse_migration_batch, parse_migration_uri, CoreError, HashAlgorithm, OtpType};

const NOW: i64 = 1_700_000_000_000;

/// Encode a base-128 varint.
fn varint(mut v: u64, out: &mut Vec<u8>) {
    loop {
        let mut byte = (v & 0x7f) as u8;
        v >>= 7;
        if v != 0 {
            byte |= 0x80;
        }
        out.push(byte);
        if v == 0 {
            break;
        }
    }
}

fn tag(field: u64, wire: u64, out: &mut Vec<u8>) {
    varint((field << 3) | wire, out);
}

fn len_field(field: u64, data: &[u8], out: &mut Vec<u8>) {
    tag(field, 2, out);
    varint(data.len() as u64, out);
    out.extend_from_slice(data);
}

fn varint_field(field: u64, value: u64, out: &mut Vec<u8>) {
    tag(field, 0, out);
    varint(value, out);
}

fn build_otp_params(
    secret: &[u8],
    name: &str,
    issuer: &str,
    algorithm: u64,
    digits: u64,
    otp_type: u64,
    counter: Option<u64>,
) -> Vec<u8> {
    let mut b = Vec::new();
    len_field(1, secret, &mut b);
    len_field(2, name.as_bytes(), &mut b);
    if !issuer.is_empty() {
        len_field(3, issuer.as_bytes(), &mut b);
    }
    varint_field(4, algorithm, &mut b);
    varint_field(5, digits, &mut b);
    varint_field(6, otp_type, &mut b);
    if let Some(c) = counter {
        varint_field(7, c, &mut b);
    }
    b
}

#[test]
fn decodes_synthetic_payload() {
    let seed = b"12345678901234567890";
    let p1 = build_otp_params(seed, "alice@example.com", "Example", 1, 1, 2, None);
    let p2 = build_otp_params(&[0x00, 0x01, 0x02, 0x03, 0x04], "bob", "", 2, 2, 1, Some(5));

    let mut payload = Vec::new();
    len_field(1, &p1, &mut payload); // repeated otp_parameters
    len_field(1, &p2, &mut payload);
    // an ignored trailing scalar field (version = 2)
    varint_field(2, 1, &mut payload);

    let data = BASE64.encode(&payload);
    let uri = format!("otpauth-migration://offline?data={data}");

    let accounts = parse_migration_uri(&uri, NOW).unwrap();
    assert_eq!(accounts.len(), 2);

    let a = &accounts[0];
    assert_eq!(a.otp_type, OtpType::Totp);
    assert_eq!(a.algorithm, HashAlgorithm::Sha1);
    assert_eq!(a.digits, 6);
    assert_eq!(a.account_name, "alice@example.com");
    assert_eq!(a.issuer.as_deref(), Some("Example"));
    assert_eq!(a.secret, BASE32_NOPAD.encode(seed));
    assert_eq!(a.period, 30);
    assert_eq!(a.created_at, NOW);
    assert_eq!(a.updated_at, NOW);
    assert!(!a.id.is_empty());

    let b = &accounts[1];
    assert_eq!(b.otp_type, OtpType::Hotp);
    assert_eq!(b.algorithm, HashAlgorithm::Sha256);
    assert_eq!(b.digits, 8);
    assert_eq!(b.account_name, "bob");
    assert_eq!(b.issuer, None);
    assert_eq!(b.counter, 5);
    assert_eq!(
        b.secret,
        BASE32_NOPAD.encode(&[0x00, 0x01, 0x02, 0x03, 0x04])
    );
}

#[test]
fn url_encoded_data_param() {
    let seed = b"12345678901234567890";
    let p = build_otp_params(seed, "carol", "Svc", 1, 1, 2, None);
    let mut payload = Vec::new();
    len_field(1, &p, &mut payload);

    // Percent-encode the base64 data (as real Google Authenticator QR URIs do).
    let data = BASE64.encode(&payload);
    let encoded: String = data
        .chars()
        .map(|c| match c {
            '+' => "%2B".to_string(),
            '/' => "%2F".to_string(),
            '=' => "%3D".to_string(),
            other => other.to_string(),
        })
        .collect();
    let uri = format!("otpauth-migration://offline?data={encoded}");

    let accounts = parse_migration_uri(&uri, NOW).unwrap();
    assert_eq!(accounts.len(), 1);
    assert_eq!(accounts[0].account_name, "carol");
    assert_eq!(accounts[0].secret, BASE32_NOPAD.encode(seed));
}

#[test]
fn bad_scheme_errors() {
    assert!(parse_migration_uri("otpauth://totp/x?secret=AA", NOW).is_err());
}

#[test]
fn missing_data_errors() {
    assert!(parse_migration_uri("otpauth-migration://offline?foo=bar", NOW).is_err());
}

fn migration_uri(payload: &[u8]) -> String {
    format!(
        "otpauth-migration://offline?data={}",
        BASE64.encode(payload)
    )
}

#[test]
fn reports_which_part_of_a_split_export_this_is() {
    let p = build_otp_params(b"12345678901234567890", "a", "", 1, 1, 2, None);
    let mut payload = Vec::new();
    len_field(1, &p, &mut payload);
    // No batch fields: a single code.
    let batch = parse_migration_batch(&migration_uri(&payload), NOW).unwrap();
    assert_eq!((batch.batch_index, batch.batch_size), (0, 1));

    varint_field(3, 3, &mut payload);
    varint_field(4, 1, &mut payload);
    let batch = parse_migration_batch(&migration_uri(&payload), NOW).unwrap();
    assert_eq!((batch.batch_index, batch.batch_size), (1, 3));
    assert_eq!(batch.batch_id, 0);
    assert_eq!(batch.accounts.len(), 1);

    // Google Authenticator picks a random id, which can be negative.
    varint_field(5, -7i64 as u64, &mut payload);
    let batch = parse_migration_batch(&migration_uri(&payload), NOW).unwrap();
    assert_eq!(batch.batch_id, -7);
}

#[test]
fn unknown_settings_are_errors_and_unspecified_ones_use_the_defaults() {
    let parse = |algorithm, digits, otp_type, counter| {
        let p = build_otp_params(b"secret", "eve", "", algorithm, digits, otp_type, counter);
        let mut payload = Vec::new();
        len_field(1, &p, &mut payload);
        parse_migration_uri(&migration_uri(&payload), NOW)
    };
    let a = parse(0, 0, 0, None).unwrap().remove(0);
    assert_eq!(
        (a.algorithm, a.digits, a.otp_type),
        (HashAlgorithm::Sha1, 6, OtpType::Totp)
    );
    for result in [
        parse(4, 1, 2, None),           // MD5
        parse(1, 3, 2, None),           // no such digit count
        parse(1, 1, 9, None),           // no such type
        parse(1, 1, 1, Some(u64::MAX)), // int64 -1
    ] {
        assert!(
            matches!(&result, Err(CoreError::InvalidParameter(m)) if m.contains("'eve'")),
            "{result:?}"
        );
    }
}

#[test]
fn an_export_without_accounts_is_an_error() {
    assert!(parse_migration_uri("otpauth-migration://offline?data=", NOW).is_err());
}
