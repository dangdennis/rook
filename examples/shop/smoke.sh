#!/bin/sh
# Check the tutorial's defaults without touching the reader's database.
set -eu
case $1 in
    /*) binary=$1 ;;
    *) binary=$PWD/$1 ;;
esac
work=$(mktemp -d)
port=${2:-8000}
base=http://127.0.0.1:$port
unset ROOK_BACKEND ROOK_DB ROOK_PORT ROOK_INSPECT
# CI runs in parallel with the repo smoke suite; the local test checks the actual default.
if [ "$#" -gt 1 ]; then export ROOK_PORT="$port"; fi
cd "$work"
pid=
stop() {
    if [ -n "$pid" ]; then
        kill "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
        pid=
    fi
}
trap 'stop; rm -rf "$work"' EXIT
start() {
    if curl -sS --max-time 1 "$base/" >/dev/null 2>&1; then
        echo "Port $port is in use. Stop the local server before testing the shop." >&2
        exit 1
    fi
    "$binary" >"$work/server.log" 2>&1 &
    pid=$!
    n=0
    until curl -fsS --max-time 2 "$base/hello/roc" -o "$work/ready" 2>/dev/null; do
        n=$((n + 1))
        if [ "$n" -ge 50 ] || ! kill -0 "$pid" 2>/dev/null; then
            cat "$work/server.log" >&2
            exit 1
        fi
        sleep 0.1
    done
    kill -0 "$pid"
    grep -Fq 'Hello, roc!' "$work/ready"
    test -f shop.sqlite
}
post() {
    curl -sS --max-time 5 -D "$work/headers" -o "$work/body" -w '%{http_code}' \
        -H "Origin: $base" --data-urlencode "id=$1" --data-urlencode "title=$2" "$base/orders"
}
start
test "$(post first '')" = 422
test "$(post first 'First order')" = 303
grep -iq '^location: /orders/first' "$work/headers"
test "$(post first 'Second title')" = 409
curl -fsS --max-time 5 "$base/orders" | grep -Fq '/orders/first'
curl -fsS --max-time 5 "$base/orders/first" | grep -Fq 'First order'
for path in /orders /api/orders; do
    status=$(curl -sS --max-time 5 -o /dev/null -w '%{http_code}' "$base$path?limit=0")
    test "$status" = 400
done
stop
start
curl -fsS --max-time 5 "$base/api/orders/first" | grep -Fq 'First order'
echo 'Shop form, duplicate protection, and restart passed.'
