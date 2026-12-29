//! Roc handlers run on the Tokio worker that read their request, so a request
//! whose handler does no blocking I/O costs no hand-off between threads.
//!
//! Two rules keep a worker free for the other connections it serves:
//!
//! - Every hosted function that can block its thread does that work through
//!   `blocking`. On a worker, `blocking` first hands the worker's other tasks
//!   to another thread (`tokio::task::block_in_place`). The inventory test
//!   below fails when a hosted function neither calls it nor is listed in
//!   `NEVER_BLOCKS`.
//! - A route goes back to the handler pool when its handlers hold the worker
//!   for long or usually block: see `Route::dispatch`.
//!
//! Inline calls take a slot of the same handler capacity as pool calls, so
//! the limits on concurrent Roc calls are unchanged.

use std::cell::Cell;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};

use tokio::runtime::{Handle, RuntimeFlavor};

/// Blocking done by the Roc call running on this thread.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
struct Blocked {
    calls: u32,
    time: Duration,
}

thread_local! {
    static BLOCKED: Cell<Blocked> = const {
        Cell::new(Blocked {
            calls: 0,
            time: Duration::ZERO,
        })
    };
}

/// Run work that can block its thread. On a Tokio worker the worker's other
/// tasks move to another thread first, so they keep running meanwhile. Inside
/// `work`, waiting on another runtime (`block_on`) or on a Tokio channel
/// (`blocking_recv`) is allowed.
pub(crate) fn blocking<R>(work: impl FnOnce() -> R) -> R {
    let started = Instant::now();
    let result = if on_multi_thread_runtime() {
        tokio::task::block_in_place(work)
    } else {
        work()
    };
    let time = started.elapsed();
    BLOCKED.with(|blocked| {
        let so_far = blocked.get();
        blocked.set(Blocked {
            calls: so_far.calls.saturating_add(1),
            time: so_far.time.saturating_add(time),
        });
    });
    result
}

/// Whether this thread runs inside a multi-thread Tokio runtime, where
/// `block_in_place` is allowed. Inside a current-thread runtime it panics,
/// and outside a runtime it is not needed.
pub(crate) fn on_multi_thread_runtime() -> bool {
    Handle::try_current().is_ok_and(|handle| handle.runtime_flavor() == RuntimeFlavor::MultiThread)
}

/// Park this thread for good without stopping the tasks of the worker it may
/// be on. A crashed Roc call uses it: its frames cannot unwind.
pub(crate) fn park_forever() -> ! {
    blocking(|| loop {
        std::thread::park();
    });
    unreachable!("a thread parked for good returned")
}

/// What one Roc call cost the thread it ran on.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct Cost {
    /// The time the call held its thread, not counting blocking.
    pub(crate) held: Duration,
    /// How many times it called a hosted function that can block.
    pub(crate) blocking_calls: u32,
}

/// Run one Roc call and measure what it cost this thread.
pub(crate) fn measure<R>(call: impl FnOnce() -> R) -> (R, Cost) {
    let before = BLOCKED.with(|blocked| blocked.replace(Blocked::default()));
    let started = Instant::now();
    let result = call();
    let elapsed = started.elapsed();
    let during = BLOCKED.with(|blocked| blocked.replace(before));
    let cost = Cost {
        held: elapsed.saturating_sub(during.time),
        blocking_calls: during.calls,
    };
    (result, cost)
}

/// Where a request's Roc handler runs.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum Dispatch {
    /// On the Tokio worker that read the request.
    Inline,
    /// On a thread of the handler pool.
    Pool,
}

/// The longest a route's handlers may hold a worker, on average, and still
/// run inline. Tokio asks tasks to yield well within a millisecond.
const HELD_BUDGET: Duration = Duration::from_micros(500);

