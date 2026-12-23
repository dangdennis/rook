use crate::{abi::roc_host, roc_platform_abi::RocStr};
use ring::rand::{SecureRandom, SystemRandom};
use std::future::Future;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::sync::Mutex;
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::Notify;
use tokio::task::JoinHandle;
use tokio::time::{interval, timeout, timeout_at, Instant, MissedTickBehavior};

// Background calls: once an app registers a path, the host POSTs to its
// own listener at that path on an interval, and at once after a wake.

const MIN_INTERVAL_MS: u64 = 100;
const MAX_INTERVAL_MS: u64 = 86_400_000;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const FIRST_STALL_REPORT: Duration = Duration::from_secs(60);

/// What `Background.start!` registered: the path to call, how often, and
/// the secret that the call carries so the app can tell it from a client.
#[derive(Clone)]
struct Plan {
    path: String,
    every: Duration,
    token: String,
}

static PLAN: Mutex<Option<Plan>> = Mutex::new(None);
static WAKE: Notify = Notify::const_new();

/// A short absolute path of letters, digits and `/ - _ .`, so it can go
/// into the request line as it is.
fn valid_path(path: &str) -> bool {
    path.len() <= 128
        && path.starts_with('/')
        && path
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'/' | b'-' | b'_' | b'.'))
}

/// Keep the plan, once per process, and return its new 256-bit secret in hex.
fn register(slot: &Mutex<Option<Plan>>, path: &str, every_ms: u64) -> Result<String, &'static str> {
    if !valid_path(path) || !(MIN_INTERVAL_MS..=MAX_INTERVAL_MS).contains(&every_ms) {
        return Err("Invalid");
    }
    let mut plan = slot.lock().map_err(|_| "Unavailable")?;
    if plan.is_some() {
        return Err("AlreadyStarted");
    }
    let mut bytes = [0; 32];
    SystemRandom::new()
        .fill(&mut bytes)
        .map_err(|_| "Unavailable")?;
    let token: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
    *plan = Some(Plan {
        path: path.to_owned(),
        every: Duration::from_millis(every_ms),
        token: token.clone(),
    });
    Ok(token)
}

/// Returns the secret as `ok:<64 hex digits>`, or an error name.
#[no_mangle]
pub extern "C" fn hosted_background_start(path: RocStr, every_ms: u64) -> RocStr {
    let host = roc_host();
    let result = register(&PLAN, path.as_str(), every_ms);
    // SAFETY: Roc passed us one reference, and nothing reads `path` after this.
    unsafe { path.decref(host) };
    match result {
        Ok(token) => RocStr::from_str(&format!("ok:{token}"), host),
        Err(error) => RocStr::from_str(error, host),
    }
}

/// Asks for a call as soon as possible. Without a registered plan nothing
/// happens.
#[no_mangle]
pub extern "C" fn hosted_background_wake() {
    WAKE.notify_one();
}

/// Where to call the server: its own address, with an unspecified
/// address (`0.0.0.0`, `::`) replaced by the loopback address.
fn target(listener: SocketAddr) -> SocketAddr {
    let ip = match listener.ip() {
        IpAddr::V4(ip) if ip.is_unspecified() => IpAddr::V4(Ipv4Addr::LOCALHOST),
        IpAddr::V6(ip) if ip.is_unspecified() => IpAddr::V6(Ipv6Addr::LOCALHOST),
        ip => ip,
    };
    SocketAddr::new(ip, listener.port())
}

/// The whole HTTP request of one call.
fn request(plan: &Plan, address: SocketAddr) -> String {
    format!(
        concat!(
            "POST {} HTTP/1.1\r\n",
            "Host: {}\r\n",
            "X-Rook-Background: {}\r\n",
            "Content-Length: 0\r\n",
            "Connection: close\r\n\r\n",
        ),
        plan.path, address, plan.token
    )
}

