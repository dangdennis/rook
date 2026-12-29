//! Single-use HTTPS POST to untrusted public destinations. Use the host's
//! bounded DNS work queue, TLS roots and runtime. No redirects or pooled
//! connections. The caller supplies JSON and application headers only.
use super::{outbound_http, TypedDnsResolver, OUTBOUND_GATE};
use crate::{abi::roc_host, roc_platform_abi::RocStr};
use http_body_util::{BodyExt, Full};
use hyper::{
    header::{HeaderName, HeaderValue},
    Request, Uri,
};
use hyper_rustls::HttpsConnectorBuilder;
use hyper_util::{
    client::legacy::{connect::HttpConnector, Client},
    rt::TokioExecutor,
};
use std::{
    net::{IpAddr, SocketAddr, ToSocketAddrs},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    time::{Duration, Instant},
};

const INVALID: &str = "InvalidDestination";
const NETWORK: &str = "Transport";
const DEADLINE: Duration = Duration::from_secs(8);

fn public(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => {
            let [a, b, c, _] = v.octets();
            !v.is_private()
                && !v.is_loopback()
                && !v.is_link_local()
                && !v.is_documentation()
                && !matches!(
                    (a, b, c),
                    (0 | 224..=255, _, _)
                        | (100, 64..=127, _)
                        | (192, 0, 0)
                        | (192, 88, 99)
                        | (198, 18..=19, _)
                )
        }
        IpAddr::V6(v) => {
            let [a, b, ..] = v.segments();
            // Native global unicast only. Exclude transition and special-use prefixes.
            (0x2000..=0x3fff).contains(&a)
                && !matches!(
                    (a, b),
                    (0x2001, 0..=0x1ff | 0xdb8) | (0x2002, _) | (0x3fff, 0..=0xfff)
                )
        }
    }
}

fn endpoint(url: &str) -> Result<Uri, &'static str> {
    if url.len() > 4096
        || !url.starts_with("https://")
        || url.contains(['#', '\\'])
        || !url.bytes().all(|b| b.is_ascii_graphic())
    {
        return Err(INVALID);
    }
    let uri: Uri = url.parse().map_err(|_| INVALID)?;
    let authority = uri.authority().ok_or(INVALID)?;
    let host = authority.host();
    // Hyper bypasses custom DNS for literal IPs. Require a DNS hostname.
    if authority.as_str().contains(['@', '%'])
        || host.parse::<IpAddr>().is_ok()
        || host.is_empty()
        || !host
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'.')
        || !matches!(authority.as_str().strip_prefix(host), Some("" | ":443"))
    {
        return Err(INVALID);
    }
    Ok(uri)
}

#[derive(serde::Deserialize)]
struct Header {
    name: String,
    value: String,
}

fn request(
    url: &str,
    headers: &str,
    body: &str,
) -> Result<Request<Full<bytes::Bytes>>, &'static str> {
    let uri = endpoint(url)?;
    let invalid = "InvalidRequest";
    if body.len() > 16384 || headers.len() > 8192 {
        return Err(invalid);
    }
    let mut req = Request::post(uri).header("content-type", "application/json");
    for header in serde_json::from_str::<Vec<Header>>(headers).map_err(|_| invalid)? {
        let name = HeaderName::from_bytes(header.name.as_bytes()).map_err(|_| invalid)?;
        if matches!(
            name.as_str(),
            "host"
                | "content-length"
                | "content-type"
                | "connection"
                | "transfer-encoding"
                | "upgrade"
                | "expect"
                | "te"
                | "trailer"
                | "proxy-authorization"
        ) {
            return Err(invalid);
        }
        let value = HeaderValue::from_str(&header.value).map_err(|_| invalid)?;
        req = req.header(name, value);
    }
    req.body(Full::new(bytes::Bytes::copy_from_slice(body.as_bytes())))
        .map_err(|_| invalid)
}

fn checked(addrs: Vec<SocketAddr>, blocked: &AtomicBool) -> std::io::Result<Vec<SocketAddr>> {
    if addrs.iter().any(|addr| !public(addr.ip())) {
        blocked.store(true, Ordering::Relaxed);
        return Err(std::io::ErrorKind::PermissionDenied.into());
    }
    Ok(addrs)
}

