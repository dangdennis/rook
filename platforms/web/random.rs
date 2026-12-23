use crate::{abi::roc_host, roc_platform_abi::RocListWith};
use ring::rand::{SecureRandom, SystemRandom};

/// The most bytes one call gives.
const MAX_BYTES: u64 = 65_536;

/// `count` bytes from the operating system, or `None` past the limit.
fn random_bytes(count: u64) -> Option<Vec<u8>> {
    if count > MAX_BYTES {
        return None;
    }
    let mut bytes = vec![0; usize::try_from(count).ok()?];
    SystemRandom::new().fill(&mut bytes).ok()?;
    Some(bytes)
}

/// An empty list stands for a failure: `Random.roc` checks the length, so
/// only a request for zero bytes can succeed with one.
#[no_mangle]
pub extern "C" fn hosted_random_bytes(count: u64) -> RocListWith<u8, false> {
    let bytes = random_bytes(count).unwrap_or_default();
    // SAFETY: The Roc list owns a copy of `bytes`. Bytes hold no Roc
    // references.
    unsafe { RocListWith::<u8, false>::from_slice(&bytes, roc_host()) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bytes_are_random_and_bounded() {
        let first = random_bytes(32).unwrap();
        let second = random_bytes(32).unwrap();
        assert_eq!(first.len(), 32);
        assert_ne!(first, second);
        assert_eq!(random_bytes(0), Some(Vec::new()));
        assert_eq!(
            random_bytes(MAX_BYTES).map(|bytes| bytes.len()),
            Some(65_536)
        );
        assert_eq!(random_bytes(MAX_BYTES + 1), None);
    }
}
