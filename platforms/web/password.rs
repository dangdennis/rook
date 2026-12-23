use crate::{
    abi::roc_host,
    bounded_gate::{AcquireError, BoundedGate},
    roc_platform_abi::RocStr,
};
use argon2::{
    password_hash::{
        Error as PhcError, PasswordHash, PasswordHasher, PasswordVerifier, SaltString,
    },
    Algorithm, Argon2, Params, Version,
};
use ring::rand::{SecureRandom, SystemRandom};
use std::time::{Duration, Instant};

// Argon2id password hashes for `Password.hash!` and `Password.verify!`.

/// New hashes use 64 MiB and two passes.
const MEMORY_KIB: u32 = 65_536;
const PASSES: u32 = 2;
/// Two hashes at a time, eight more waiting, each wait at most two seconds:
/// a burst of sign-ins cannot take all memory.
static SLOTS: BoundedGate = BoundedGate::new(2, 8);
const SLOT_WAIT: Duration = Duration::from_secs(2);

fn acquire_slot(
    slots: &BoundedGate,
    wait: Duration,
) -> Result<crate::bounded_gate::Permit<'_>, &'static str> {
    slots
        .acquire(Instant::now() + wait)
        .map_err(|_: AcquireError| "ProviderUnavailable")
}

/// A password of 1 to 4096 bytes.
fn validate_password(password: &str) -> Result<(), &'static str> {
    if (1..=4096).contains(&password.len()) {
        Ok(())
    } else {
        Err("InvalidPassword")
    }
}

/// A stored Argon2id v19 hash with a 16-byte salt, a 32-byte digest and
/// interactive costs: the same bounds as `PasswordHash.parse` in rook-auth,
/// so a stored hash cannot make one sign-in take unbounded memory or time.
fn parse(encoded: &str) -> Result<PasswordHash<'_>, &'static str> {
    if encoded.len() >= 128 {
        return Err("InvalidHash");
    }
    let phc = PasswordHash::new(encoded).map_err(|_| "InvalidHash")?;
    let within = |name: &str, range: std::ops::RangeInclusive<u32>| {
        phc.params
            .get_decimal(name)
            .is_some_and(|value| range.contains(&value))
    };
    let costs = phc.params.iter().count() == 3
        && within("m", 19_456..=MEMORY_KIB)
        && within("t", 2..=4)
        && within("p", 1..=4);
    let mut salt = [0; 16];
    let salt_len = phc
        .salt
        .and_then(|s| s.decode_b64(&mut salt).ok())
        .map(|s| s.len());
    let hash_len = phc.hash.as_ref().map(|hash| hash.len());
    if phc.algorithm.as_str() != "argon2id"
        || phc.version != Some(19)
        || !costs
        || salt_len != Some(16)
        || hash_len != Some(32)
    {
        return Err("InvalidHash");
    }
    Ok(phc)
}

/// A new hash of `password` with a random salt, once a slot is free.
fn hash(password: &str, slots: &BoundedGate, wait: Duration) -> Result<String, &'static str> {
    validate_password(password)?;
    let _slot = acquire_slot(slots, wait)?;
    let mut bytes = [0; 16];
    SystemRandom::new()
        .fill(&mut bytes)
        .map_err(|_| "ProviderUnavailable")?;
    let salt = SaltString::encode_b64(&bytes).map_err(|_| "ProviderUnavailable")?;
    let params = Params::new(MEMORY_KIB, PASSES, 1, Some(32)).map_err(|_| "ProviderUnavailable")?;
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password(password.as_bytes(), &salt)
        .map(|phc| phc.to_string())
        .map_err(|_| "ProviderUnavailable")
}

/// Whether `password` matches the stored hash `encoded`.
fn verify(
    encoded: &str,
    password: &str,
    slots: &BoundedGate,
    wait: Duration,
) -> Result<bool, &'static str> {
    validate_password(password)?;
    let phc = parse(encoded)?;
    let _slot = acquire_slot(slots, wait)?;
    match Argon2::default().verify_password(password.as_bytes(), &phc) {
        Ok(()) => Ok(true),
        Err(PhcError::Password) => Ok(false),
        Err(_) => Err("ProviderUnavailable"),
    }
}

/// Returns the PHC string of a new hash, or an error name; `Password.roc`
/// tells them apart by the `$argon2id$` prefix.
#[no_mangle]
pub extern "C" fn hosted_password_hash(plaintext: RocStr) -> RocStr {
    let host = roc_host();
    let result = crate::inline::blocking(|| hash(plaintext.as_str(), &SLOTS, SLOT_WAIT));
    // SAFETY: Roc passed us one reference, and nothing reads `plaintext` after this.
    unsafe { plaintext.decref(host) };
    RocStr::from_str(result.as_deref().unwrap_or_else(|error| *error), host)
}

