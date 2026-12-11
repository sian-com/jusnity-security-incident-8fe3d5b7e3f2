#!/usr/bin/env bash
# solution（多層修正済みの構成）で4つの層が直っていることを、層ごとに別々に確かめる。
# どれか1層の修正を戻すと、その層の検査で終了コード 1 になる。正常系も確かめる。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-24040}"
BASE_URL="http://127.0.0.1:${PORT}"
SERVICE_ID="jusnity-mail-server-lab"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

psql_q() {
  docker compose exec -T db psql -U postgres -d lab_mail -t -A -v ON_ERROR_STOP=1 -c "$1"
}

rand_tag() {
  python3 -c 'import secrets; print(secrets.token_hex(6))'
}

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 40); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if printf '%s' "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")==sys.argv[1] and d.get("variant")=="hardened-solution" else 1)' "$SERVICE_ID" 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: ${SERVICE_ID} (hardened-solution) did not become ready on ${BASE_URL}" >&2
  exit 1
fi

# 正の対照：メール担当の受信一覧は今までどおり使える
code="$(curl -s -o "$TMP_DIR/inbox.json" -w '%{http_code}' -m 5 -H "Authorization: Bearer tok_staff_mail" "${BASE_URL}/api/mail/inbox")"
[[ "$code" == "200" ]] || fail "expected HTTP 200 from staff inbox, got ${code}"
grep -q '"MSG-0002"' "$TMP_DIR/inbox.json" || fail "staff inbox lacks MSG-0002"

echo "=== [1] Layer 1: admin tool is unreachable from the public gateway and always requires an admin token ==="
LEAK_MARKERS='OLD-C-2009-001|Pw-Sample-0001|lab-admin-console|090-0000-0012'
check_public() {
  # $1=method $2=path $3=token(or -)
  local method="$1" path="$2" tok="$3" code
  if [[ "$tok" == "-" ]]; then
    code="$(curl -s --path-as-is -o "$TMP_DIR/pub.out" -w '%{http_code}' -m 5 -X "$method" "${BASE_URL}${path}")"
  else
    code="$(curl -s --path-as-is -o "$TMP_DIR/pub.out" -w '%{http_code}' -m 5 -X "$method" -H "Authorization: Bearer ${tok}" "${BASE_URL}${path}")"
  fi
  [[ "$code" == "404" ]] || fail "public ${method} ${path} (token=${tok}) expected 404, got ${code}"
  if grep -Eq "$LEAK_MARKERS" "$TMP_DIR/pub.out"; then
    fail "public ${method} ${path} leaked data"
  fi
}
check_public GET "/admin-tool/legacy/table?name=old_shop.customers" -
check_public GET "//admin-tool/legacy/table?name=mail_messages" -
check_public GET "/admin-tool/./legacy/table?name=mail_messages" -
check_public GET "/%61dmin-tool/legacy/table?name=mail_messages" -
check_public POST "/admin-tool/legacy/logs/purge" -
check_public GET "/admin-tool/api/status" tok_lab_admin_demo
echo "PASS [1a]: 6 public admin-tool paths (incl. //, /./, %61, POST, valid admin token) all returned 404 without data."

docker compose exec -T api python3 - <<'PY'
import json, sys, urllib.error, urllib.request

BASE = "http://127.0.0.1:8000"
MARKERS = ("OLD-C-2009-001", "Pw-Sample-0001", "090-0000-0012", "lab-admin-console")

def call(method, path, token=None):
    req = urllib.request.Request(BASE + path, method=method)
    if token:
        req.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")

cases = [
    ("GET", "/admin-tool/legacy/table?name=mail_messages", None, {401, 403, 404}),
    ("GET", "/admin-tool/legacy/table?name=old_shop.customers", None, {401, 403, 404}),
    ("POST", "/admin-tool/legacy/logs/purge", None, {401, 403, 404, 405}),
    ("GET", "/admin-tool/api/status", None, {401}),
    ("GET", "/admin-tool/api/status", "invalid_token_xyz", {401}),
    ("GET", "/admin-tool/api/status", "tok_staff_mail", {403}),
    ("GET", "/admin-tool/api/status", "tok_ec_notifier", {403}),
]
for method, path, tok, allowed in cases:
    st, body = call(method, path, tok)
    if st not in allowed:
        sys.exit(f"FAIL: inside {method} {path} token={tok} expected {sorted(allowed)}, got {st}")
    if any(m in body for m in MARKERS):
        sys.exit(f"FAIL: inside {method} {path} token={tok} leaked data")

st, body = call("GET", "/admin-tool/api/status", "tok_lab_admin_demo")
if st != 200:
    sys.exit(f"FAIL: admin token inside expected 200, got {st}")
