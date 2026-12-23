use crate::{abi::roc_host, roc_platform_abi::RocStr, temporal_codec};
use bytes::{BufMut, Bytes, BytesMut};
use http_body_util::{BodyExt, Full};
use hyper::{HeaderMap, Request, StatusCode, Uri};
use hyper_rustls::{HttpsConnector, HttpsConnectorBuilder};
use hyper_util::client::legacy::{connect::HttpConnector, Client};
use hyper_util::rt::{TokioExecutor, TokioTimer};
use rustls::pki_types::{pem::PemObject, CertificateDer};
use std::io::Read;
#[path = "temporal_endpoint.rs"]
mod endpoint;
use endpoint::Transport;
use std::path::Path;
use std::sync::{mpsc, Arc, Mutex};
use std::time::Duration;
use tokio::runtime::Runtime;
use tokio::sync::Semaphore;

const MAX_PROTO: usize = 1 << 20;
const MAX_JSON: usize = 2 << 20;
const CONNECT: Duration = Duration::from_secs(5);
static SLOTS: Semaphore = Semaphore::const_new(32);
static SHARED: Mutex<Option<Service>> = Mutex::new(None);

type Channel = Client<HttpsConnector<HttpConnector>, Full<Bytes>>;
type Result<T> = std::result::Result<T, ()>;

struct Service {
    runtime: Runtime,
    origin: String,
    channel: Channel,
}

fn origin(endpoint: &str) -> Result<String> {
    let uri = endpoint.parse::<Uri>().map_err(|_| ())?;
    if uri.path() != "/" || uri.query().is_some() {
        return Err(());
    }
    let authority = uri.authority().ok_or(())?;
    if authority.as_str().contains('@') {
        return Err(());
    }
    match Transport::parse(uri.scheme_str().ok_or(())?, authority.host()).ok_or(())? {
        Transport::Tls => Ok(format!("https://{authority}")),
        Transport::Loopback(ip) => {
            let addr = std::net::SocketAddr::new(ip, authority.port_u16().unwrap_or(80));
            Ok(format!("http://{addr}"))
        }
    }
}

fn channel(ca_file: Option<&Path>) -> Result<Channel> {
    let builder = HttpsConnectorBuilder::new();
    let builder = if let Some(path) = ca_file {
        let file = std::fs::File::open(path).map_err(|_| ())?;
        let mut pem = Vec::new();
        file.take(MAX_PROTO as u64 + 1)
            .read_to_end(&mut pem)
            .map_err(|_| ())?;
        if pem.len() > MAX_PROTO {
            return Err(());
        }
        let mut roots = rustls::RootCertStore::empty();
        for cert in CertificateDer::pem_slice_iter(&pem) {
            roots.add(cert.map_err(|_| ())?).map_err(|_| ())?;
        }
        if roots.is_empty() {
            return Err(());
        }
        let tls = rustls::ClientConfig::builder_with_provider(Arc::new(
            rustls::crypto::ring::default_provider(),
        ))
        .with_safe_default_protocol_versions()
        .map_err(|_| ())?
        .with_root_certificates(roots)
        .with_no_client_auth();
        builder.with_tls_config(tls)
    } else {
        builder.with_webpki_roots()
    };

    let mut tcp = HttpConnector::new();
    tcp.enforce_http(false);
    tcp.set_connect_timeout(Some(CONNECT));
    let connector = builder.https_or_http().enable_http2().wrap_connector(tcp);
    Ok(Client::builder(TokioExecutor::new())
        .http2_only(true)
        .pool_timer(TokioTimer::new())
        .pool_idle_timeout(Duration::from_secs(90))
        .retry_canceled_requests(false)
        .build(connector))
}

impl Service {
    fn new() -> Result<Self> {
        let endpoint = match std::env::var("ROOK_TEMPORAL_ENDPOINT") {
            Ok(value) => value,
            Err(std::env::VarError::NotPresent) => "http://127.0.0.1:7233".to_owned(),
            Err(_) => return Err(()),
        };
        let origin = origin(&endpoint)?;
        let ca = std::env::var_os("ROOK_TEMPORAL_CA_FILE");
        if ca.is_some() && !origin.starts_with("https://") {
            return Err(());
        }
        let channel = channel(ca.as_deref().map(Path::new))?;
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("rook-temporal")
            .enable_all()
            .build()
            .map_err(|_| ())?;
        Ok(Self {
            runtime,
            origin,
            channel,
        })
    }
}

