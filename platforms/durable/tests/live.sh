#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# The live tests are ignored by plain `cargo test`; ROOK_ENGINE picks the engine.
live() { ROOK_ENGINE=$1 cargo test --locked "${@:2}" --test live -- --ignored --nocapture; }
cargo build --locked -p rook-tls-proxy
proxy_binary="${CARGO_TARGET_DIR:-target}/debug/rook-tls-proxy"
tmp=$(mktemp -d)
cleanup() {
    if [[ -n ${proxy:-} ]]; then kill "$proxy" 2>/dev/null || true; wait "$proxy" || true; fi
    if [[ -n ${server:-} ]]; then
        kill "$server" 2>/dev/null || true
        wait "$server" || true
    fi
    if [[ -f "$tmp/postgres/postmaster.pid" ]]; then
        pg_ctl -D "$tmp/postgres" stop -m fast
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT

password=$(openssl rand -hex 24)
printf '%s\n' "$password" >"$tmp/password"
initdb -D "$tmp/postgres" --auth-local=reject --auth-host=scram-sha-256 \
    --username=rook --pwfile="$tmp/password" --locale=C --encoding=UTF8 >/dev/null
pg_ctl -D "$tmp/postgres" -l "$tmp/postgres.log" -o "-k '' -h 127.0.0.1 -p 5466" start
DBOS_SYSTEM_DATABASE_URL="postgresql://rook:$password@127.0.0.1:5466/postgres?sslmode=disable" \
    live dbos -p rook-reminders

unset TEMPORAL_API_KEY ROOK_TEMPORAL_CA_FILE
export TEMPORAL_NAMESPACE=default
export ROOK_TEMPORAL_ENDPOINT=http://127.0.0.1:7323
temporal server start-dev --headless --ip 127.0.0.1 --port 7323 >"$tmp/temporal.log" 2>&1 &
server=$!
for _ in {1..50}; do
    kill -0 "$server"
    if temporal operator cluster health --address 127.0.0.1:7323 >/dev/null 2>&1; then
        break
    fi
    sleep 0.2
done
kill -0 "$server"
temporal operator cluster health --address 127.0.0.1:7323
live temporal -p rook-reminders

openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=Test CA' \
    -keyout "$tmp/ca.key" -out "$tmp/ca.pem" 2>"$tmp/openssl.log"
openssl req -newkey rsa:2048 -nodes -subj '/CN=localhost' \
    -keyout "$tmp/server.key" -out "$tmp/server.csr" 2>>"$tmp/openssl.log"
printf 'subjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\n' >"$tmp/ext"
openssl x509 -req -days 1 -in "$tmp/server.csr" -CA "$tmp/ca.pem" -CAkey "$tmp/ca.key" \
    -CAcreateserial -out "$tmp/server.pem" -extfile "$tmp/ext" 2>>"$tmp/openssl.log"
"$proxy_binary" "$tmp/server.pem" "$tmp/server.key" 7323 7324 &
proxy=$!
sleep 1
kill -0 "$proxy"
export ROOK_TEMPORAL_ENDPOINT=https://127.0.0.1:7324
export ROOK_TEMPORAL_CA_FILE="$tmp/ca.pem"
live temporal -p rook-reminders
