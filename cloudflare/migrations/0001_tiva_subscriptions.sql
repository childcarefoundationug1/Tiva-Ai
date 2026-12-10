PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS tiva_subscriptions (
    subscription_id TEXT PRIMARY KEY,
    firebase_uid TEXT NOT NULL,
    plan_code TEXT NOT NULL
        CHECK (plan_code IN ('pro_monthly', 'pro_annual')),
    status TEXT NOT NULL
        CHECK (status IN ('pending', 'active', 'expired', 'cancelled')),
    amount_ugx INTEGER NOT NULL
        CHECK (amount_ugx BETWEEN 500 AND 5000000),
    currency TEXT NOT NULL DEFAULT 'UGX'
        CHECK (currency = 'UGX'),
    period_start TEXT,
    period_end TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_tiva_subscriptions_user
ON tiva_subscriptions(firebase_uid, status, period_end);

CREATE UNIQUE INDEX IF NOT EXISTS idx_tiva_one_active_subscription
ON tiva_subscriptions(firebase_uid)
WHERE status = 'active';

CREATE TABLE IF NOT EXISTS tiva_subscription_payments (
    payment_id TEXT PRIMARY KEY,
    firebase_uid TEXT NOT NULL,
    client_request_id TEXT NOT NULL,
    subscription_id TEXT,
    plan_code TEXT NOT NULL
        CHECK (plan_code IN ('pro_monthly', 'pro_annual')),
    amount_ugx INTEGER NOT NULL
        CHECK (amount_ugx BETWEEN 500 AND 5000000),
    currency TEXT NOT NULL DEFAULT 'UGX'
        CHECK (currency = 'UGX'),
    phone_number TEXT NOT NULL,
    provider TEXT NOT NULL
        CHECK (provider IN ('MTN', 'AIRTEL')),
    api_ref TEXT NOT NULL UNIQUE,
    invoice_id TEXT UNIQUE,
    provider_reference TEXT,
    state TEXT NOT NULL
        CHECK (state IN (
            'CREATED', 'PENDING', 'PROCESSING',
            'RETRY', 'PARTIAL', 'COMPLETE', 'FAILED', 'CANCELED'
        )),
    verified_at TEXT,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    FOREIGN KEY (subscription_id)
        REFERENCES tiva_subscriptions(subscription_id)
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_tiva_payment_request
ON tiva_subscription_payments(firebase_uid, client_request_id);

CREATE UNIQUE INDEX IF NOT EXISTS idx_tiva_one_unresolved_payment_per_user
ON tiva_subscription_payments(firebase_uid)
WHERE state NOT IN ('COMPLETE', 'FAILED', 'CANCELED')
   OR verified_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_tiva_payments_user
ON tiva_subscription_payments(firebase_uid, created_at DESC);

CREATE TABLE IF NOT EXISTS tiva_payment_webhook_events (
    invoice_id TEXT NOT NULL,
    state TEXT NOT NULL,
    verified_state TEXT,
    received_at TEXT NOT NULL,
    processed_at TEXT,
    result TEXT NOT NULL DEFAULT 'received',
    PRIMARY KEY (invoice_id, state)
);
