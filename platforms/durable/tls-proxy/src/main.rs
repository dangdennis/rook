//! `rook-tls-proxy CERT KEY UPSTREAM_PORT LISTEN_PORT`: terminate TLS (ALPN h2)
//! on 127.0.0.1:LISTEN_PORT and forward the bytes to a plain server on
//! 127.0.0.1:UPSTREAM_PORT. The durable and Rook Temporal tests put it in
//! front of `temporal server start-dev`, so the workers are tested against a
//! trusted CA, an untrusted one and a hostname mismatch.
use std::sync::Arc;
use tokio::net::{TcpListener, TcpStream};
use tokio_rustls::rustls::crypto::aws_lc_rs;
use tokio_rustls::rustls::pki_types::{pem::PemObject, CertificateDer, PrivateKeyDer};
use tokio_rustls::rustls::ServerConfig;
use tokio_rustls::TlsAcceptor;

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [cert, key, upstream, listen] = args.as_slice() else {
        eprintln!("usage: rook-tls-proxy CERT KEY UPSTREAM_PORT LISTEN_PORT");
        std::process::exit(2);
    };
    let certs = CertificateDer::pem_file_iter(cert)
        .and_then(|certs| certs.collect::<Result<Vec<_>, _>>())
        .unwrap_or_else(|e| panic!("cannot read {cert}: {e}"));
    let key =
        PrivateKeyDer::from_pem_file(key).unwrap_or_else(|e| panic!("cannot read {key}: {e}"));
    let mut config = ServerConfig::builder_with_provider(Arc::new(aws_lc_rs::default_provider()))
        .with_safe_default_protocol_versions()
        .expect("TLS 1.2 and 1.3")
        .with_no_client_auth()
        .with_single_cert(certs, key)
        .expect("a certificate matching its key");
    config.alpn_protocols = vec![b"h2".to_vec()];
    let acceptor = TlsAcceptor::from(Arc::new(config));
    let upstream = format!("127.0.0.1:{upstream}");
    let listener = TcpListener::bind(format!("127.0.0.1:{listen}"))
        .await
        .unwrap_or_else(|e| panic!("cannot listen on {listen}: {e}"));
    loop {
        let Ok((client, _)) = listener.accept().await else {
            continue;
        };
        let (acceptor, upstream) = (acceptor.clone(), upstream.clone());
        tokio::spawn(async move {
            let Ok(mut client) = acceptor.accept(client).await else {
                return;
            };
            let Ok(mut server) = TcpStream::connect(&upstream).await else {
                return;
            };
            let _ = tokio::io::copy_bidirectional(&mut client, &mut server).await;
        });
    }
}
