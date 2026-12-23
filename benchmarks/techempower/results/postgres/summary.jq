# jq -Rrs -f summary.jq trials.csv
def median: sort | .[2];
def valid:
  length == 16 and .[2] == "8" and .[10] == "0" and
  all(.[4:10][]; tonumber > 0) and (.[15] | tonumber > 0) and
  (.[7] | tonumber) <= (.[8] | tonumber) and
  (.[8] | tonumber) <= (.[9] | tonumber) and
  (((.[4] | tonumber) * 1000000 / (.[5] | tonumber) - (.[6] | tonumber)) | fabs) <= 0.0051;

split("\n") | map(select(length > 0)) | .[1:] | map(split(",")) |
if length != 20 or any(.[]; valid | not)
then error("Expected 20 error-free eight-connection trials") else . end |
"path,variant,median_rps,p50_ms,p95_ms,p99_ms,postgres_cpu_us_per_request",
(("db","queries20") as $path | ("original","native") as $variant |
 map(select(.[0] == $variant and .[1] == $path)) |
 if (map(.[3]) | sort) != ["1","2","3","4","5"] then error("Missing or duplicate trial") else . end |
 [$path,$variant,((6,7,8,9,15) as $i | map(.[$i] | tonumber) | median)] | join(","))
