#!/usr/bin/env bash
# Controlled Phase A / B / C experiment for the mandatory X-Forwarded-For
# trap question (md05_ss11_bai_02). Restores the final header configuration
# via an EXIT trap even if any step fails.
set -euo pipefail

PROJECT="rikkei-ss11-bai02"
PORT="${PROXY_HOST_PORT:-18081}"
BASE_URL="http://127.0.0.1:${PORT}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_CONF="$ROOT_DIR/nginx/default.conf"
CONF_IN_CONTAINER=/etc/nginx/conf.d/default.conf
BACKUP="$(mktemp /tmp/ss11b02-default-conf.XXXXXX)"

if [[ -z "${DOCKER_HOST:-}" && -S "/run/user/$(id -u)/docker.sock" ]]; then
  export DOCKER_HOST="unix:///run/user/$(id -u)/docker.sock"
fi
dc() { docker compose -p "$PROJECT" "$@"; }

# In-place rewrite of the bind-mounted file (keeps the same inode so the
# read-only bind mount inside the running container sees the change).
write_in_place() {
  python3 - "$HOST_CONF" "$1" <<'PY'
import sys
path, content = sys.argv[1], sys.argv[2]
with open(path, 'r+', encoding='utf-8') as f:
    f.seek(0)
    f.write(content)
    f.truncate()
PY
}

restore() {
  echo
  echo "=== PHASE C: restoring final configuration ==="
  write_in_place "$(cat "$BACKUP")"
  rm -f "$BACKUP"
  dc exec -T nginx nginx -t
  dc exec -T nginx nginx -s reload
  sleep 1 # allow the reloaded worker to replace the previous worker
  echo "--- Effective /api/ location after restore ---"
  dc exec -T nginx sed -n '/location \/api\//,/^    }/p' "$CONF_IN_CONTAINER"
  echo "--- Phase C response (X-Forwarded-For restored) ---"
  phase_c="$(curl -sS -H 'Host: ecommerce.test' "$BASE_URL/api/request-info")"
  echo "$phase_c"
  python3 - "$phase_c" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d['headers']['x-forwarded-for'] == d['headers']['x-real-ip'], 'X-Forwarded-For should be restored'
assert d['peerAddress'] == '127.0.0.1', 'immediate peer should remain 127.0.0.1'
PY
  echo "--- Phase C Nginx access log ---"
  dc logs --tail=1 nginx
}

cp "$HOST_CONF" "$BACKUP"
trap restore EXIT

echo "=== PHASE A: final configuration (X-Forwarded-For enabled) ==="
dc exec -T nginx nginx -t
echo "--- Effective /api/ location ---"
dc exec -T nginx sed -n '/location \/api\//,/^    }/p' "$CONF_IN_CONTAINER"
echo "--- Phase A response ---"
curl -sS -H 'Host: ecommerce.test' "$BASE_URL/api/request-info"
echo "--- Phase A Nginx access log (address observed by Nginx) ---"
dc logs --tail=1 nginx

echo
echo "=== PHASE B: X-Forwarded-For directive removed from /api/ location only ==="
python3 - "$HOST_CONF" <<'PY'
import sys
path = sys.argv[1]
with open(path, 'r+', encoding='utf-8') as f:
    text = f.read()
    in_api = False
    lines = []
    for line in text.splitlines(keepends=True):
        if 'location /api/' in line:
            in_api = True
        elif in_api and line.startswith('    }'):
            in_api = False
        if in_api and 'proxy_set_header X-Forwarded-For' in line:
            continue
        lines.append(line)
    f.seek(0)
    f.write(''.join(lines))
    f.truncate()
PY
echo "--- Effective /api/ location in container ---"
dc exec -T nginx sed -n '/location \/api\//,/^    }/p' "$CONF_IN_CONTAINER"
echo "--- Validation and reload (assignment-specific Nginx only) ---"
dc exec -T nginx nginx -t
dc exec -T nginx nginx -s reload
sleep 1 # allow the reloaded worker to replace the previous worker
echo "--- Phase B response (no client-supplied X-Forwarded-For) ---"
phase_b="$(curl -sS -H 'Host: ecommerce.test' "$BASE_URL/api/request-info")"
echo "$phase_b"
python3 - "$phase_b" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d['headers']['x-forwarded-for'] is None, 'X-Forwarded-For should be absent in Phase B'
assert d['peerAddress'] == '127.0.0.1', 'immediate peer should remain 127.0.0.1'
assert d['headers']['x-real-ip'], 'X-Real-IP should still be present'
PY
echo "--- Phase B Nginx access log ---"
dc logs --tail=1 nginx

echo
