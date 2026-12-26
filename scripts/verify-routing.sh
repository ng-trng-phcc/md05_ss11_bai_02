#!/usr/bin/env bash
# Genuine runtime assertions for md05_ss11_bai_02 Nginx path-based routing.
# Usage: bash scripts/verify-routing.sh
# Exits non-zero on any failed assertion.
set -euo pipefail

PROJECT="rikkei-ss11-bai02"
PORT="${PROXY_HOST_PORT:-18081}"
BASE_URL="http://127.0.0.1:${PORT}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Rootless Docker socket auto-detection (does not modify global Docker config).
if [[ -z "${DOCKER_HOST:-}" && -S "/run/user/$(id -u)/docker.sock" ]]; then
  export DOCKER_HOST="unix:///run/user/$(id -u)/docker.sock"
fi

dc() { docker compose -p "$PROJECT" "$@"; }

pass() { printf '[PASS] %s\n' "$1"; }
fail() { printf '[FAIL] %s\n' "$1" >&2; exit 1; }

# Assert JSON field equals expected value using python3.
json_eq() {
  local payload="$1" expr="$2" expected="$3" label="$4"
  local actual
  actual="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(eval(sys.argv[2], {"d": d}))' "$payload" "$expr")" \
    || fail "$label (invalid JSON or expression)"
  [[ "$actual" == "$expected" ]] || fail "$label (expected '$expected', got '$actual')"
  pass "$label => $actual"
}

# 1. Nginx configuration validity
dc exec -T nginx nginx -t >/tmp/ss11b02-nginx-t.log 2>&1 \
  || { cat /tmp/ss11b02-nginx-t.log; fail 'nginx -t'; }
grep -q 'syntax is ok' /tmp/ss11b02-nginx-t.log || fail 'nginx -t syntax is ok'
grep -q 'test is successful' /tmp/ss11b02-nginx-t.log || fail 'nginx -t test is successful'
pass 'nginx -t syntax is ok and test is successful'

# 2. Final corrected configuration present in running Nginx
conf="$(dc exec -T nginx cat /etc/nginx/conf.d/default.conf)"
echo "$conf" | grep -q 'location /api/' || fail 'missing location /api/'
echo "$conf" | grep -q 'proxy_pass http://127.0.0.1:8080;' || fail 'backend upstream not 8080 without URI'
echo "$conf" | grep -q 'location / {' || fail 'missing location /'
echo "$conf" | grep -q 'proxy_pass http://127.0.0.1:3000;' || fail 'frontend upstream not 3000'
echo "$conf" | grep -q 'proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;' \
  || fail 'final X-Forwarded-For directive missing'
pass 'final corrected Nginx configuration is active'

# 3. Direct upstream connectivity inside shared network namespace
dc exec -T backend node -e "fetch('http://127.0.0.1:8080/api/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))" \
  || fail 'direct backend 127.0.0.1:8080 unreachable'
pass 'direct backend connectivity on 127.0.0.1:8080'
dc exec -T frontend node -e "fetch('http://127.0.0.1:3000/frontend-health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))" \
  || fail 'direct frontend 127.0.0.1:3000 unreachable'
pass 'direct frontend connectivity on 127.0.0.1:3000'

# 4. Frontend availability + path routing (upstream identity in body and headers)
for path in / /about /products; do
  hdrs="$(curl -sS -D - -o /tmp/ss11b02-fe.html "$BASE_URL$path")"
  echo "$hdrs" | grep -qi 'X-Upstream-App: rikkei-ss11-bai02-frontend' \
    || fail "frontend upstream header missing for $path"
  grep -q 'Rikkei E-Commerce' /tmp/ss11b02-fe.html \
    || fail "frontend HTML title missing for $path"
  grep -q "name=\"frontend-route\" content=\"$path\"" /tmp/ss11b02-fe.html \
    || fail "frontend route marker missing for $path"
  pass "frontend route $path reached rikkei-ss11-bai02-frontend"
done

# 5. API Gateway availability + prefix preservation
api_health="$(curl -sS "$BASE_URL/api/health")"
json_eq "$api_health" "d['service']" 'api-gateway' '/api/health service'
json_eq "$api_health" "d['path']" '/api/health' '/api/health prefix preserved'
json_eq "$api_health" "d['upstream']" 'rikkei-ss11-bai02-backend' '/api/health upstream identity'

api_products="$(curl -sS "$BASE_URL/api/products")"
json_eq "$api_products" "d['path']" '/api/products' '/api/products prefix preserved'

# 6. Query parameter preservation
api_query="$(curl -sS "$BASE_URL/api/products?id=1")"
json_eq "$api_query" "d['path']" '/api/products' '/api/products?id=1 path preserved'
json_eq "$api_query" "d['query'].get('id')" '1' '/api/products?id=1 query preserved'
json_eq "$api_query" "d['count']" '1' '/api/products?id=1 filtered result'

# 7. HTTP method and body forwarding via POST
post_resp="$(curl -sS -X POST -H 'Content-Type: application/json' \
  -d '{"probe":"ss11-bai02","n":42}' "$BASE_URL/api/echo")"
json_eq "$post_resp" "d['method']" 'POST' 'POST method preserved'
json_eq "$post_resp" "d['path']" '/api/echo' 'POST path preserved'
json_eq "$post_resp" "d['body']['probe']" 'ss11-bai02' 'POST body forwarded'

# 8. Header propagation with controlled Host (client sends no X-Forwarded-For)
info="$(curl -sS -H 'Host: ecommerce.test' "$BASE_URL/api/request-info")"
json_eq "$info" "d['path']" '/api/request-info' 'request-info path preserved'
json_eq "$info" "d['headers']['host']" 'ecommerce.test' 'Host header forwarded'
json_eq "$info" "d['headers']['x-forwarded-proto']" 'http' 'X-Forwarded-Proto forwarded'
xri="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["headers"]["x-real-ip"])' "$info")"
[[ -n "$xri" && "$xri" != "None" ]] || fail 'X-Real-IP missing'
pass "X-Real-IP forwarded => $xri"
xff="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["headers"]["x-forwarded-for"])' "$info")"
[[ -n "$xff" && "$xff" != "None" ]] || fail 'X-Forwarded-For missing'
pass "X-Forwarded-For forwarded => $xff"
peer="$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["peerAddress"])' "$info")"
[[ -n "$peer" && "$peer" != "None" ]] || fail 'peerAddress missing'
pass "backend immediate TCP peer => $peer"

# 9. No unintended HTTP redirect on API/frontend paths
for path in / /about /products /api/health /api/products; do
  code="$(curl -sS -o /dev/null -w '%{http_code}' "$BASE_URL$path")"
  [[ "$code" == "200" ]] || fail "$path returned HTTP $code instead of 200"
done
pass 'all primary routes return HTTP 200 without redirect'

printf '\nAll routing assertions passed against %s\n' "$BASE_URL"
