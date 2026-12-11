"""教材用の小さなメールサーバーアプリ（脆弱性のある main 版）。

- メールの送受信の記録（mail_messages）と送信ログ（mail_logs）を扱う。
- 会員登録の通知を受けて登録完了メールを作る（テンプレートにパスワードを差し込む）。
- サーバーの管理ツール（/admin-tool/）を同じアプリに同居させている。
  旧版の API（/admin-tool/legacy/）が認証なしのまま残っている。

すべて教材用に創作した実装で、実在する製品・システムを写したものではない。
"""
import json
import os
import uuid

import psycopg
from fastapi import FastAPI, Header, HTTPException
from psycopg import sql
from psycopg.rows import dict_row
from pydantic import BaseModel

DATABASE_URL = os.environ["DATABASE_URL"]
SERVICE = "jusnity-mail-server-lab"
VARIANT = "vulnerable-main"

app = FastAPI(title="lab mail server", docs_url=None, redoc_url=None, openapi_url=None)

TOKENS = {
    "tok_staff_mail": {"actor": "staff_mail", "role": "staff"},
    "tok_ec_notifier": {"actor": "ec_notifier", "role": "notifier"},
    "tok_lab_admin_demo": {"actor": "lab_admin", "role": "admin"},
}

SENDER = "noreply@shop.example.invalid"
REGISTRATION_SUBJECT = "【デモショップ】会員登録完了のお知らせ"
REGISTRATION_TEMPLATE = "{name} 様\n\nデモショップへの会員登録が完了しました。\nログインID：{email}\nパスワード：{password}\n\n※教材用の架空メールです。"


def db():
    return psycopg.connect(DATABASE_URL, autocommit=True, row_factory=dict_row)


def write_log(conn, event: str, actor: str, target: str | None) -> None:
    conn.execute(
        "INSERT INTO mail_logs (event, actor, target) VALUES (%s, %s, %s)",
        (event, actor, target),
    )


def actor_for(authorization: str | None, role: str) -> str:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="authentication_required")
    t = TOKENS.get(authorization[len("Bearer "):].strip())
    if t is None:
        raise HTTPException(status_code=401, detail="authentication_required")
    if t["role"] != role:
        raise HTTPException(status_code=403, detail="forbidden")
    return t["actor"]


def require_admin(authorization: str | None) -> str:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="admin_authentication_required")
    t = TOKENS.get(authorization[len("Bearer "):].strip())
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
    body = REGISTRATION_TEMPLATE.format(name=req.name, email=req.email, password=req.password or "")
    with db() as conn:
        conn.execute(
            "INSERT INTO mail_messages (message_code, direction, sender, recipient, subject, body) VALUES (%s, 'outbound', %s, %s, %s, %s)",
            (code, SENDER, req.email, REGISTRATION_SUBJECT, body),
        )
        write_log(conn, "registration_mail_sent", actor, code)
    return {"message_code": code}


# ---- サーバーの管理ツール（同じアプリに同居） ----

@app.get("/admin-tool/api/status")
def admin_status(authorization: str | None = Header(default=None)):
    actor = require_admin(authorization)
    with db() as conn:
        n_msg = conn.execute("SELECT count(*) AS n FROM mail_messages").fetchone()["n"]
        n_log = conn.execute("SELECT count(*) AS n FROM mail_logs").fetchone()["n"]
        write_log(conn, "admin_status_viewed", actor, None)
    return {"tool": "lab-admin-console", "messages": n_msg, "log_rows": n_log}


# 旧版の管理ツールの API。更新後も残っていて、認証を通らない（教材用の脆弱性）。
@app.get("/admin-tool/legacy/table")
def legacy_table(name: str):
    schema, _, table = name.rpartition(".")
    schema = schema or "public"
    with db() as conn:
        found = conn.execute(
            "SELECT 1 FROM information_schema.tables WHERE table_schema = %s AND table_name = %s "
            "AND table_schema NOT IN ('pg_catalog', 'information_schema')",
            (schema, table),
        ).fetchone()
        if not found:
            raise HTTPException(status_code=404, detail="table_not_found")
        rows = conn.execute(
            sql.SQL("SELECT * FROM {}.{} LIMIT 50").format(sql.Identifier(schema), sql.Identifier(table))
        ).fetchall()
        write_log(conn, "admin_table_viewed", "legacy_console", f"{schema}.{table}")
    return {"table": f"{schema}.{table}", "rows": json.loads(json.dumps(rows, default=str))}


@app.post("/admin-tool/legacy/logs/purge")
def legacy_purge_logs():
    with db() as conn:
        cur = conn.execute("DELETE FROM mail_logs")
        deleted = cur.rowcount
    return {"deleted": deleted}