/// Make one call and return its status. The body is read to the end and
/// dropped; only the first bytes are kept, for the status line.
async fn tick(plan: &Plan, address: SocketAddr) -> Result<u16, String> {
    let mut stream = timeout(CONNECT_TIMEOUT, TcpStream::connect(address))
        .await
        .map_err(|_| "connect timed out".to_owned())?
        .map_err(|error| format!("connect failed: {error}"))?;
    stream
        .write_all(request(plan, address).as_bytes())
        .await
        .map_err(|error| format!("write failed: {error}"))?;
    let mut head = Vec::with_capacity(64);
    let mut chunk = [0; 1024];
    loop {
        let read = stream
            .read(&mut chunk)
            .await
            .map_err(|error| format!("read failed: {error}"))?;
        if read == 0 {
            break;
        }
        if head.len() < 16 {
            head.extend_from_slice(&chunk[..read.min(16)]);
        }
    }
    status(&head).ok_or_else(|| "malformed response".to_owned())
}

/// The status code of an `HTTP/1.1 NNN` status line.
fn status(head: &[u8]) -> Option<u16> {
    let line = std::str::from_utf8(head.get(..12)?).ok()?;
    line.strip_prefix("HTTP/1.1 ")?.parse().ok()
}

/// Start calling the server at `listener`, if the app registered a plan.
pub(crate) fn spawn(listener: SocketAddr) -> JoinHandle<()> {
    let plan = PLAN.lock().ok().and_then(|plan| plan.clone());
    tokio::spawn(async move {
        let Some(plan) = plan else { return };
        run(plan, target(listener), &WAKE, FIRST_STALL_REPORT).await
    })
}

/// Call on every tick and wake, one call at a time. A failure is reported
/// when it starts or changes, and a recovery once, so a down app does not
/// fill the log. A call that hangs is reported at `stall`, then at each
/// doubling.
async fn run(plan: Plan, address: SocketAddr, wake: &Notify, stall: Duration) {
    let mut ticks = interval(plan.every);
    ticks.set_missed_tick_behavior(MissedTickBehavior::Delay);
    let mut last: Option<String> = None;
    loop {
        tokio::select! {
            _ = ticks.tick() => {}
            _ = wake.notified() => ticks.reset(),
        }
        let (result, took) = await_with_stall_reports(tick(&plan, address), stall, |waited| {
            eprintln!(
                "background {} has had no answer for {} s; no new call starts until it ends",
                plan.path,
                waited.as_secs()
            )
        })
        .await;
        if took >= stall {
            eprintln!(
                "background {} answered after {} s",
                plan.path,
                took.as_secs()
            );
        }
        let failure = match result {
            Ok(status) if (200..300).contains(&status) => None,
            Ok(status) => Some(format!("HTTP {status}")),
            Err(error) => Some(error),
        };
        if failure != last {
            match &failure {
                None => eprintln!("background {} recovered", plan.path),
                Some(problem) => eprintln!("background {} failing: {problem}", plan.path),
            }
            last = failure;
        }
    }
}