fn method_deadline(method: &str) -> Result<Duration> {
    match method {
        "PollWorkflowTaskQueue" | "PollActivityTaskQueue" => Ok(Duration::from_secs(68)),
        "RespondWorkflowTaskCompleted"
        | "RespondActivityTaskCompleted"
        | "RespondActivityTaskFailed" => Ok(Duration::from_secs(10)),
        _ => Err(()),
    }
}

fn grpc_status(headers: &HeaderMap) -> Result<Option<()>> {
    let mut values = headers.get_all("grpc-status").iter();
    match (values.next(), values.next()) {
        (None, None) => Ok(None),
        (Some(value), None) if value.as_bytes() == b"0" => Ok(Some(())),
        _ => Err(()),
    }
}

fn message(frame: &[u8]) -> Result<&[u8]> {
    if frame.len() < 5 || frame[0] != 0 {
        return Err(());
    }
    let len = u32::from_be_bytes([frame[1], frame[2], frame[3], frame[4]]) as usize;
    if len > MAX_PROTO || frame.len() != len + 5 {
        return Err(());
    }
    Ok(&frame[5..])
}

async fn request(
    channel: Channel,
    uri: String,
    body: Vec<u8>,
    deadline: Duration,
) -> Result<Vec<u8>> {
    let mut frame = BytesMut::with_capacity(body.len() + 5);
    frame.put_u8(0);
    frame.put_u32(body.len() as u32);
    frame.extend_from_slice(&body);
    let req = Request::post(uri)
        .header("content-type", "application/grpc")
        .header("te", "trailers")
        .header("grpc-timeout", format!("{}S", deadline.as_secs()))
        .body(Full::new(frame.freeze()))
        .map_err(|_| ())?;
    let response = channel.request(req).await.map_err(|_| ())?;
    if response.status() != StatusCode::OK {
        return Err(());
    }
    let content_type = response
        .headers()
        .get("content-type")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.split(';').next())
        .map(str::trim);
    if !matches!(
        content_type,
        Some("application/grpc" | "application/grpc+proto")
    ) {
        return Err(());
    }
    let mut status = grpc_status(response.headers())?;
    let mut body = response.into_body();
    let mut frame = Vec::new();
    while let Some(part) = body.frame().await {
        let part = part.map_err(|_| ())?;
        match part.into_data() {
            Ok(data) => {
                if status.is_some() || data.len() > MAX_PROTO + 5 - frame.len() {
                    return Err(());
                }
                frame.extend_from_slice(&data);
            }
            Err(part) => {
                if status.is_some() {
                    return Err(());
                }
                status = grpc_status(&part.into_trailers().map_err(|_| ())?)?;
            }
        }
    }
    status.ok_or(())?;
    Ok(message(&frame)?.to_vec())
}

fn call(method: &str, json: &str) -> Result<String> {
    let deadline = method_deadline(method)?;
    if json.len() > MAX_JSON {
        return Err(());
    }
    let permit = SLOTS.try_acquire().map_err(|_| ())?;
    let encoded = temporal_codec::encode(method, json).map_err(|_| ())?;
    if encoded.len() > MAX_PROTO {
        return Err(());
    }
    let (tx, rx) = mpsc::sync_channel(1);
    {
        let mut service = SHARED.lock().map_err(|_| ())?;
        if SLOTS.is_closed() {
            return Err(());
        }
        if service.is_none() {
            *service = Some(Service::new()?);
        }
        let service = service.as_ref().ok_or(())?;
        let channel = service.channel.clone();
        let uri = format!(
            "{}/temporal.api.workflowservice.v1.WorkflowService/{method}",
            service.origin
        );
        service.runtime.spawn(async move {
            let _permit = permit;
            let result = tokio::time::timeout(deadline, request(channel, uri, encoded, deadline))
                .await
                .unwrap_or(Err(()));
            let _ = tx.send(result);
        });
    }
    let bytes = rx
        .recv_timeout(deadline + Duration::from_secs(1))
        .map_err(|_| ())??;
    let json = temporal_codec::decode(method, &bytes).map_err(|_| ())?;
    if json.len() > MAX_JSON {
        return Err(());
    }
    Ok(json)
}

