#!/bin/sh
# Run from the checkout root. The pg helper supplies a disposable cluster.
set -eu
dir=benchmarks/techempower
if [ "$#" = 0 ]; then
    tool=zig-out/bin/rook-helper
    mkdir -p .build
    "$tool" build "$dir/main.roc" .build/tfb --opt=speed >&2
    exec "$tool" pg sh "$dir/run.sh" --cluster
fi
[ "$1" = --cluster ] && [ "$PGHOST" = 127.0.0.1 ] && [ "$PGUSER" = rook ] || exit 1
"$PSQL" -Xq -v ON_ERROR_STOP=1 >&2 <<'SQL'
CREATE TABLE world (id integer PRIMARY KEY, randomnumber integer NOT NULL);
INSERT INTO world SELECT id, 1 + (id * 37 % 10000) FROM generate_series(1,10000) AS id;
ANALYZE world;
CREATE TABLE fortune (id integer PRIMARY KEY, message varchar(2048) NOT NULL);
INSERT INTO fortune (id, message) VALUES
(1, 'fortune: No such file or directory'),
(2, 'A computer scientist is someone who fixes things that aren''t broken.'),
(3, 'After enough decimal places, nobody gives a damn.'),
(4, 'A bad random number generator: 1, 1, 1, 1, 1, 4.33e+67, 1, 1, 1'),
(5, 'A computer program does what you tell it to do, not what you want it to do.'),
(6, 'Emacs is a nice operating system, but I prefer UNIX. — Tom Christaensen'),
(7, 'Any program that runs right is obsolete.'),
(8, 'A list is only as strong as its weakest link. — Donald Knuth'),
(9, 'Feature: A bug with seniority.'),
(10, 'Computers make very fast, very accurate mistakes.'),
(11, '<script>alert("This should not be displayed in a browser alert box.");</script>'),
(12, 'フレームワークのベンチマーク');
SQL
export ROOK_PORT
ROOK_PORT=$(zig-out/bin/rook-helper port)
base=http://127.0.0.1:$ROOK_PORT
.build/tfb > .build/tfb.log 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; wait "$server" || true' EXIT
trap 'exit 1' INT TERM
get() {
    curl --noproxy '*' -fsS --max-time 10 -D .build/tfb.headers "$base/$1" -o .build/tfb.body
    grep -qi '^date:' .build/tfb.headers
    grep -qi '^server: rook' .build/tfb.headers
    grep -qi "^content-type: $2" .build/tfb.headers
}
curl --noproxy '*' -fsS --retry 5 --retry-connrefused --retry-delay 1 --max-time 5 "$base/plaintext" >/dev/null
get plaintext text/plain
printf 'Hello, World!' | cmp - .build/tfb.body
get json application/json
jq -e '. == {"message":"Hello, World!"}' .build/tfb.body >/dev/null
get db application/json
world='def world: .randomNumber == (1 + (.id * 37 % 10000)) and keys == ["id","randomNumber"] and all(.[]; type=="number" and floor==. and .>=1 and .<=10000);'
jq -e "$world world" .build/tfb.body >/dev/null
for queries in 0 bad 20 128 129 501; do
    case $queries in 0|bad) expected=1;; 501) expected=500;; *) expected=$queries;; esac
    get "queries?queries=$queries" application/json
    jq -e --argjson n "$expected" "$world"' length==$n and all(.[];world)' .build/tfb.body >/dev/null
done
get fortunes 'text/html; charset=utf-8'
# The twelve stored rows and the added one, sorted by message and escaped.
[ "$(grep -o '<tr><td>[0-9]*</td>' .build/tfb.body | tr -cd '0-9\n' | tr '\n' ' ')" = "11 4 5 2 8 0 3 7 10 6 9 1 12 " ]
grep -qF '<td>&lt;script&gt;alert(&quot;This should not be displayed in a browser alert box.&quot;);&lt;/script&gt;</td>' .build/tfb.body
grep -qF '<td>フレームワークのベンチマーク</td>' .build/tfb.body
for queries in 0 bad 20 501; do
    case $queries in 0|bad) expected=1;; 501) expected=500;; *) expected=$queries;; esac
    get "updates?queries=$queries" application/json
    jq -e --argjson n "$expected" 'length==$n and all(.[]; keys == ["id","randomNumber"] and all(.[]; type=="number" and floor==. and .>=1 and .<=10000))' .build/tfb.body >/dev/null
    # Every returned number is stored. A row drawn twice keeps one of its numbers.
    "$PSQL" -XAt -v ON_ERROR_STOP=1 -v batch="$(cat .build/tfb.body)" > .build/tfb.stored <<'SQL'
SELECT bool_and(stored) FROM (SELECT bool_or(world.randomnumber = r."randomNumber") AS stored FROM json_to_recordset(:'batch') AS r(id integer, "randomNumber" integer) JOIN world USING (id) GROUP BY id) AS rows;
SQL
    [ "$(cat .build/tfb.stored)" = t ]
done
echo 'case,connections,pipeline,trial,requests,elapsed_us,rps,p50_ms,p95_ms,p99_ms,errors'
case ${TFB_LOAD:-baseline} in
    baseline) levels="1 8";;
    stress) levels="1 32";;
    *) echo "TFB_LOAD must be baseline or stress" >&2; exit 2;;
esac
for connections in $levels; do
    threads=2
    if [ "$connections" = 1 ]; then threads=1; fi
    for name in plaintext json db fortunes queries20 updates20; do
        case $name in
            queries20) path='queries?queries=20';;
            updates20) path='updates?queries=20';;
            *) path=$name;;
        esac
        trial=0
        while [ "$trial" -le 3 ]; do
            # Allow in-flight database work from the previous wrk process to finish.
            sleep 1
            seconds=5
            if [ "$trial" = 0 ]; then seconds=2; fi
            wrk -t"$threads" -c"$connections" -d"${seconds}s" -s "$dir/report.lua" "$base/$path" > .build/tfb-wrk.log
            row=$(sed -n 's/^RESULT //p' .build/tfb-wrk.log)
            if [ "$trial" -gt 0 ] && [ -n "$row" ]; then echo "$name,$connections,1,$trial,$row"; fi
            echo "$row" | awk -F, 'NF!=7 || $1<=0 || $2<=0 || $3<=0 || $4<=0 || $5<$4 || $6<$5 || $7!=0 {exit 1}' || { cat .build/tfb-wrk.log >&2; exit 1; }
            trial=$((trial+1))
        done
    done
done
