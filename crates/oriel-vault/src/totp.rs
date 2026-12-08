use hmac::{Hmac, Mac};
use serde::{Deserialize, Serialize};
use sha1::Sha1;
use sha2::{Sha256, Sha512};
use std::collections::HashMap;
use url::Url;
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

const INVALID: &str = "Nieprawidłowy klucz TOTP lub adres otpauth.";

#[derive(Clone, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
#[serde(deny_unknown_fields)]
pub(crate) struct Code {
    pub id: String,
    pub origin: Option<String>,
    pub container: String,
    pub username: String,
    pub label: String,
    pub secret: String,
    pub algorithm: String,
    pub digits: u32,
    pub period: u64,
}

#[derive(Zeroize, ZeroizeOnDrop)]
pub(crate) struct Setup {
    pub secret: String,
    pub algorithm: String,
    pub digits: u32,
    pub period: u64,
    pub suggested_label: String,
}

pub(crate) fn decode(value: &str) -> Result<(String, Zeroizing<Vec<u8>>), String> {
    if value.len() > 512 {
        return Err(INVALID.into());
    }
    let mut normalized = Zeroizing::new(
        value
            .chars()
            .filter(|c| !matches!(c, ' ' | '\t' | '\r' | '\n'))
            .collect::<String>(),
    );
    normalized.make_ascii_uppercase();
    let secret = normalized.trim_end_matches('=');
    let remainder = secret.len() % 8;
    if secret.is_empty()
        || ![0, 2, 4, 5, 7].contains(&remainder)
        || normalized.len() - secret.len() > 6
        || normalized.len() != secret.len() && (normalized.len() % 8 != 0 || remainder == 0)
    {
        return Err(INVALID.into());
    }
    let mut bytes = Zeroizing::new(Vec::new());
    let mut bits = 0u32;
    let mut count = 0;
    for character in secret.bytes() {
        let value = match character {
            b'A'..=b'Z' => character - b'A',
            b'2'..=b'7' => character - b'2' + 26,
            _ => return Err(INVALID.into()),
        };
        bits = (bits << 5) | u32::from(value);
        count += 5;
        if count >= 8 {
            count -= 8;
            bytes.push((bits >> count) as u8);
            bits &= (1 << count) - 1;
        }
    }
    if bits != 0 || !(10..=128).contains(&bytes.len()) {
        return Err(INVALID.into());
    }
    Ok((secret.into(), bytes))
}

pub(crate) fn validate(
    secret: &str,
    algorithm: &str,
    digits: u32,
    period: u64,
) -> Result<String, String> {
    if !["sha1", "sha256", "sha512"].contains(&algorithm)
        || ![6, 8].contains(&digits)
        || !(15..=120).contains(&period)
    {
        return Err(INVALID.into());
    }
    Ok(decode(secret)?.0)
}

pub(crate) fn parse(value: &str) -> Result<Setup, String> {
    if value.len() > 2048 {
        return Err(INVALID.into());
    }
    let value = value.trim();
    if !value
        .get(..8)
        .is_some_and(|prefix| prefix.eq_ignore_ascii_case("otpauth:"))
    {
        return Ok(Setup {
            secret: validate(value, "sha1", 6, 30)?,
            algorithm: "sha1".into(),
            digits: 6,
            period: 30,
            suggested_label: String::new(),
        });
    }
    let url = Url::parse(value).map_err(|_| INVALID)?;
    if url.scheme() != "otpauth"
        || url.host_str() != Some("totp")
        || !url.username().is_empty()
        || url.password().is_some()
        || url.fragment().is_some()
        || url.port().is_some()
        || url.path().len() < 2
    {
        return Err(INVALID.into());
    }
    let mut parameters = HashMap::new();
    for (key, value) in url.query_pairs() {
        if key == "counter" {
            return Err(INVALID.into());
        }
        if ["secret", "algorithm", "digits", "period", "issuer"].contains(&key.as_ref())
            && parameters
                .insert(key.into_owned(), Zeroizing::new(value.into_owned()))
                .is_some()
        {
            return Err(INVALID.into());
        }
    }
    let get = |name: &str, default: &str| {
        parameters
            .get(name)
            .map_or_else(|| default.to_owned(), |v| v.to_string())
    };
    let algorithm = get("algorithm", "sha1").to_ascii_lowercase();
    let digits_text = get("digits", "6");
    let period_text = get("period", "30");
    if digits_text.is_empty()
        || period_text.is_empty()
        || !digits_text.bytes().all(|b| b.is_ascii_digit())
        || !period_text.bytes().all(|b| b.is_ascii_digit())
    {
        return Err(INVALID.into());
    }
    let digits = digits_text.parse::<u32>().map_err(|_| INVALID)?;
    let period = period_text.parse::<u64>().map_err(|_| INVALID)?;
    let secret = Zeroizing::new(get("secret", ""));
    let label = percent_encoding::percent_decode_str(url.path().trim_start_matches('/'))
        .decode_utf8()
        .map_err(|_| INVALID)?;
    let issuer = get("issuer", "");
    let account = label.strip_prefix(&format!("{issuer}:")).unwrap_or(&label);
    let suggested_label = if issuer.is_empty() {
        account.into()
    } else {
        format!("{issuer} · {account}")
    };
    Ok(Setup {
        secret: validate(&secret, &algorithm, digits, period)?,
        algorithm,
        digits,
        period,
        suggested_label,
    })
}

pub(crate) fn generate(code: &Code, now_ms: u64) -> Result<(String, u64), String> {
    let (normalized, key) = decode(&code.secret)?;
    let _normalized = Zeroizing::new(normalized);
    let interval = code.period.checked_mul(1000).ok_or(INVALID)?;
    if interval == 0 {
        return Err(INVALID.into());
    }
    let counter = now_ms / interval;
    let bytes = counter.to_be_bytes();
    macro_rules! digest {
        ($hash:ty) => {{
            let mut mac = Hmac::<$hash>::new_from_slice(&key).map_err(|_| INVALID)?;
            mac.update(&bytes);
            mac.finalize().into_bytes().to_vec()
        }};
    }
    let digest = Zeroizing::new(match code.algorithm.as_str() {
        "sha1" => digest!(Sha1),
        "sha256" => digest!(Sha256),
        "sha512" => digest!(Sha512),
        _ => return Err(INVALID.into()),
    });
    let offset = usize::from(digest[digest.len() - 1] & 15);
    let number = u32::from_be_bytes(digest[offset..offset + 4].try_into().map_err(|_| INVALID)?)
        & 0x7fff_ffff;
    let number = number % 10u32.checked_pow(code.digits).ok_or(INVALID)?;
    let expires_at = counter
        .checked_add(1)
        .and_then(|n| n.checked_mul(interval))
        .ok_or(INVALID)?;
    Ok((
        format!("{:0width$}", number, width = code.digits as usize),
        expires_at,
    ))
}