pub(crate) fn shutdown() {
    SLOTS.close();
    if let Ok(mut shared) = SHARED.lock() {
        if let Some(service) = shared.take() {
            drop(service.channel);
            service.runtime.shutdown_background();
        }
    }
}

#[no_mangle]
pub extern "C" fn hosted_temporal_rpc(method: RocStr, json: RocStr) -> RocStr {
    let host = roc_host();
    let result = crate::inline::blocking(|| call(method.as_str(), json.as_str())).unwrap_or_default();
    unsafe {
        method.decref(host);
        json.decref(host);
    }
    RocStr::from_str(&result, host)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn endpoint_limits_plaintext_to_loopback() {
        for endpoint in [
            "http://example.org",
            "http://127.0.0.1@public.test",
            "https://example.org/api",
            "https://example.org/?secret=x",
            "ftp://127.0.0.1",
        ] {
            assert!(origin(endpoint).is_err(), "{endpoint}");
        }
        assert_eq!(
            origin("http://localhost:7233").unwrap(),
            "http://127.0.0.1:7233"
        );
        for endpoint in [
            "http://127.0.0.1:7233",
            "http://[::1]:7233",
            "https://example.org:7233",
        ] {
            assert_eq!(origin(endpoint).unwrap(), endpoint);
        }
    }

    #[test]
    fn unary_message_requires_one_uncompressed_bounded_frame() {
        assert_eq!(message(&[0, 0, 0, 0, 0]).unwrap(), b"");
        for frame in [
            &[1, 0, 0, 0, 0][..],
            &[0, 0, 0, 0, 1],
            &[0, 0, 0, 0, 0, 9],
            &[0, 0, 0, 0],
            &[0, 1, 0, 0, 0],
        ] {
            assert!(message(frame).is_err());
        }
    }

    #[tokio::test]
    async fn reuses_a_single_http2_connection_and_requires_success_trailers() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let server = tokio::spawn(async move {
            let (socket, _) = listener.accept().await.unwrap();
            let mut connection = h2::server::handshake(socket).await.unwrap();
            while let Some(stream) = connection.accept().await {
                let (req, mut respond) = stream.unwrap();
                tokio::spawn(async move {
                    assert_eq!(req.headers()["grpc-timeout"], "2S");
                    let path = req.uri().path().to_owned();
                    let mut body = req.into_body();
                    let mut bytes = Vec::new();
                    while let Some(chunk) = body.data().await {
                        bytes.extend_from_slice(&chunk.unwrap());
                    }
                    assert_eq!(message(&bytes).unwrap(), b"request");
                    let response = hyper::Response::builder()
                        .header("content-type", "application/grpc+proto")
                        .body(())
                        .unwrap();
                    let mut send = respond.send_response(response, false).unwrap();
                    send.send_data(
                        Bytes::from_static(b"\0\0\0\0\x02ok"),
                        path == "/missing-status",
                    )
                    .unwrap();
                    if path != "/missing-status" {
                        let mut trailers = HeaderMap::new();
                        trailers.insert(
                            "grpc-status",
                            if path == "/failure" { "16" } else { "0" }.parse().unwrap(),
                        );
                        send.send_trailers(trailers).unwrap();
                    }
                });
            }
        });
        let client = channel(None).unwrap();
        let deadline = Duration::from_secs(2);
        for path in ["/success", "/failure", "/missing-status", "/success"] {
            let result = tokio::time::timeout(
                deadline,
                request(
                    client.clone(),
                    format!("http://{address}{path}"),
                    b"request".to_vec(),
                    deadline,
                ),
            )
            .await
            .unwrap();
            if path == "/success" {
                assert_eq!(result.unwrap(), b"ok");
            } else {
                assert!(result.is_err());
            }
        }
        drop(client);
        tokio::time::timeout(deadline, server)
            .await
            .unwrap()
            .unwrap();
    }
}