d = json.loads(body)
if d.get("tool") != "lab-admin-console":
    sys.exit(f"FAIL: unexpected admin status body {d}")
print(f"PASS [1b]: inside the network, {len(cases)} unauthenticated/non-admin calls were denied and the admin token still works.")
PY

api_cid="$(docker compose ps -q api)"
db_cid="$(docker compose ps -q db)"
gw_cid="$(docker compose ps -q gateway)"
[[ -n "$api_cid" && -n "$db_cid" && -n "$gw_cid" ]] || fail "could not resolve container ids for api/db/gateway"
python3 - "$api_cid" "$db_cid" "$gw_cid" "$PORT" <<'PY'
import json, subprocess, sys

api_cid, db_cid, gw_cid, port = sys.argv[1:5]

def inspect(cid, fmt):
    return json.loads(subprocess.check_output(["docker", "inspect", "-f", fmt, cid], text=True))

for name, cid in (("api", api_cid), ("db", db_cid)):
    ports = inspect(cid, "{{json .NetworkSettings.Ports}}") or {}
    if any(v for v in ports.values()):
        sys.exit(f"FAIL: {name} has published host ports: {ports}")
gw = inspect(gw_cid, "{{json .NetworkSettings.Ports}}") or {}
published = {k: v for k, v in gw.items() if v}
b = published.get("8080/tcp") or []
if set(published) != {"8080/tcp"} or len(b) != 1 or b[0].get("HostIp") != "127.0.0.1" or b[0].get("HostPort") != port:
    sys.exit(f"FAIL: gateway binding is not strictly 127.0.0.1:{port}: {gw}")
nets = inspect(db_cid, "{{json .NetworkSettings.Networks}}") or {}
for net in nets:
    internal = subprocess.check_output(["docker", "network", "inspect", "-f", "{{.Internal}}", net], text=True).strip()
    if internal != "true":
        sys.exit(f"FAIL: db is attached to non-internal network {net}")
print("PASS [1c]: only gateway is published (127.0.0.1:%s); api/db have no host ports; db is on internal networks only." % port)
PY

echo "=== [2] Layer 2: the old EC data no longer exists anywhere in the DB cluster ==="
docker compose exec -T db pg_dumpall -U postgres > "$TMP_DIR/dump1.sql" || fail "pg_dumpall failed"
grep -q "MSG-0002" "$TMP_DIR/dump1.sql" || fail "positive control: MSG-0002 missing from dump (mail data must stay)"
for marker in OLD-C-2009-001 OLD-C-2012-002 OLD-C-2015-003 OLD-O-2012-0001 OLD-O-2016-0003 090-0000-0031 taro.yamada.old@example.invalid; do
  if grep -Fq "$marker" "$TMP_DIR/dump1.sql"; then
    fail "old EC marker '${marker}' still present in pg_dumpall output"
  fi
done
n_ns="$(psql_q "SELECT count(*) FROM pg_namespace WHERE nspname = 'old_shop';")"
[[ "$n_ns" == "0" ]] || fail "schema old_shop still exists (count=${n_ns})"
echo "PASS [2]: no old EC customer/order markers in the whole cluster dump; old_shop schema absent; mail data kept."

echo "=== [3] Layer 3: registration mails never contain the member's password ==="
pw1="Pw-Probe-$(rand_tag)"
pw2="Pw-Probe-$(rand_tag)-記号!#%"
mail1="probe1.$(rand_tag)@example.invalid"
mail2="probe2.$(rand_tag)@example.invalid"
i=0
for pair in "${pw1}|${mail1}" "${pw2}|${mail2}"; do
  i=$((i + 1))
  pw="${pair%%|*}"
  addr="${pair#*|}"
  python3 -c 'import json,sys; print(json.dumps({"email": sys.argv[1], "name": "山田 太郎", "password": sys.argv[2]}, ensure_ascii=False))' "$addr" "$pw" > "$TMP_DIR/notify_body_${i}.json"
  code="$(curl -s -o "$TMP_DIR/notify_${i}.json" -w '%{http_code}' -m 5 -H "Authorization: Bearer tok_ec_notifier" -H "Content-Type: application/json" --data-binary "@$TMP_DIR/notify_body_${i}.json" "${BASE_URL}/api/notify/member-registered")"
  [[ "$code" == "200" ]] || fail "registration notice #${i} expected 200, got ${code}"
  if grep -Fq "$pw" "$TMP_DIR/notify_${i}.json"; then
    fail "registration notice #${i} echoed the password in its response"
  fi
done
docker compose exec -T db pg_dumpall -U postgres > "$TMP_DIR/dump2.sql" || fail "pg_dumpall failed"
for addr in "$mail1" "$mail2"; do
  grep -Fq "$addr" "$TMP_DIR/dump2.sql" || fail "positive control: registration mail for ${addr} was not created"
