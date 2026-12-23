use std::io::Write;
use std::process::ExitCode;
use std::sync::OnceLock;
use std::time::Duration;

use dbos::{
    Client, ClientConfig, Config, QueueConflict, QueueOptions, SerializationFormat, StepOptions,
    WorkflowOptions, DBOS,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

const APPLICATION: &str = "rook-test";
const VERSION: &str = "counter-v1";
const QUEUE: &str = "jobs";
const USAGE: &str = "usage: rook-dbos-worker run|crash|result WORKFLOW_ID";

static CRASH: OnceLock<bool> = OnceLock::new();

#[derive(Debug, thiserror::Error, Serialize, Deserialize)]
enum Failure {
    #[error("{0}")]
    Retryable(String),
    #[error("{0}")]
    Rejected(String),
}

async fn portable_example(name: String) -> dbos::Result<String, Failure> {
    let ack: Option<String> = dbos::recv(Some("ack"), Duration::from_secs(10)).await?;
    Ok(format!("{name}: {}", ack.as_deref().unwrap_or("None")))
}

async fn roc_increment(amount: i64) -> dbos::Result<i64, Failure> {
    let options = StepOptions {
        max_attempts: 4,
        interval: Duration::from_millis(200),
        backoff_rate: 2.0,
        ..Default::default()
    }
    .should_retry(|error| matches!(error, dbos::Error::Application(Failure::Retryable(_))));
    let value = dbos::step_with("increment", options, move || increment(amount)).await?;
    let ack: Option<serde_json::Value> = dbos::recv(Some("ack"), Duration::from_secs(30)).await?;
    if ack.is_none() {
        return Err(dbos::Error::Application(Failure::Rejected(
            "Missing acknowledgement".to_owned(),
        )));
    }
    Ok(value)
}

async fn increment(amount: i64) -> dbos::Result<i64, Failure> {
    if !(1..=1000).contains(&amount) {
        return Err(dbos::Error::Application(Failure::Rejected(
            "Expected an integer from 1 to 1000".to_owned(),
        )));
    }
    let identity = serde_json::to_string(&(dbos::workflow_id(), dbos::step_id()))
        .expect("an id pair is JSON");
    let key: String = Sha256::digest(identity.as_bytes())
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect();
    let value = post_increment(&key, amount)
        .await
        .map_err(dbos::Error::Application)?;
    if let Ok(path) = std::env::var("ROOK_ATTEMPTS") {
        let mut file = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&path)
            .map_err(|error| rejected(format!("Cannot write {path}: {error}")))?;
        writeln!(file, "{key} {value}").map_err(|error| rejected(error.to_string()))?;
    }
    if CRASH.get().copied().unwrap_or(false) {
        std::process::exit(75);
    }
    Ok(value)
}

fn rejected(message: String) -> dbos::Error<Failure> {
    dbos::Error::Application(Failure::Rejected(message))
}

async fn post_increment(key: &str, amount: i64) -> Result<i64, Failure> {
    let port: u16 = std::env::var("ROOK_PORT")
        .ok()
        .and_then(|port| port.parse().ok())
        .ok_or_else(|| Failure::Rejected("ROOK_PORT names no port".to_owned()))?;
    let unavailable = || Failure::Retryable("Roc handler unavailable".to_owned());
    let body = amount.to_string();
    let request = format!(
        "POST /counters/dbos/increments/{key} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nAccept-Encoding: identity\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
        body.len()
    );
    let (status, value) = tokio::time::timeout(Duration::from_secs(3), exchange(port, request))
        .await
        .map_err(|_| unavailable())?
        .map_err(|_| unavailable())?;
    if status >= 500 || status == 429 {
        return Err(Failure::Retryable(format!("Roc handler returned {status}")));
    }
    if status != 200 && status != 201 {
        return Err(Failure::Rejected(format!(
            "Roc handler rejected the increment ({status})"
        )));
    }
    let invalid = || Failure::Rejected("Invalid counter response".to_owned());
    let value = &value[..value.len().min(33)];
    if value.is_empty() || value.len() > 32 || !value.iter().all(u8::is_ascii_digit) {
        return Err(invalid());
    }
    std::str::from_utf8(value)
        .ok()
        .and_then(|digits| digits.parse().ok())
        .ok_or_else(invalid)
}

