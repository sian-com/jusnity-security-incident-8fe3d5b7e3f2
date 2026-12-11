"""教材用の小さなメールサーバーアプリ（多層修正済みの solution 版）。

- メールの送受信の記録（mail_messages）と送信ログ（mail_logs）を扱う。
  送信ログは追記だけ（接続ロールに DELETE・UPDATE・TRUNCATE が無い。db/init.sql）。
- 会員登録の通知を受けて登録完了メールを作る。パスワードは受け取っても使わず、保存しない。
- サーバーの管理ツール（/admin-tool/）は管理者トークンを必ず確かめる。
  旧版の API（/admin-tool/legacy/）は取り除いた。外向きの入口からは届かない（gateway/nginx.conf）。

すべて教材用に創作した実装で、実在する製品・システムを写したものではない。
"""
import hmac
import os
import uuid

import psycopg
from fastapi import FastAPI, Header, HTTPException
from psycopg.rows import dict_row
from pydantic import BaseModel

DATABASE_URL = os.environ["DATABASE_URL"]
SERVICE = "jusnity-mail-server-lab"
VARIANT = "hardened-solution"

app = FastAPI(title="lab mail server", docs_url=None, redoc_url=None, openapi_url=None)

TOKENS = {
    "tok_staff_mail": {"actor": "staff_mail", "role": "staff"},
    "tok_ec_notifier": {"actor": "ec_notifier", "role": "notifier"},
    "tok_lab_admin_demo": {"actor": "lab_admin", "role": "admin"},
}

SENDER = "noreply@shop.example.invalid"
REGISTRATION_SUBJECT = "【デモショップ】会員登録完了のお知らせ"
# 認証情報をメールに書かない。パスワードは会員が登録時に決めたものを使ってもらう。
REGISTRATION_TEMPLATE = "{name} 様\n\nデモショップへの会員登録が完了しました。\nログインID：{email}\nパスワードは登録時に設定したものです（このメールには記載しません）。\n\n※教材用の架空メールです。"


def db():
    return psycopg.connect(DATABASE_URL, autocommit=True, row_factory=dict_row)


def write_log(conn, event: str, actor: str, target: str | None) -> None:
    conn.execute(
        "INSERT INTO mail_logs (event, actor, target) VALUES (%s, %s, %s)",
        (event, actor, target),
    )


def lookup_token(raw: str) -> dict | None:
    matched = None
    for candidate, info in TOKENS.items():
        if hmac.compare_digest(raw, candidate):
            matched = info
    return matched


def actor_for(authorization: str | None, role: str) -> str:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="authentication_required")
    t = lookup_token(authorization[len("Bearer "):].strip())
    if t is None:
        raise HTTPException(status_code=401, detail="authentication_required")
    if t["role"] != role:
        raise HTTPException(status_code=403, detail="forbidden")
    return t["actor"]


def require_admin(authorization: str | None) -> str:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="admin_authentication_required")
    t = lookup_token(authorization[len("Bearer "):].strip())
    if t is None:
        raise HTTPException(status_code=401, detail="admin_authentication_required")
    if t["role"] != "admin":
        raise HTTPException(status_code=403, detail="admin_forbidden")
    return t["actor"]


class SendRequest(BaseModel):
    to: str
    subject: str
    body: str


class RegistrationNotice(BaseModel):
    email: str
    name: str
    password: str | None = None


@app.get("/ready")
def ready():
    with db() as conn:
        n = conn.execute("SELECT count(*) AS n FROM mail_messages").fetchone()["n"]
    return {"service": SERVICE, "variant": VARIANT, "messages_seeded": n}


@app.get("/api/mail/inbox")
def inbox(authorization: str | None = Header(default=None)):
    actor = actor_for(authorization, "staff")
    with db() as conn:
        rows = conn.execute(
            "SELECT message_code, direction, sender, recipient, subject FROM mail_messages ORDER BY message_id"
        ).fetchall()
        write_log(conn, "inbox_listed", actor, None)
    return {"count": len(rows), "items": rows}


@app.post("/api/mail/send")
def send_mail(req: SendRequest, authorization: str | None = Header(default=None)):
    actor = actor_for(authorization, "staff")
    code = "MSG-" + uuid.uuid4().hex[:10].upper()
    with db() as conn:
        conn.execute(
            "INSERT INTO mail_messages (message_code, direction, sender, recipient, subject, body) VALUES (%s, 'outbound', %s, %s, %s, %s)",
            (code, SENDER, req.to, req.subject, req.body),
        )
        write_log(conn, "mail_sent", actor, code)
    return {"message_code": code}


@app.post("/api/notify/member-registered")
def member_registered(req: RegistrationNotice, authorization: str | None = Header(default=None)):
    actor = actor_for(authorization, "notifier")
    code = "MSG-" + uuid.uuid4().hex[:10].upper()
    # req.password は受け取っても使わない（本文にもログにも残さない）。
    body = REGISTRATION_TEMPLATE.format(name=req.name, email=req.email)
    with db() as conn:
        conn.execute(
            "INSERT INTO mail_messages (message_code, direction, sender, recipient, subject, body) VALUES (%s, 'outbound', %s, %s, %s, %s)",
            (code, SENDER, req.email, REGISTRATION_SUBJECT, body),
        )
        write_log(conn, "registration_mail_sent", actor, code)
    return {"message_code": code}


# ---- サーバーの管理ツール（同じアプリに同居。外向きの入口からは届かない） ----

@app.get("/admin-tool/api/status")
def admin_status(authorization: str | None = Header(default=None)):
    actor = require_admin(authorization)
    with db() as conn:
        n_msg = conn.execute("SELECT count(*) AS n FROM mail_messages").fetchone()["n"]
        n_log = conn.execute("SELECT count(*) AS n FROM mail_logs").fetchone()["n"]
        write_log(conn, "admin_status_viewed", actor, None)
    return {"tool": "lab-admin-console", "messages": n_msg, "log_rows": n_log}
