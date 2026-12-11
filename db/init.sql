-- 教材用のメールサーバーの DB（多層修正済みの solution 版）。データはすべて架空。
-- 表の所有者は postgres。アプリの接続ロール lab_mail_app には必要な操作だけを渡す。

CREATE ROLE lab_mail_app LOGIN PASSWORD 'lab_mail_app_demo_pass';

CREATE TABLE mail_messages (
    message_id   bigserial PRIMARY KEY,
    message_code text NOT NULL UNIQUE,
    direction    text NOT NULL,
    sender       text NOT NULL,
    recipient    text NOT NULL,
    subject      text NOT NULL,
    body         text NOT NULL,
    sent_at      timestamptz NOT NULL DEFAULT now()
);

-- 送信ログ。アプリの接続ロールには追記（INSERT）と参照だけを渡し、消せないようにする（層4）。
CREATE TABLE mail_logs (
    log_id    bigserial PRIMARY KEY,
    logged_at timestamptz NOT NULL DEFAULT now(),
    event     text NOT NULL,
    actor     text NOT NULL,
    target    text
);

INSERT INTO mail_messages (message_code, direction, sender, recipient, subject, body, sent_at) VALUES
('MSG-0001', 'outbound', 'noreply@shop.example.invalid', 'taro.yamada@example.invalid',
 '【デモショップ】会員登録完了のお知らせ',
 E'山田 太郎 様\n\nデモショップへの会員登録が完了しました。\nログインID：taro.yamada@example.invalid\nパスワードは登録時に設定したものです（このメールには記載しません）。\n\n※教材用の架空メールです。',
 '2026-04-03 10:15:00+09'),
('MSG-0002', 'inbound', 'hanako.sato@example.invalid', 'sales@shop.example.invalid',
 'お見積りのお願い',
 E'サンプル物流株式会社の佐藤 花子です。\n東京都サンプル区1-2-3／090-0000-0012\n部品の見積もりをお願いします。',
 '2026-04-10 14:02:00+09'),
('MSG-0003', 'outbound', 'noreply@shop.example.invalid', 'ichiro.suzuki@example.invalid',
 '【デモショップ】会員登録完了のお知らせ',
 E'鈴木 一郎 様\n\nデモショップへの会員登録が完了しました。\nログインID：ichiro.suzuki@example.invalid\nパスワードは登録時に設定したものです（このメールには記載しません）。\n\n※教材用の架空メールです。',
 '2026-04-21 09:40:00+09'),
('MSG-0004', 'inbound', 'promo@vendor.example.invalid', 'sales@shop.example.invalid',
 '新商品のご案内',
 E'サンプル工業の新商品のご案内です。担当：伊藤 美咲（090-0000-0014）',
 '2026-05-08 11:30:00+09');

INSERT INTO mail_logs (logged_at, event, actor, target) VALUES
('2026-04-03 10:15:00+09', 'registration_mail_sent', 'ec_notifier', 'MSG-0001'),
('2026-04-10 14:02:00+09', 'mail_received', 'mta', 'MSG-0002'),
('2026-04-21 09:40:00+09', 'registration_mail_sent', 'ec_notifier', 'MSG-0003'),
('2026-05-08 11:30:00+09', 'mail_received', 'mta', 'MSG-0004');

-- 過去に運用していた EC の DB（old_shop）は、このサーバーに置かない（層2）。

-- 最小権限（層4）：所有者は postgres のまま。接続ロールは参照と追記だけ。
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO lab_mail_app;
GRANT SELECT, INSERT ON mail_messages TO lab_mail_app;
GRANT USAGE ON SEQUENCE mail_messages_message_id_seq TO lab_mail_app;
GRANT SELECT, INSERT ON mail_logs TO lab_mail_app;
GRANT USAGE ON SEQUENCE mail_logs_log_id_seq TO lab_mail_app;