fn post(url: &str, headers: &str, body: &str) -> Result<String, &'static str> {
    let req = request(url, headers, body)?;
    let deadline = Instant::now() + DEADLINE;
    let _permit = OUTBOUND_GATE.acquire(deadline).map_err(|_| NETWORK)?;
    let outbound = outbound_http();
    let blocked = Arc::new(AtomicBool::new(false));
    let deny = blocked.clone();
    // Inspect the exact addresses handed to the connector. The URI is never
    // rewritten, so TLS authentication remains bound to the requested name.
    let resolver = TypedDnsResolver {
        gate: outbound.dns_gate.clone(),
        resolve: Arc::new(move |host| {
            checked((host.as_str(), 0).to_socket_addrs()?.collect(), &deny)
        }),
    };
    outbound.runtime.block_on(async {
        tokio::time::timeout_at(deadline.into(), async {
            let mut http = HttpConnector::new_with_resolver(resolver);
            http.enforce_http(false);
            let tls = HttpsConnectorBuilder::new()
                .with_webpki_roots()
                .https_only()
                .enable_http1()
                .wrap_connector(http);
            let client = Client::builder(TokioExecutor::new())
                .retry_canceled_requests(false)
                .pool_max_idle_per_host(0)
                .build(tls);
            let res = client.request(req).await.map_err(|_| {
                if blocked.load(Ordering::Relaxed) {
                    INVALID
                } else {
                    NETWORK
                }
            })?;
            let status = res.status().as_u16();
            // Preserve permanent responses such as 410 even on a large error page.
            if !(200..300).contains(&status) {
                return Ok(status.to_string());
            }
            let mut body = res.into_body();
            let mut buf = Vec::new();
            while let Some(frame) = body.frame().await {
                if let Ok(data) = frame.map_err(|_| NETWORK)?.into_data() {
                    if data.len() > 4096 - buf.len() {
                        return Err("ResponseTooLarge");
                    }
                    buf.extend_from_slice(&data);
                }
            }
            Ok(format!("{status}{}", String::from_utf8_lossy(&buf)))
        })
        .await
        .map_err(|_| "Timeout")?
    })
}

#[no_mangle]
pub extern "C" fn hosted_public_post(url: RocStr, headers: RocStr, body: RocStr) -> RocStr {
    let result = crate::inline::blocking(|| post(url.as_str(), headers.as_str(), body.as_str()));
    let host = roc_host();
    // SAFETY: Roc transfers one reference per argument, all borrows have ended.
    unsafe {
        url.decref(host);
        headers.decref(host);
        body.decref(host);
    }
    RocStr::from_str(result.as_deref().unwrap_or_else(|e| *e), host)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reject_mixed_resolution_and_local_addresses() {
        for ip in [
            "127.0.0.1",
            "169.254.169.254",
            "172.16.0.5",
            "10.0.0.1",
            "100.64.0.1",
            "192.168.1.1",
            "224.0.0.1",
            "::1",
            "::ffff:127.0.0.1",
            "fe80::1",
            "fc00::1",
            "2002:7f00:1::",
            "2001:db8::1",
        ] {
            assert!(!public(ip.parse().unwrap()), "{ip}");
        }
        let blocked = AtomicBool::new(false);
        let first = "1.1.1.1:443".parse().unwrap();
        assert!(checked(vec![first], &blocked).is_ok());
        assert!(checked(vec![first, "127.0.0.1:443".parse().unwrap()], &blocked).is_err());
        assert!(blocked.load(Ordering::Relaxed));
    }
    #[test]
    fn require_https_dns_name_and_safe_headers() {
        let url = "https://events.example:443/test?foo=bar";
        assert!(request(url, "[]", "{}").is_ok());
        assert!(request(url, r#"[{"name":"host","value":"other.example"}]"#, "{}").is_err());
        for url in [
            "http://example.org",
            "https://user@host",
            "https://[::1]",
            "https://127.0.0.1",
            "https://host:8080",
            "https://host/#x",
            "https://host/\r\n",
        ] {
            assert!(endpoint(url).is_err(), "{url}");
        }
    }
}
