// Shared by the native web overlay and durable worker. Resolve localhost
// ourselves so plaintext is never sent to a name resolved by DNS.
use std::net::{IpAddr, Ipv4Addr};

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Transport {
    Tls,
    Loopback(IpAddr),
}

impl Transport {
    pub(crate) fn parse(scheme: &str, host: &str) -> Option<Self> {
        match scheme {
            "https" if !host.is_empty() => Some(Self::Tls),
            "http" => {
                let ip = if host.eq_ignore_ascii_case("localhost") {
                    IpAddr::V4(Ipv4Addr::LOCALHOST)
                } else {
                    host.strip_prefix('[')
                        .and_then(|s| s.strip_suffix(']'))
                        .unwrap_or(host)
                        .parse()
                        .ok()?
                };
                ip.is_loopback().then_some(Self::Loopback(ip))
            }
            _ => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plaintext_stays_on_loopback() {
        for name in ["localhost", "127.0.0.1", "[::1]"] {
            assert!(matches!(
                Transport::parse("http", name),
                Some(Transport::Loopback(_))
            ));
        }
        for name in ["example.org", "192.0.2.10", "[2001:db8::1]"] {
            assert_eq!(Transport::parse("http", name), None);
            assert_eq!(Transport::parse("https", name), Some(Transport::Tls));
        }
        assert_eq!(Transport::parse("ftp", "localhost"), None);
    }
}
