use anyhow::{ensure, Result};
use serde::Serialize;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(transparent)]
pub(super) struct AttemptLimit(u32);

impl AttemptLimit {
    pub(super) fn new(attempts: u32) -> Result<Self> {
        ensure!(
            (1..=20).contains(&attempts),
            "activity attempts must be between 1 and 20"
        );
        Ok(Self(attempts))
    }

    pub(super) fn get(self) -> u32 {
        self.0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_sdks_receive_the_same_total_attempt_budget() {
        for count in [1, 5, 20] {
            let limit = AttemptLimit::new(count).unwrap();
            let step = limit.dbos();
            let activity = limit.temporal();
            assert_eq!(step.max_attempts, count);
            assert_eq!(step.interval, std::time::Duration::from_secs(1));
            assert_eq!(activity.retry_policy.unwrap().maximum_attempts(), count);
            assert_eq!(serde_json::to_value(limit).unwrap(), count);
        }
        for invalid in [0, 21, u32::MAX] {
            assert!(AttemptLimit::new(invalid).is_err());
        }
    }
}
