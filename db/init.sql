-- 教材用のメールサーバーの DB（脆弱性のある main 版）。データはすべて架空。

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

-- 送信ログ。アプリの接続ロールが所有者なので、アプリや管理ツールから消せる。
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
 E'山田 太郎 様\n\nデモショップへの会員登録が完了しました。\nログインID：taro.yamada@example.invalid\nパスワード：Pw-Sample-0001\n\n※教材用の架空メールです。',
 '2026-04-03 10:15:00+09'),
('MSG-0002', 'inbound', 'hanako.sato@example.invalid', 'sales@shop.example.invalid',
 'お見積りのお願い',
 E'サンプル物流株式会社の佐藤 花子です。\n東京都サンプル区1-2-3／090-0000-0012\n部品の見積もりをお願いします。',
 '2026-04-10 14:02:00+09'),
('MSG-0003', 'outbound', 'noreply@shop.example.invalid', 'ichiro.suzuki@example.invalid',
 '【デモショップ】会員登録完了のお知らせ',
 E'鈴木 一郎 様\n\nデモショップへの会員登録が完了しました。\nログインID：ichiro.suzuki@example.invalid\nパスワード：Pw-Sample-0003\n\n※教材用の架空メールです。',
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

-- BEGIN old_shop（過去に運用していた EC の DB。サービスを移したあとも同じサーバーに残っている）
CREATE SCHEMA old_shop;

CREATE TABLE old_shop.customers (
    customer_code text PRIMARY KEY,
    company_name  text,
    full_name     text NOT NULL,
    address       text,
    phone         text,
    email         text,
    registered_on date
);

CREATE TABLE old_shop.orders (
    order_code    text PRIMARY KEY,
    customer_code text NOT NULL REFERENCES old_shop.customers (customer_code),
    item_name     text NOT NULL,
    amount_yen    integer NOT NULL,
    ordered_on    date NOT NULL
);

INSERT INTO old_shop.customers VALUES
('OLD-C-2009-001', 'サンプル商事株式会社', '山田 太郎', '東京都サンプル区2-1-1', '090-0000-0031', 'taro.yamada.old@example.invalid', '2009-04-01'),
('OLD-C-2012-002', 'サンプル運輸株式会社', '佐藤 花子', '東京都サンプル区2-2-2', '090-0000-0032', 'hanako.sato.old@example.invalid', '2012-07-15'),
('OLD-C-2015-003', NULL, '鈴木 一郎', '東京都サンプル区2-3-3', '090-0000-0033', 'ichiro.suzuki.old@example.invalid', '2015-11-20');

INSERT INTO old_shop.orders VALUES
('OLD-O-2012-0001', 'OLD-C-2009-001', 'デモ部品A', 12800, '2012-03-02'),
('OLD-O-2014-0002', 'OLD-C-2012-002', 'デモ部品B', 5400, '2014-09-18'),
('OLD-O-2016-0003', 'OLD-C-2015-003', 'デモ部品C', 23100, '2016-05-30');
-- END old_shop

-- アプリの接続ロールにすべての表とスキーマを持たせている（ログも旧 EC の DB も読める・消せる）。
ALTER TABLE mail_messages OWNER TO lab_mail_app;
ALTER TABLE mail_logs OWNER TO lab_mail_app;
ALTER SCHEMA old_shop OWNER TO lab_mail_app;
ALTER TABLE old_shop.customers OWNER TO lab_mail_app;
ALTER TABLE old_shop.orders OWNER TO lab_mail_app;