/// Verify a password, returning `match`, `mismatch`, or a provider/input error tag.
/// Consumes both Roc strings, including on validation or capacity failures.
#[no_mangle]
pub extern "C" fn hosted_password_verify(encoded: RocStr, plaintext: RocStr) -> RocStr {
    let host = roc_host();
    let result =
        crate::inline::blocking(|| verify(encoded.as_str(), plaintext.as_str(), &SLOTS, SLOT_WAIT));
    // SAFETY: Roc passed us one reference to each, and nothing reads them after this.
    unsafe {
        encoded.decref(host);
        plaintext.decref(host);
    }
    RocStr::from_str(
        match result {
            Ok(true) => "match",
            Ok(false) => "mismatch",
            Err(error) => error,
        },
        host,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    const SODIUM: &str = "$argon2id$v=19$m=19456,t=2,p=1$wmppRQMiRaEyT2EjBfSvyA$yfkv9jnkinbF+gCxB+y5g8sQzlA57RVGt6kmkDeeEtg";

    const NOW: Duration = Duration::ZERO;

    #[test]
    fn bounded_interoperable_hashes() {
        let slots = BoundedGate::new(1, 0);
        assert_eq!(
            verify(SODIUM, "fixture-password-at-least-16", &slots, NOW),
            Ok(true)
        );
        assert_eq!(verify(SODIUM, "incorrect", &slots, NOW), Ok(false));
        let first = hash("x\0π", &slots, NOW).unwrap();
        let second = hash("x\0π", &slots, NOW).unwrap();
        assert!(first.starts_with("$argon2id$v=19$m=65536,t=2,p=1$"));
        assert_ne!(first, second);
        assert_eq!(verify(&first, "x\0π", &slots, NOW), Ok(true));
    }

    #[test]
    fn a_busy_slot_is_waited_for_within_the_bound() {
        let slots = BoundedGate::new(1, 1);
        std::thread::scope(|scope| {
            let held = acquire_slot(&slots, NOW).unwrap();
            assert_eq!(
                verify(SODIUM, "incorrect", &slots, Duration::from_millis(20)),
                Err("ProviderUnavailable")
            );
            scope.spawn(move || {
                std::thread::sleep(Duration::from_millis(150));
                drop(held);
            });
            assert_eq!(
                verify(SODIUM, "incorrect", &slots, Duration::from_secs(5)),
                Ok(false)
            );
        });
    }

    #[test]
    fn waiters_beyond_the_queue_are_refused_at_once() {
        let slots = BoundedGate::new(1, 1);
        let gate = &slots;
        std::thread::scope(|scope| {
            let held = acquire_slot(gate, NOW).unwrap();
            let (queued, is_queued) = std::sync::mpsc::channel();
            let waiter = scope.spawn(move || {
                queued.send(()).unwrap();
                acquire_slot(gate, Duration::from_secs(5)).map(drop)
            });
            is_queued.recv().unwrap();
            std::thread::sleep(Duration::from_millis(50));
            let start = Instant::now();
            assert_eq!(
                hash("password", gate, Duration::from_secs(5)),
                Err("ProviderUnavailable")
            );
            assert!(start.elapsed() < Duration::from_secs(1));
            drop(held);
            assert_eq!(waiter.join().unwrap(), Ok(()));
        });
    }

    #[test]
    fn invalid_inputs_and_saturation_fail_before_hashing() {
        let slots = BoundedGate::new(0, 0);
        assert_eq!(
            verify(SODIUM, "ok", &slots, NOW),
            Err("ProviderUnavailable")
        );
        assert_eq!(hash("ok", &slots, NOW), Err("ProviderUnavailable"));
        assert_eq!(hash("", &slots, NOW), Err("InvalidPassword"));
        assert_eq!(hash(&"π".repeat(2049), &slots, NOW), Err("InvalidPassword"));
        for (old, new) in [
            ("19456", "65537"),
            ("19456", "19455"),
            ("t=2", "t=5"),
            ("p=1", "p=5"),
            ("v=19", "v=16"),
            ("argon2id", "argon2i"),
            ("p=1", "keyid=1"),
            ("wmpp", ""),
            ("yfkv", ""),
        ] {
            assert_eq!(
                verify(&SODIUM.replace(old, new), "ok", &slots, NOW),
                Err("InvalidHash")
            );
        }
    }
}