async fn exchange(port: u16, request: String) -> std::io::Result<(u16, Vec<u8>)> {
    let malformed = || std::io::Error::new(std::io::ErrorKind::InvalidData, "malformed reply");
    let mut stream = tokio::net::TcpStream::connect(("127.0.0.1", port)).await?;
    stream.write_all(request.as_bytes()).await?;
    let mut reply = Vec::new();
    let mut chunk = [0u8; 4096];
    let head_end = loop {
        if let Some(end) = reply.windows(4).position(|window| window == b"\r\n\r\n") {
            break end;
        }
        let read = stream.read(&mut chunk).await?;
        if read == 0 {
            return Err(malformed());
        }
        reply.extend_from_slice(&chunk[..read]);
    };
    let head = std::str::from_utf8(&reply[..head_end]).map_err(|_| malformed())?;
    let mut lines = head.split("\r\n");
    let status: u16 = lines
        .next()
        .and_then(|line| line.split(' ').nth(1))
        .and_then(|code| code.parse().ok())
        .ok_or_else(malformed)?;
    let header = |name: &str| {
        head.split("\r\n").skip(1).find_map(|line| {
            let (key, value) = line.split_once(':')?;
            key.trim().eq_ignore_ascii_case(name).then(|| value.trim().to_owned())
        })
    };
    let mut body = reply[head_end + 4..].to_vec();
    let chunked = header("Transfer-Encoding").is_some_and(|value| value.to_ascii_lowercase().contains("chunked"));
    match header("Content-Length").map(|length| length.parse::<usize>()) {
        Some(Ok(length)) if !chunked => {
            while body.len() < length {
                let read = stream.read(&mut chunk).await?;
                if read == 0 {
                    return Err(malformed());
                }
                body.extend_from_slice(&chunk[..read]);
            }
            body.truncate(length);
        }
        Some(Err(_)) => return Err(malformed()),
        _ => {
            stream.read_to_end(&mut body).await?;
            if chunked {
                body = dechunk(&body).ok_or_else(malformed)?;
            }
        }
    }
    Ok((status, body))
}

fn dechunk(mut data: &[u8]) -> Option<Vec<u8>> {
    let mut body = Vec::new();
    loop {
        let line_end = data.windows(2).position(|window| window == b"\r\n")?;
        let size_text = std::str::from_utf8(&data[..line_end]).ok()?;
        let size = usize::from_str_radix(size_text.split(';').next()?.trim(), 16).ok()?;
        data = &data[line_end + 2..];
        if size == 0 {
            return Some(body);
        }
        body.extend_from_slice(data.get(..size)?);
        data = data.get(size + 2..)?;
    }
}

async fn serve(url: String, crash: bool) -> Result<(), Box<dyn std::error::Error>> {
    CRASH.set(crash).expect("set once");
    let dbos = DBOS::new(Config {
        app_version: Some(VERSION.to_owned()),
        ..Config::new(APPLICATION, url)
    });
    let portable = || WorkflowOptions {
        serialization: SerializationFormat::Portable,
        ..Default::default()
    };
    dbos.register_workflow_with("portable_example", portable(), portable_example)?;
    dbos.register_workflow_with("roc_increment", portable(), roc_increment)?;
    dbos.launch().await?;
    let queue = QueueOptions {
        polling_interval: Duration::from_millis(100),
        ..Default::default()
    };
    dbos.register_queue(QUEUE, queue, QueueConflict::UpdateIfLatestVersion)
        .await?;
    println!("Worker ready");
    std::io::stdout().flush()?;
    let mut termination =
        tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    tokio::select! {
        _ = termination.recv() => {}
        _ = tokio::signal::ctrl_c() => {}
    }
    dbos.shutdown().await;
    Ok(())
}

async fn result(url: String, workflow_id: &str) -> Result<(), Box<dyn std::error::Error>> {
    let client = Client::connect(ClientConfig {
        app_name: Some(APPLICATION.to_owned()),
        ..ClientConfig::new(url)
    })
    .await?;
    let handle = client.retrieve_workflow::<serde_json::Value, Failure>(workflow_id);
    let outcome = tokio::time::timeout(Duration::from_secs(30), handle.result()).await;
    client.close().await;
    println!("{}", serde_json::to_string(&outcome??)?);
    Ok(())
}

#[tokio::main]
async fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let url = match std::env::var(dbos::SYSTEM_DATABASE_URL_ENV) {
        Ok(url) => url,
        Err(_) => {
            eprintln!("rook-dbos-worker: set {}", dbos::SYSTEM_DATABASE_URL_ENV);
            return ExitCode::FAILURE;
        }
    };
    let outcome = match args.iter().map(String::as_str).collect::<Vec<_>>().as_slice() {
        ["run"] => serve(url, false).await,
        ["crash"] => serve(url, true).await,
        ["result", workflow_id] => result(url, workflow_id).await,
        _ => Err(USAGE.into()),
    };
    match outcome {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("rook-dbos-worker: {error}");
            ExitCode::FAILURE
        }
    }
}
