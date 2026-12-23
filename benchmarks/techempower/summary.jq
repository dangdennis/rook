# jq -Rrs -f summary.jq results.csv
def median: sort | .[1];
def cases: ["plaintext", "json", "db", "fortunes", "queries20", "updates20"];
def valid:
    length == 11 and .[2] == "1" and .[10] == "0" and
    all(.[4:10][]; tonumber > 0) and
    (.[7] | tonumber) <= (.[8] | tonumber) and
    (.[8] | tonumber) <= (.[9] | tonumber);

split("\n") | map(select(length > 0)) | .[1:] | map(split(",")) |
(map(.[1]) | unique) as $levels |
if length != 36 or ($levels != ["1","8"] and $levels != ["1","32"]) or any(.[]; valid | not)
then error("Expected 36 complete, error-free trials at pipeline depth one") else . end |
"case,connections,median_rps,median_p50_ms,median_p95_ms,median_p99_ms",
(cases[] as $case | $levels[] as $c |
 map(select(.[0] == $case and .[1] == $c)) |
 if (map(.[3]) | sort) != ["1","2","3"] then error("Missing or duplicate trial") else . end |
 [$case,$c,(range(6;10) as $i | map(.[$i] | tonumber) | median)] | join(","))
