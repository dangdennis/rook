// Roc frames cannot unwind. Park the failed thread until the other requests drain.
use crate::shutdown::{ShutdownController, ShutdownReason};
use std::cell::RefCell;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::OnceLock;

static SERVER: OnceLock<ShutdownController> = OnceLock::new();
static CRASHED: AtomicBool = AtomicBool::new(false);
/// Crashed calls that ran inline on a Tokio worker. Each one's connection task
/// never finishes, so the drain does not wait for those.
static STOPPED_CONNECTIONS: AtomicUsize = AtomicUsize::new(0);

/// The Roc call running on this thread: its label for the log, and how to
/// answer its client if it crashes.
struct Call {
    label: String,
    answer: Box<dyn FnOnce()>,
}

thread_local! {
    static CALL: RefCell<Option<Call>> = const { RefCell::new(None) };
}

/// Let a crash drain this server instead of exiting at once.
pub(crate) fn install(shutdown: ShutdownController) {
    let _ = SERVER.set(shutdown);
}

/// Whether a Roc call has crashed in this process.
pub(crate) fn happened() -> bool {
    CRASHED.load(Ordering::Acquire)
}

/// How many connections a crash stopped for good: their tasks never finish.
pub(crate) fn stopped_connections() -> usize {
    STOPPED_CONNECTIONS.load(Ordering::Acquire)
}

/// Record the call this thread is about to run, until the guard drops.
pub(crate) fn calling(label: String, answer: impl FnOnce() + 'static) -> CallGuard {
    CALL.with(|call| {
        *call.borrow_mut() = Some(Call {
            label,
            answer: Box::new(answer),
        })
    });
    CallGuard(())
}

/// Clear this thread's recorded Roc call when normal execution leaves its scope.
pub(crate) struct CallGuard(());

impl Drop for CallGuard {
    fn drop(&mut self) {
        CALL.with(|call| call.borrow_mut().take());
    }
}

/// Handle a Roc crash: log it, answer the call's client, ask the server to
/// drain and stop, and park this thread for good. Without a server, exit.
pub(crate) fn crashed(message: &str) -> ! {
    let call = CALL.with(|call| call.borrow_mut().take());
    let Some(server) = SERVER.get() else {
        eprintln!("[ROC CRASHED] {message}");
        std::process::exit(1);
    };
    match &call {
        Some(call) => eprintln!(
            "[ROC CRASHED] {message} (while handling {}); draining before exit",
            call.label
        ),
        None => eprintln!("[ROC CRASHED] {message}; draining before exit"),
    }
    CRASHED.store(true, Ordering::Release);
    if crate::inline::on_multi_thread_runtime() {
        STOPPED_CONNECTIONS.fetch_add(1, Ordering::AcqRel);
    }
    server.request(ShutdownReason::RuntimeFailed(
        "a Roc call crashed".to_owned(),
    ));
    if let Some(call) = call {
        (call.answer)();
    }
    // On a Tokio worker, the worker's other tasks move to another thread.
    crate::inline::park_forever()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;
    use std::time::Duration;

    #[test]
    fn a_crash_answers_its_client_and_drains_the_server() {
        let shutdown = ShutdownController::new();
        install(shutdown.clone());
        let (answered, answers) = mpsc::channel();
        std::thread::spawn(move || {
            let _calling = calling("GET".to_owned(), move || answered.send(()).unwrap());
            crashed("boom");
        });

        answers
            .recv_timeout(Duration::from_secs(5))
            .expect("the crashed request was not answered");
        assert!(happened());
        assert_eq!(
            shutdown.reason(),
            Some(ShutdownReason::RuntimeFailed(
                "a Roc call crashed".to_owned()
            ))
        );
    }
}