/// Await `call`, calling `stalled` after `first` and each doubling of it
/// while it has not ended. Returns its output and how long it took.
async fn await_with_stall_reports<T>(
    call: impl Future<Output = T>,
    first: Duration,
    mut stalled: impl FnMut(Duration),
) -> (T, Duration) {
    tokio::pin!(call);
    let start = Instant::now();
    let mut next = first;
    loop {
        match timeout_at(start + next, &mut call).await {
            Ok(output) => return (output, start.elapsed()),
            Err(_) => {
                stalled(next);
                next = next.saturating_mul(2);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;

    #[test]
    fn registration_is_validated_and_happens_once() {
        let slot = Mutex::new(None);
        for path in [
            "",
            "tick",
            "/a b",
            "/a?b",
            "/a\r\nX: y",
            &format!("/{}", "a".repeat(128)),
        ] {
            assert_eq!(register(&slot, path, 1000), Err("Invalid"), "{path:?}");
        }
        assert_eq!(register(&slot, "/tick", 99), Err("Invalid"));
        assert_eq!(register(&slot, "/tick", 86_400_001), Err("Invalid"));
        let token = register(&slot, "/_rook/background", 100).unwrap();
        assert_eq!(token.len(), 64);
        assert!(token.bytes().all(|b| b.is_ascii_hexdigit()));
        assert_eq!(register(&slot, "/other", 1000), Err("AlreadyStarted"));
        assert_eq!(
            slot.lock().unwrap().as_ref().unwrap().path,
            "/_rook/background"
        );
    }

    #[test]
    fn wildcard_listeners_are_reached_over_loopback() {
        assert_eq!(
            target("0.0.0.0:8000".parse().unwrap()),
            "127.0.0.1:8000".parse().unwrap()
        );
        assert_eq!(
            target("[::]:8000".parse().unwrap()),
            "[::1]:8000".parse().unwrap()
        );
        assert_eq!(
            target("10.0.0.5:8000".parse().unwrap()),
            "10.0.0.5:8000".parse().unwrap()
        );
    }

    async fn counting_server(
        hold: Duration,
    ) -> (SocketAddr, tokio::sync::mpsc::UnboundedReceiver<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let (calls, seen) = tokio::sync::mpsc::unbounded_channel();
        tokio::spawn(async move {
            loop {
                let (mut stream, _) = listener.accept().await.unwrap();
                let mut head = Vec::new();
                let mut chunk = [0; 512];
                while !head.ends_with(b"\r\n\r\n") {
                    let read = stream.read(&mut chunk).await.unwrap();
                    if read == 0 {
                        break;
                    }
                    head.extend_from_slice(&chunk[..read]);
                }
                calls.send(()).unwrap();
                tokio::time::sleep(hold).await;
                stream
                    .write_all(b"HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n")
                    .await
                    .unwrap();
            }
        });
        (address, seen)
    }

    #[tokio::test]
    async fn a_wake_calls_at_once_and_wakes_during_a_call_merge_into_one() {
        let (address, mut seen) = counting_server(Duration::from_millis(300)).await;
        let wake: &'static Notify = Box::leak(Box::new(Notify::new()));
        let plan = Plan {
            path: "/tick".to_owned(),
            every: Duration::from_secs(86_400),
            token: "secret".to_owned(),
        };
        let runner = tokio::spawn(run(plan, address, wake, Duration::from_secs(60)));
        let soon = Duration::from_secs(5);
        timeout(soon, seen.recv()).await.expect("no first call");
        wake.notify_one();
        wake.notify_one();
        timeout(soon, seen.recv())
            .await
            .expect("a wake made no call");
        assert!(
            timeout(Duration::from_millis(800), seen.recv())
                .await
                .is_err(),
            "two wakes made two calls"
        );
        wake.notify_one();
        timeout(soon, seen.recv())
            .await
            .expect("an idle wake made no call");
        runner.abort();
    }

    #[tokio::test]
    async fn a_tick_is_one_authenticated_post_and_reports_the_status() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let plan = Plan {
            path: "/tick".to_owned(),
            every: Duration::from_secs(1),
            token: "secret".to_owned(),
        };
        let server = tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let mut seen = Vec::new();
            let mut chunk = [0; 512];
            while !seen.ends_with(b"\r\n\r\n") {
                let read = stream.read(&mut chunk).await.unwrap();
                seen.extend_from_slice(&chunk[..read]);
            }
            stream.write_all(b"HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await.unwrap();
            String::from_utf8(seen).unwrap()
        });
        assert_eq!(tick(&plan, address).await, Ok(503));
        let seen = server.await.unwrap();
        assert!(seen.starts_with("POST /tick HTTP/1.1\r\n"));
        assert!(seen.contains("\r\nX-Rook-Background: secret\r\n"));
        assert!(seen.contains("\r\nContent-Length: 0\r\n"));
    }

    #[tokio::test]
    async fn an_unanswered_call_is_reported_as_the_wait_doubles() {
        let mut reports = Vec::new();
        let ms = Duration::from_millis;
        let (output, took) = await_with_stall_reports(
            async {
                tokio::time::sleep(ms(1_000)).await;
                7
            },
            ms(50),
            |waited| reports.push(waited),
        )
        .await;
        assert_eq!(output, 7);
        assert!(took >= ms(1_000));
        assert_eq!(reports, [ms(50), ms(100), ms(200), ms(400), ms(800)]);

        let mut quiet = Vec::new();
        let (output, took) =
            await_with_stall_reports(async { 8 }, ms(50), |waited| quiet.push(waited)).await;
        assert_eq!((output, quiet.len()), (8, 0));
        assert!(took < ms(50));
    }
}
