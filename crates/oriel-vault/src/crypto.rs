use aes_gcm::{
    aead::{AeadInPlace, KeyInit},
    Aes256Gcm, Nonce, Tag,
};
use base64::{engine::general_purpose::STANDARD, Engine};
use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

pub(crate) const FORMAT: &str = "glass-security-vault";
pub(crate) const TOTP_FORMAT: &str = "glass-security-totp";
pub(crate) const MAX_CLEAR: usize = 4 * 1024 * 1024;
pub(crate) const MAX_FILE: usize = 6 * 1024 * 1024;
pub(crate) const AUTH_ERROR: &str =
    "Nie udało się odblokować sejfu. Sprawdź hasło główne lub stan pliku.";
pub(crate) type Key = Zeroizing<[u8; 32]>;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Envelope {
    pub version: u8,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub format: Option<String>,
    pub salt: String,
    pub iv: String,
    pub tag: String,
    pub data: String,
}

pub(crate) fn random<const N: usize>() -> Result<[u8; N], String> {
    let mut bytes = [0u8; N];
    OsRng
        .try_fill_bytes(&mut bytes)
        .map_err(|_| "Brak bezpiecznego źródła losowości.")?;
    Ok(bytes)
}

fn decode(value: &str, length: Option<usize>) -> Result<Vec<u8>, String> {
    let bytes = STANDARD.decode(value).map_err(|_| AUTH_ERROR)?;
    if length.is_some_and(|length| length != bytes.len()) || STANDARD.encode(&bytes) != value {
        return Err(AUTH_ERROR.into());
    }
    Ok(bytes)
}

impl Envelope {
    pub fn parse(bytes: &[u8], format: &str, allow_legacy: bool) -> Result<Self, String> {
        if bytes.len() > MAX_FILE {
            return Err("Plik sejfu jest zbyt duży.".into());
        }
        let envelope: Self = serde_json::from_slice(bytes).map_err(|_| AUTH_ERROR)?;
        let legacy = allow_legacy && envelope.version == 1 && envelope.format.is_none();
        if !legacy && (envelope.version != 2 || envelope.format.as_deref() != Some(format)) {
            return Err(AUTH_ERROR.into());
        }
        decode(&envelope.salt, Some(16))?;
        decode(&envelope.iv, Some(12))?;
        decode(&envelope.tag, Some(16))?;
        if envelope.data.len() > MAX_CLEAR.div_ceil(3) * 4
            || decode(&envelope.data, None)?.len() > MAX_CLEAR
        {
            return Err("Plik sejfu jest zbyt duży.".into());
        }
        Ok(envelope)
    }
    pub fn salt_bytes(&self) -> Result<[u8; 16], String> {
        decode(&self.salt, Some(16))?
            .try_into()
            .map_err(|_| AUTH_ERROR.into())
    }
}

pub(crate) fn derive(password: &[u8], salt: &[u8; 16], version: u8) -> Result<Key, String> {
    let mut key = Zeroizing::new([0u8; 32]);
    let params = scrypt::Params::new(if version == 1 { 16 } else { 17 }, 8, 1, 32)
        .map_err(|_| AUTH_ERROR)?;
    scrypt::scrypt(password, salt, &params, &mut *key).map_err(|_| AUTH_ERROR)?;
    Ok(key)
}

pub(crate) fn seal<T: Serialize>(
    format: &str,
    value: &T,
    key: &Key,
    salt: &[u8; 16],
) -> Result<Envelope, String> {
    let mut bytes =
        Zeroizing::new(serde_json::to_vec(value).map_err(|_| "Nie można zapisać danych sejfu.")?);
    if bytes.len() > MAX_CLEAR {
        return Err("Sejf przekroczył limit rozmiaru.".into());
    }
    let iv = random::<12>()?;
    let cipher = Aes256Gcm::new_from_slice(&key[..]).map_err(|_| AUTH_ERROR)?;
    let aad = format!("{format}:2");
    let tag = cipher
        .encrypt_in_place_detached(Nonce::from_slice(&iv), aad.as_bytes(), &mut bytes)
        .map_err(|_| "Nie można zaszyfrować danych sejfu.")?;
    Ok(Envelope {
        version: 2,
        format: Some(format.into()),
        salt: STANDARD.encode(salt),
        iv: STANDARD.encode(iv),
        tag: STANDARD.encode(tag),
        data: STANDARD.encode(&*bytes),
    })
}

pub(crate) fn unseal(envelope: &Envelope, key: &Key) -> Result<Zeroizing<Vec<u8>>, String> {
    let iv = decode(&envelope.iv, Some(12))?;
    let tag = decode(&envelope.tag, Some(16))?;
    let mut bytes = Zeroizing::new(decode(&envelope.data, None)?);
    let cipher = Aes256Gcm::new_from_slice(&key[..]).map_err(|_| AUTH_ERROR)?;
    let aad = if envelope.version == 2 {
        format!("{}:2", envelope.format.as_deref().ok_or(AUTH_ERROR)?)
    } else {
        String::new()
    };
    cipher
        .decrypt_in_place_detached(
            Nonce::from_slice(&iv),
            aad.as_bytes(),
            &mut bytes,
            Tag::from_slice(&tag),
        )
        .map_err(|_| AUTH_ERROR)?;
    Ok(bytes)
}