/// Blocking calls per request, on average and in sixteenths, from which a
/// route runs on the pool. Each blocking call on a worker hands the worker's
/// tasks to another thread, which costs at least as much as the hand-off to
/// the pool that running inline saves. So only routes that rarely block run
/// inline.
const BLOCKING_LIMIT_SIXTEENTHS: u32 = 16;

/// Each new sample moves a route's averages by this fraction (1 / 2^SHIFT).
const AVERAGE_SHIFT: u32 = 3;

/// Routes share this many slots of statistics. A fixed table bounds memory
/// whatever paths clients send; routes that share a slot share averages.
const ROUTE_SLOTS: usize = 256;

/// Running averages of what one slot's handlers cost.
struct Averages {
    held_micros: AtomicU32,
    blocking_sixteenths: AtomicU32,
}

static ROUTES: [Averages; ROUTE_SLOTS] = [const {
    Averages {
        held_micros: AtomicU32::new(0),
        blocking_sixteenths: AtomicU32::new(0),
    }
}; ROUTE_SLOTS];

/// The statistics slot of one request's method and path.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct Route(usize);

impl Route {
    /// The slot of a method and path, without the query.
    pub(crate) fn of(method: &str, path: &str) -> Self {
        // FNV-1a: cheap and well spread. A collision only shares averages.
        let mut hash: u32 = 0x811c_9dc5;
        for byte in method.bytes().chain([b' ']).chain(path.bytes()) {
            hash ^= u32::from(byte);
            hash = hash.wrapping_mul(0x0100_0193);
        }
        Self(hash as usize % ROUTE_SLOTS)
    }

    /// Where this route's next handler runs.
    pub(crate) fn dispatch(self) -> Dispatch {
        let averages = &ROUTES[self.0];
        decide(
            averages.held_micros.load(Ordering::Relaxed),
            averages.blocking_sixteenths.load(Ordering::Relaxed),
        )
    }

    /// Add one handler's cost to this route's averages, wherever it ran.
    pub(crate) fn record(self, cost: Cost) {
        let averages = &ROUTES[self.0];
        let held = u32::try_from(cost.held.as_micros()).unwrap_or(u32::MAX);
        let blocking = cost.blocking_calls.saturating_mul(16);
        // Concurrent updates may lose a sample; the averages stay in range.
        averages.held_micros.store(
            moved_average(averages.held_micros.load(Ordering::Relaxed), held),
            Ordering::Relaxed,
        );
        averages.blocking_sixteenths.store(
            moved_average(averages.blocking_sixteenths.load(Ordering::Relaxed), blocking),
            Ordering::Relaxed,
        );
    }
}

/// The dispatch for a route's averages. A route nothing is known about yet
/// runs inline.
fn decide(held_micros: u32, blocking_sixteenths: u32) -> Dispatch {
    let held_budget = HELD_BUDGET.as_micros() as u32;
    if held_micros <= held_budget && blocking_sixteenths < BLOCKING_LIMIT_SIXTEENTHS {
        Dispatch::Inline
    } else {
        Dispatch::Pool
    }
}

