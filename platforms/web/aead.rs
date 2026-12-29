//! Bounded authenticated encryption for short text. Standard base64 of
//! nonce || ciphertext || tag keeps existing stored destinations readable.
use crate::{abi::roc_host, roc_platform_abi::RocStr};
use base64::{engine::general_purpose::STANDARD, Engine};
use ring::{
    aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM},
    rand::{SecureRandom, SystemRandom},
};

fn key(hex: &str) -> Option<LessSafeKey> {
    if hex.len() != 64 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let mut bytes = [0u8; 32];
    for (byte, pair) in bytes.iter_mut().zip(hex.as_bytes().chunks_exact(2)) {
        *byte = u8::from_str_radix(std::str::from_utf8(pair).ok()?, 16).ok()?;
    }
    Some(LessSafeKey::new(
        UnboundKey::new(&AES_256_GCM, &bytes).ok()?,
    ))
}

fn seal(hex: &str, context: &str, plaintext: &str) -> Option<String> {
    if plaintext.len() > 12_000 || context.len() > 4096 {
        return None;
    }
    let mut nonce = [0; 12];
    SystemRandom::new().fill(&mut nonce).ok()?;
    let mut data = plaintext.as_bytes().to_vec();
    key(hex)?
        .seal_in_place_append_tag(
            Nonce::assume_unique_for_key(nonce),
            Aad::from(context.as_bytes()),
            &mut data,
        )
        .ok()?;
    Some(STANDARD.encode([nonce.as_slice(), &data].concat()))
}

fn open(hex: &str, context: &str, sealed: &str) -> Option<String> {
    if sealed.len() > 16_384 || context.len() > 4096 {
        return None;
    }
    let mut data = STANDARD.decode(sealed).ok()?;
    let (nonce, ciphertext) = data.split_at_mut_checked(12)?;
    let text = key(hex)?
        .open_in_place(
            Nonce::try_assume_unique_for_key(nonce).ok()?,
            Aad::from(context.as_bytes()),
            ciphertext,
        )
        .ok()?;
    String::from_utf8(text.to_vec()).ok()
}

fn apply(
    hex: RocStr,
    context: RocStr,
    data: RocStr,
    f: fn(&str, &str, &str) -> Option<String>,
) -> RocStr {
    let host = roc_host();
    let result = f(hex.as_str(), context.as_str(), data.as_str());
    // SAFETY: Each argument transfers one reference and all borrows ended above.
    unsafe {
        hex.decref(host);
        context.decref(host);
        data.decref(host);
    }
    RocStr::from_str(result.as_deref().unwrap_or_default(), host)
}

#[no_mangle]
pub extern "C" fn hosted_aead_seal(hex: RocStr, context: RocStr, data: RocStr) -> RocStr {
    apply(hex, context, data, seal)
}

#[no_mangle]
pub extern "C" fn hosted_aead_open(hex: RocStr, context: RocStr, data: RocStr) -> RocStr {
    apply(hex, context, data, |k, c, d| {
        open(k, c, d).map(|v| format!("ok:{v}"))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn legacy_envelope_and_binding() {
        let key = "00".repeat(32);
        let legacy = "AAECAwQFBgcICQoL8+lGIGzftdngECaRjXDkI3sJ3v/R6fzYqrOFZv1ZakCYks/RbksR3ku1rvjLyWw4FNbgkpTo7oHtuBwCU8vy58F1q5LSAVvtB5ro1LAZ/XY+tKZB70SVAXaT7ixtn8BX4EH6HPbOtjZhqvNRt+n4tZaPVaZ7IQ==";
        assert!(open(&key, "sid", legacy)
            .unwrap()
            .contains("https://events.example/test"));
        assert!(open(&key, "other", legacy).is_none());
        let a = seal(&key, "sid", "text").unwrap();
        assert_ne!(a, seal(&key, "sid", "text").unwrap());
        assert_eq!(open(&key, "sid", &a).as_deref(), Some("text"));
        assert!(open(&"11".repeat(32), "sid", &a).is_none());
    }
}
