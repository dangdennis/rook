use std::env;
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::thread;
use std::time::Duration;

fn dispatch(address: SocketAddr, count: usize, token: &str) -> io::Result<()> {
    if !(2..=16).contains(&count)
        || address.port() == 0
        || !address.ip().is_loopback()
        || token.len() != 64
        || !token.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return Err(io::Error::other("invalid worker configuration"));
    }
    let request = format!("POST /_rook/jobs HTTP/1.1\r\nHost: {address}\r\nX-Rook-Background: {token}\r\nX-Rook-Worker: 1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
    thread::scope(|pool| {
        let tasks: Vec<_> = (0..count)
            .map(|_| {
                pool.spawn(|| {
                    let mut stream = TcpStream::connect_timeout(&address, Duration::from_secs(5))?;
                    stream.write_all(request.as_bytes())?;
                    let mut response = [0; 12];
                    stream.read_exact(&mut response)?;
                    if &response != b"HTTP/1.1 204" {
                        return Err(io::Error::other("worker request failed"));
                    }
                    Ok(())
                })
            })
            .collect();
        for task in tasks {
            task.join()
                .map_err(|_| io::Error::other("worker panicked"))??;
        }
        Ok(())
    })
}

fn main() -> io::Result<()> {
    let mut args = env::args().skip(1);
    let address = args
        .next()
        .and_then(|s| s.parse().ok())
        .ok_or_else(|| io::Error::other("missing worker address"))?;
    let count = args.next().and_then(|s| s.parse().ok()).unwrap_or(0);
    dispatch(
        address,
        count,
        &env::var("ROOK_WORKER_TOKEN").unwrap_or_default(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader};
    use std::net::TcpListener;
    use std::sync::mpsc::channel;
    use std::time::Instant;

    #[test]
    fn dispatch_is_bounded_and_authenticated() {
        let token = "a".repeat(64);
        let local = "127.0.0.1:8000".parse().unwrap();
        assert!(dispatch("192.0.2.1:8000".parse().unwrap(), 4, &token).is_err());
        for n in [0, 1, 17] {
            assert!(dispatch(local, n, &token).is_err());
        }
        assert!(dispatch(local, 4, "not a secret").is_err());
        for (count, host) in [(2, "127.0.0.1"), (4, "::1"), (16, "127.0.0.1")] {
            let server = match TcpListener::bind((host, 0)) {
                Err(error) if host == "::1" => {
                    eprintln!("skipped ::1, no IPv6 here: {error}");
                    continue;
                }
                bound => bound.unwrap(),
            };
            let address = server.local_addr().unwrap();
            let (tx, rx) = channel();
            let start = Instant::now();
            thread::spawn(move || {
                for client in server.incoming().take(count) {
                    if tx.send(client.unwrap()).is_err() {
                        break;
                    }
                }
            });
            let task = thread::spawn(move || dispatch(address, count, &"a".repeat(64)));
            let sockets: Vec<_> = (0..count)
                .map(|_| rx.recv_timeout(Duration::from_secs(3)).unwrap())
                .collect();
            assert!(rx.try_recv().is_err());
            for mut client in sockets {
                let lines = BufReader::new(&client)
                    .lines()
                    .map(Result::unwrap)
                    .take_while(|s| !s.is_empty())
                    .collect::<Vec<_>>();
                assert_eq!(lines[0], "POST /_rook/jobs HTTP/1.1");
                assert!(lines.contains(&format!("X-Rook-Background: {token}")));
                assert!(lines.contains(&"X-Rook-Worker: 1".to_string()));
                client
                    .write_all(b"HTTP/1.1 204 No Content\r\n\r\n")
                    .unwrap();
            }
            task.join().unwrap().unwrap();
            println!(
                "{count} overlapping worker requests in {:?}",
                start.elapsed()
            );
        }
    }
}