/// Move an average toward a sample by 1 / 2^AVERAGE_SHIFT of the gap, and by
/// at least 1, so that a steady sample is reached rather than approached.
fn moved_average(average: u32, sample: u32) -> u32 {
    let gap = i64::from(sample) - i64::from(average);
    let step = match gap / (1 << AVERAGE_SHIFT) {
        0 => gap.signum(),
        step => step,
    };
    (i64::from(average) + step).clamp(0, i64::from(u32::MAX)) as u32
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;
    use std::sync::mpsc;

    /// Hosted functions that never block their thread, and why. Every other
    /// hosted function must call `crate::inline::blocking`.
    const NEVER_BLOCKS: &[(&str, &str)] = &[
        ("hosted_background_start", "records the plan in memory"),
        ("hosted_background_wake", "notifies the background task"),
        ("hosted_env_cwd_unix", "reads process state"),
        ("hosted_env_cwd_windows", "reads process state"),
        ("hosted_env_current_arch_os", "returns constants"),
        ("hosted_env_dict", "reads process state"),
        ("hosted_env_exe_path_unix", "reads process state"),
        ("hosted_env_exe_path_windows", "reads process state"),
        ("hosted_env_is_windows", "returns a constant"),
        ("hosted_env_temp_dir", "reads process state"),
        ("hosted_env_var", "reads process state"),
        ("hosted_aead_open_v1", "bounded in-memory authentication"),
        ("hosted_aead_seal_v1", "bounded encryption with OS randomness"),
        ("hosted_random_bytes", "getrandom does not block once the kernel is seeded"),
        ("hosted_readiness_create", "reserves a slot in memory"),
        ("hosted_readiness_set", "sets a flag in memory"),
        (
            "hosted_request_body_read",
            "waits through `blocking` only when no chunk is buffered",
        ),
        (
            "hosted_request_body_read_all",
            "waits through `blocking` only when no chunk is buffered",
        ),
        ("hosted_unix_time_now", "reads the clock"),
    ];

    /// Each hosted function in the host's sources, with its body.
    fn hosted_functions() -> Vec<(String, String)> {
        let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("src");
        let mut found = Vec::new();
        let mut directories = vec![source];
        while let Some(directory) = directories.pop() {
            for entry in std::fs::read_dir(&directory).unwrap() {
                let path = entry.unwrap().path();
                if path.is_dir() {
                    directories.push(path);
                    continue;
                }
                if path.extension().is_none_or(|extension| extension != "rs") {
                    continue;
                }
                let text = std::fs::read_to_string(&path).unwrap();
                let marker = "extern \"C\" fn hosted_";
                let mut rest = text.as_str();
                while let Some(start) = rest.find(marker) {
                    let function = &rest[start + "extern \"C\" fn ".len()..];
                    let name_end = function
                        .find(|c: char| !(c.is_ascii_alphanumeric() || c == '_'))
                        .unwrap();
                    // Hosted functions are top-level items: they end at the
                    // first closing brace at the start of a line.
                    let body_end = function.find("\n}").unwrap_or(function.len());
                    found.push((
                        function[..name_end].to_owned(),
                        function[name_end..body_end].to_owned(),
                    ));
                    rest = &function[body_end..];
                }
            }
        }
        found
    }

    #[test]
    fn every_hosted_function_that_can_block_leaves_the_worker_first() {
        let functions = hosted_functions();
        assert!(
            functions.len() > 60,
            "found only {} hosted functions; the scan is broken",
            functions.len()
        );
        let mut unclassified = Vec::new();
        for (name, body) in &functions {
            let listed = NEVER_BLOCKS.iter().any(|(never, _)| never == name);
            let leaves = body.contains("crate::inline::blocking(");
            assert!(
                !(listed && leaves),
                "{name} is listed in NEVER_BLOCKS but calls blocking; remove one"
            );
            if !listed && !leaves {
                unclassified.push(name.as_str());
            }
        }
        assert!(
            unclassified.is_empty(),
            "these hosted functions can block a Tokio worker: wrap their work in \
             crate::inline::blocking, or list them in NEVER_BLOCKS with the reason \
             they never block: {unclassified:?}"
        );
        for (never, _) in NEVER_BLOCKS {
            assert!(
                functions.iter().any(|(name, _)| name == never),
                "NEVER_BLOCKS lists {never}, which no longer exists"
            );
        }
    }

    #[test]
    fn blocking_lets_the_worker_run_other_tasks_and_wait_on_other_runtimes() {
        let server = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(1)
            .enable_all()
            .build()
            .unwrap();
        let other = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(1)
            .enable_all()
            .build()
            .unwrap();
        let other = other.handle().clone();
        let (signal, signalled) = mpsc::channel();
        let (sender, mut receiver) = tokio::sync::mpsc::channel::<u32>(1);
        server.block_on(async move {
            let waiting = tokio::spawn(async move {
                blocking(|| {
                    // Without the hand-off, the one worker is stuck here and
                    // the task that sends the signal never runs.
                    signalled
                        .recv_timeout(Duration::from_secs(5))
                        .expect("the worker's other task did not run");
                    let from_other = other.block_on(async { 40 });
                    from_other + receiver.blocking_recv().unwrap()
                })
            });
            tokio::spawn(async move {
                signal.send(()).unwrap();
                sender.send(2).await.unwrap();
            });
            assert_eq!(waiting.await.unwrap(), 42);
        });
    }

    #[test]
    fn blocking_inside_a_current_thread_runtime_runs_in_place() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .build()
            .unwrap();
        assert_eq!(runtime.block_on(async { blocking(|| 7) }), 7);
    }

    #[test]
    fn a_parked_thread_does_not_stop_its_workers_tasks() {
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(1)
            .enable_all()
            .build()
            .unwrap();
        let (done, finished) = mpsc::channel();
        runtime.spawn(async {
            park_forever();
        });
        runtime.spawn(async move {
            done.send(()).unwrap();
        });
        finished
            .recv_timeout(Duration::from_secs(5))
            .expect("a parked call stopped the worker's other tasks");
        runtime.shutdown_background();
    }

    #[test]
    fn measure_separates_holding_the_thread_from_blocking() {
        let ((), cost) = measure(|| {
            blocking(|| std::thread::sleep(Duration::from_millis(30)));
            blocking(|| ());
        });
        assert_eq!(cost.blocking_calls, 2);
        assert!(cost.held < Duration::from_millis(20), "held {:?}", cost.held);
        let ((), cost) = measure(|| ());
        assert_eq!(cost.blocking_calls, 0);
    }

    #[test]
    fn cheap_routes_run_inline_and_costly_ones_on_the_pool() {
        assert_eq!(decide(0, 0), Dispatch::Inline);
        assert_eq!(decide(500, 15), Dispatch::Inline);
        assert_eq!(decide(0, 16), Dispatch::Pool);
        assert_eq!(decide(501, 0), Dispatch::Pool);
        assert_eq!(decide(0, BLOCKING_LIMIT_SIXTEENTHS), Dispatch::Pool);
    }

    #[test]
    fn a_route_moves_to_the_pool_after_costly_calls_and_back_after_cheap_ones() {
        let heavy = Route::of("POST", "/inline-test/heavy");
        let light = Route::of("GET", "/inline-test/light");
        assert_ne!(heavy, light);
        let costly = Cost {
            held: Duration::from_millis(5),
            blocking_calls: 0,
        };
        let cheap = Cost {
            held: Duration::from_micros(5),
            blocking_calls: 0,
        };
        assert_eq!(heavy.dispatch(), Dispatch::Inline);
        for _ in 0..3 {
            heavy.record(costly);
        }
        assert_eq!(heavy.dispatch(), Dispatch::Pool);
        assert_eq!(light.dispatch(), Dispatch::Inline);
        for _ in 0..64 {
            heavy.record(cheap);
        }
        assert_eq!(heavy.dispatch(), Dispatch::Inline);
    }

    #[test]
    fn a_route_that_blocks_once_per_request_moves_to_the_pool() {
        let route = Route::of("GET", "/inline-test/one-query");
        let one_query = Cost {
            held: Duration::from_micros(20),
            blocking_calls: 1,
        };
        for _ in 0..64 {
            route.record(one_query);
        }
        assert_eq!(route.dispatch(), Dispatch::Pool);
    }

    #[test]
    fn averages_move_toward_samples_and_stay_in_range() {
        assert_eq!(moved_average(0, 800), 100);
        assert_eq!(moved_average(800, 0), 700);
        assert_eq!(moved_average(u32::MAX, u32::MAX), u32::MAX);
        assert_eq!(moved_average(5, 5), 5);
        assert_eq!(moved_average(9, 16), 10);
        assert_eq!(moved_average(10, 9), 9);
    }
}
