//! AES-256-GCM. The byte layout stays nonce || ciphertext || tag.
//! Roc controls text encoding and the persistent base64 representation.
use crate::{abi::roc_host, roc_platform_abi::*};
use ring::{
    aead::{Aad, LessSafeKey, Nonce, UnboundKey, AES_256_GCM},
    rand::{SecureRandom, SystemRandom},
};
use std::mem::ManuallyDrop;

const MAX_TEXT: usize = 12_000;
const MAX_CONTEXT: usize = 4096;
const NONCE_BYTES: usize = 12;

fn key(bytes: &[u8]) -> Result<LessSafeKey, ring::error::Unspecified> {
    UnboundKey::new(&AES_256_GCM, bytes).map(LessSafeKey::new)
}

fn seal(key_bytes: &[u8], context: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, HostAeadSealErr> {
    use HostAeadSealErr as Error;
    if plaintext.len() > MAX_TEXT || context.len() > MAX_CONTEXT {
        return Err(Error::InputTooLarge);
    }
    let mut nonce = [0; NONCE_BYTES];
    SystemRandom::new()
        .fill(&mut nonce)
        .map_err(|_| Error::Unavailable)?;
    let mut data = plaintext.to_vec();
    key(key_bytes)
        .map_err(|_| Error::Unavailable)?
        .seal_in_place_append_tag(
            Nonce::assume_unique_for_key(nonce),
            Aad::from(context),
            &mut data,
        )
        .map_err(|_| Error::Unavailable)?;
    Ok([nonce.as_slice(), &data].concat())
}

fn open(key_bytes: &[u8], context: &[u8], sealed: &[u8]) -> Result<Vec<u8>, HostAeadOpenErr> {
    use HostAeadOpenErr as Error;
    if sealed.len() > MAX_TEXT + NONCE_BYTES + AES_256_GCM.tag_len() || context.len() > MAX_CONTEXT
    {
        return Err(Error::InputTooLarge);
    }
    let (nonce, ciphertext) = sealed
        .split_at_checked(NONCE_BYTES)
        .ok_or(Error::InvalidCiphertext)?;
    let nonce = Nonce::try_assume_unique_for_key(nonce).map_err(|_| Error::InvalidCiphertext)?;
    let mut data = ciphertext.to_vec();
    let text = key(key_bytes)
        .map_err(|_| Error::InvalidCiphertext)?
        .open_in_place(nonce, Aad::from(context), &mut data)
        .map_err(|_| Error::InvalidCiphertext)?;
    Ok(text.to_vec())
}

fn roc_bytes(bytes: &[u8]) -> ManuallyDrop<RocListWith<u8, false>> {
    // SAFETY: the returned Roc list owns a copy of these bytes.
    ManuallyDrop::new(unsafe { RocListWith::from_slice(bytes, roc_host()) })
}

#[no_mangle]
pub extern "C" fn hosted_aead_seal_v1(args: HostAeadSealArgs) -> HostAeadSealResult {
    use HostAeadSealResultPayload as Payload;
    use HostAeadSealResultTag as Tag;
    let result = seal(
        args.key.as_slice(),
        args.associated_data.as_slice(),
        args.plaintext.as_slice(),
    );
    // SAFETY: the call owns each input and all borrows have ended.
    unsafe { args.decref(roc_host()) };
    match result {
        Ok(bytes) => HostAeadSealResult {
            tag: Tag::Ok,
            payload: Payload {
                ok: roc_bytes(&bytes),
            },
        },
        Err(error) => HostAeadSealResult {
            tag: Tag::Err,
            payload: Payload {
                err: ManuallyDrop::new(error),
            },
        },
    }
}

#[no_mangle]
pub extern "C" fn hosted_aead_open_v1(args: HostAeadOpenArgs) -> HostAeadOpenResult {
    use HostAeadOpenResultPayload as Payload;
    use HostAeadOpenResultTag as Tag;
    let result = open(
        args.key.as_slice(),
        args.associated_data.as_slice(),
        args.ciphertext.as_slice(),
    );
    // SAFETY: the call owns each input and all borrows have ended.
    unsafe { args.decref(roc_host()) };
    match result {
        Ok(bytes) => HostAeadOpenResult {
            tag: Tag::Ok,
            payload: Payload {
                ok: roc_bytes(&bytes),
            },
        },
        Err(error) => HostAeadOpenResult {
            tag: Tag::Err,
            payload: Payload {
                err: ManuallyDrop::new(error),
            },
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{engine::general_purpose::STANDARD, Engine};

    #[test]
    fn legacy_envelope_and_binding() {
        let legacy = STANDARD.decode("AAECAwQFBgcICQoL8+lGIGzftdngECaRjXDkI3sJ3v/R6fzYqrOFZv1ZakCYks/RbksR3ku1rvjLyWw4FNbgkpTo7oHtuBwCU8vy58F1q5LSAVvtB5ro1LAZ/XY+tKZB70SVAXaT7ixtn8BX4EH6HPbOtjZhqvNRt+n4tZaPVaZ7IQ==").unwrap();
        let text = open(&[0; 32], b"sid", &legacy).unwrap();
        assert!(String::from_utf8(text)
            .unwrap()
            .contains("https://events.example/test"));
        assert_eq!(
            open(&[0; 32], b"other", &legacy),
            Err(HostAeadOpenErr::InvalidCiphertext)
        );
    }

    #[test]
    fn binary_round_trip_and_limits() {
        let key = [0; 32];
        for text in [&[][..], &[0, 255, 128], &[42; MAX_TEXT]] {
            let a = seal(&key, b"sid", text).unwrap();
            assert_ne!(a, seal(&key, b"sid", text).unwrap());
            assert_eq!(open(&key, b"sid", &a).unwrap(), text);
            assert!(open(&[1; 32], b"sid", &a).is_err());
        }
        assert_eq!(
            seal(&key, b"", &[0; MAX_TEXT + 1]),
            Err(HostAeadSealErr::InputTooLarge)
        );
        assert_eq!(
            open(&key, &[0; MAX_CONTEXT + 1], b""),
            Err(HostAeadOpenErr::InputTooLarge)
        );
    }
}
