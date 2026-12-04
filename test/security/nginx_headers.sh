#!/usr/bin/env bash
# Probe a running local deployment with its production packs and a synthetic upload.
set -euo pipefail
if [[ $# != 4 || ! "$1" =~ ^https?://(localhost|127\.0\.0\.1):[0-9]+$ || ! "$2" =~ ^(report-only|enforce)$ ||
      "$3" != /packs/* || "$4" != /uploads/* ]]; then
  echo "Usage: bash $0 http[s]://127.0.0.1:PORT report-only|enforce /packs/... /uploads/..." >&2
  exit 2
fi
base=$1
mode=$2
policy=content-security-policy-report-only
other=content-security-policy
if [[ $mode == enforce ]]; then policy=content-security-policy; other=content-security-policy-report-only; fi
headers=$(mktemp)
trap 'rm -f "$headers"' EXIT

# Only the local fixture may use a self-signed certificate.
check() {
  local path=$1 expected=$2 status
  status=$(curl -ksS --max-time 15 -o /dev/null -D "$headers" -w '%{http_code}' "$base$path")
  [[ $status == "$expected" ]] || { echo "$path returned $status (expected $expected)" >&2; return 1; }
  awk -v csp="$policy" -v other="$other" -v tls="${base%%:*}" '
    { sub(/\r$/, ""); key = tolower($1); sub(/:$/, "", key); count[key]++; value[key] = $2 }
    END {
      ok = count["x-content-type-options"] == 1 && value["x-content-type-options"] == "nosniff" &&
           count["x-frame-options"] == 1 && value["x-frame-options"] == "SAMEORIGIN" &&
           count["referrer-policy"] == 1 && value["referrer-policy"] == "strict-origin" &&
           count[csp] == 1 && !count[other] && (tls != "https" || count["strict-transport-security"] == 1)
      exit !ok
    }' "$headers" || { echo "$path has missing, duplicate or conflicting headers" >&2; return 1; }
  grep -i "^$policy:" "$headers" | grep -Fq "frame-ancestors 'self'"
  echo "$mode $status $path"
}
check / 200
check /api/machines 200
check /api/members/current 401
check "$3" 200
grep -iq '^Cache-Control: public' "$headers"
check "$4" 200
check /packs/cfg01-missing.js 404
check /500.html 200
