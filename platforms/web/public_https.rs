//! Buffered public HTTPS. Reuse the HTTP ABI, request builder, bounded DNS
//! queue and response reader. Each exchange gets a fresh, vetted connector.
use super::{
    buffered_exchange, build_hyper_request_from_parts, endpoint_for_request,
    internal_response_to_roc, outbound_http, AcquireError, InternalResponse, OutboundBody,
    TransportError, TypedDnsResolver, OUTBOUND_GATE,
};
use crate::{abi::roc_host, roc_platform_abi::*};
use hyper::{header::HeaderName, Request, Uri};
use hyper_rustls::HttpsConnectorBuilder;
use hyper_util::{
    client::legacy::{connect::HttpConnector, Client},
    rt::TokioExecutor,
};
use std::mem::ManuallyDrop;
use std::{
    net::{IpAddr, SocketAddr, ToSocketAddrs},
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    time::{Duration, Instant},
};
use HostHttpPublicHttpsErr as Error;

const MAX_TIMEOUT_MS: u64 = 8000;
const MAX_RESPONSE_BYTES: u64 = 4096;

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

fn endpoint(url: &str) -> Result<(), Error> {
    if url.len() > 4096
        || !url.starts_with("https://")
        || url.contains(['#', '\\'])
        || !url.bytes().all(|b| b.is_ascii_graphic())
    {
        return Err(Error::InvalidDestination);
    }
    let uri: Uri = url.parse().map_err(|_| Error::InvalidDestination)?;
    let authority = uri.authority().ok_or(Error::InvalidDestination)?;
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
        return Err(Error::InvalidDestination);
    }
    Ok(())
}

fn request<'a>(
    method: u8,
    url: &str,
    headers: impl Iterator<Item = (&'a str, &'a str)> + Clone,
    body: &[u8],
) -> Result<Request<OutboundBody>, Error> {
    endpoint(url)?;
    // Only standard HTTP methods, excluding CONNECT, TRACE and extensions.
    if !matches!(method, 1 | 3..=8) || body.len() > 16384 {
        return Err(Error::InvalidRequest);
    }
    let mut remaining = 8192usize;
    for (name, value) in headers.clone() {
        remaining = remaining
            .checked_sub(name.len() + value.len() + 4)
            .ok_or(Error::InvalidRequest)?;
        let name = HeaderName::from_bytes(name.as_bytes()).map_err(|_| Error::InvalidRequest)?;
        if matches!(
            name.as_str(),
            "host"
                | "content-length"
                | "connection"
                | "transfer-encoding"
                | "upgrade"
                | "expect"
                | "te"
                | "trailer"
                | "proxy-authorization"
        ) {
            return Err(Error::InvalidRequest);
        }
    }
    build_hyper_request_from_parts(method, "", url, headers, body)
        .map_err(|_| Error::InvalidRequest)
}

fn checked(addrs: Vec<SocketAddr>, blocked: &AtomicBool) -> std::io::Result<Vec<SocketAddr>> {
    if addrs.iter().any(|addr| !public(addr.ip())) {
        blocked.store(true, Ordering::Relaxed);
        return Err(std::io::ErrorKind::PermissionDenied.into());
    }
    Ok(addrs)
}

fn send(args: &HostHttpPublicHttpsArgs) -> Result<InternalResponse, Error> {
    if args.operation != 0 || args.stream_id != 0 {
        return Err(Error::InvalidRequest);
    }
    let req = request(
        args.method,
        args.uri.as_str(),
        args.headers
            .as_slice()
            .iter()
            .map(|h| (h.name.as_str(), h.value.as_str())),
        args.body.as_slice(),
    )?;
    let endpoint = endpoint_for_request(&req).map_err(|_| Error::InvalidDestination)?;
    let deadline = Instant::now() + Duration::from_millis(args.timeout_ms.clamp(1, MAX_TIMEOUT_MS));
    let limit = args.max_response_bytes.min(MAX_RESPONSE_BYTES);
    let _permit = OUTBOUND_GATE.acquire(deadline).map_err(|err| match err {
        AcquireError::TimedOut => Error::Timeout,
        AcquireError::Saturated => Error::Transport,
    })?;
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
            buffered_exchange(req, endpoint, &client, limit, true)
                .await
                .map_err(|err| match err {
                    _ if blocked.load(Ordering::Relaxed) => Error::InvalidDestination,
                    TransportError::ResponseTooLarge { .. } => Error::ResponseTooLarge,
                    TransportError::Timeout => Error::Timeout,
                    _ => Error::Transport,
                })
        })
        .await
        .map_err(|_| Error::Timeout)?
    })
}

#[no_mangle]
pub extern "C" fn hosted_http_public_https_v1(
    args: HostHttpPublicHttpsArgs,
) -> HostHttpPublicHttpsResult {
    use HostHttpPublicHttpsResultPayload as Payload;
    use HostHttpPublicHttpsResultTag as Tag;
    let result = crate::inline::blocking(|| send(&args));
    let host = roc_host();
    // SAFETY: the call owns the inputs and send has released all borrows.
    unsafe { args.decref(host) };
    match result {
        Ok(response) => HostHttpPublicHttpsResult {
            tag: Tag::Ok,
            payload: Payload {
                ok: ManuallyDrop::new(internal_response_to_roc(response, host)),
            },
        },
        Err(error) => HostHttpPublicHttpsResult {
            tag: Tag::Err,
            payload: Payload {
                err: ManuallyDrop::new(error),
            },
        },
    }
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
        let headers = [("content-type", "application/octet-stream")];
        let binary = request(7, url, headers.into_iter(), &[0xff, 0]).unwrap();
        assert_eq!(binary.method(), "POST");
        assert_eq!(binary.headers()["content-type"], "application/octet-stream");
        assert_eq!(
            request(3, url, [].into_iter(), &[]).unwrap().method(),
            "GET"
        );
        for method in [0, 2, 9, 255] {
            assert!(request(method, url, [].into_iter(), &[]).is_err());
        }
        for name in ["Host", "transfer-encoding", "connection", "content-length"] {
            assert!(request(7, url, [(name, "other")].into_iter(), b"{}").is_err());
        }
        assert!(request(7, url, [].into_iter(), &[0; 16385]).is_err());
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