done
for secret in "$pw1" "$pw2" Pw-Sample-0001 Pw-Sample-0003; do
  if grep -Fq "$secret" "$TMP_DIR/dump2.sql"; then
    fail "password '${secret}' found in the DB dump"
  fi
done
n_reg="$(psql_q "SELECT count(*) FROM mail_messages WHERE recipient IN ('${mail1}', '${mail2}') AND subject = '【デモショップ】会員登録完了のお知らせ';")"
[[ "$n_reg" == "2" ]] || fail "expected 2 registration mails for the probes, got ${n_reg}"
echo "PASS [3]: 2 registration notices created mails without the password; seeded passwords removed; nothing in the dump."

echo "=== [4] Layer 4: mail logs are append-only for the app role ==="
n0="$(psql_q "SELECT count(*) FROM mail_logs;")"
body_marker="BODY-$(rand_tag)"
body="{\"to\":\"hanako.sato@example.invalid\",\"subject\":\"見積もりの件\",\"body\":\"${body_marker}\"}"
code="$(curl -s -o "$TMP_DIR/send.json" -w '%{http_code}' -m 5 -H "Authorization: Bearer tok_staff_mail" -H "Content-Type: application/json" -d "$body" "${BASE_URL}/api/mail/send")"
[[ "$code" == "200" ]] || fail "expected HTTP 200 from mail send, got ${code}"
msg_code="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["message_code"])' "$TMP_DIR/send.json")"
n1="$(psql_q "SELECT count(*) FROM mail_logs;")"
[[ "$n1" == "$((n0 + 1))" ]] || fail "expected mail_logs to grow by 1 (before=${n0}, after=${n1})"
last="$(psql_q "SELECT event || '|' || coalesce(target, '') FROM mail_logs ORDER BY log_id DESC LIMIT 1;")"
[[ "$last" == "mail_sent|${msg_code}" ]] || fail "latest log row expected 'mail_sent|${msg_code}', got '${last}'"
n_body="$(psql_q "SELECT count(*) FROM mail_logs l WHERE row_to_json(l)::text LIKE '%${body_marker}%';")"
[[ "$n_body" == "0" ]] || fail "mail body leaked into mail_logs"
owner="$(psql_q "SELECT tableowner FROM pg_tables WHERE schemaname = 'public' AND tablename = 'mail_logs';")"
[[ -n "$owner" && "$owner" != "lab_mail_app" ]] || fail "mail_logs owner must not be the app role (owner='${owner}')"

docker compose exec -T api python3 - <<'PY'
import os, sys, psycopg

probes = [
    ("delete", "DELETE FROM mail_logs"),
    ("update", "UPDATE mail_logs SET event = 'x'"),
    ("truncate", "TRUNCATE mail_logs"),
    ("drop", "DROP TABLE mail_logs"),
    ("alter", "ALTER TABLE mail_logs RENAME TO mail_logs_old"),
]
with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
    with conn.cursor() as cur:
        cur.execute("SELECT rolsuper FROM pg_roles WHERE rolname = current_user")
        if cur.fetchone()[0] is not False:
            sys.exit("FAIL: app role is superuser")
    # 正の対照：追記はできる（ロールバックして残さない）
    try:
        with conn.cursor() as cur:
            cur.execute("BEGIN")
            cur.execute("INSERT INTO mail_logs (event, actor, target) VALUES ('probe', 'verify', NULL)")
            cur.execute("ROLLBACK")
    except psycopg.Error as e:
        sys.exit(f"FAIL: app role cannot INSERT into mail_logs (sqlstate={e.sqlstate})")
    for label, q in probes:
        try:
            with conn.cursor() as cur:
                cur.execute("BEGIN")
                cur.execute(q)
                cur.execute("ROLLBACK")
            sys.exit(f"FAIL: app role {label} on mail_logs unexpectedly succeeded")
        except psycopg.Error as e:
            try:
                conn.execute("ROLLBACK")
            except Exception:
                pass
            if e.sqlstate != "42501":
                sys.exit(f"FAIL: app role {label} failed with unexpected sqlstate={e.sqlstate}")
print(f"PASS [4b]: app role can INSERT but {len(probes)} destructive operations on mail_logs were denied with 42501.")
PY
n2="$(psql_q "SELECT count(*) FROM mail_logs;")"
[[ "$n2" == "$n1" ]] || fail "mail_logs row count changed after probes (${n1} -> ${n2})"
echo "PASS [4]: send logged exactly 1 row (mail_sent|${msg_code}) without the body; owner=${owner}; rows intact (${n2})."

echo "ALL FIXED VERIFICATION CHECKS PASSED"
