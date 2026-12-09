-- Suite 4: Appointment Studio (Non-HIPAA) No-Show Prevention & Waitlist Backfill Loop
-- PostgreSQL DDL Schema (strictly non-HIPAA: Pilates/salon/massage studio only — zero medical/dental PHI)

CREATE TABLE IF NOT EXISTS appointments_state (
    appointment_id      TEXT PRIMARY KEY,
    calendar_event_id   TEXT NOT NULL UNIQUE,
    practitioner_id     TEXT NOT NULL,
    service_type        TEXT NOT NULL,
    duration_mins       INTEGER NOT NULL,
    client_name         TEXT NOT NULL,
    phone_e164          TEXT NOT NULL,
    start_at            TIMESTAMPTZ NOT NULL,
    end_at              TIMESTAMPTZ NOT NULL,
    status              TEXT NOT NULL DEFAULT 'BOOKED',
    reminder_48h_sent   BOOLEAN NOT NULL DEFAULT FALSE,
    reminder_24h_sent   BOOLEAN NOT NULL DEFAULT FALSE,
    cancel_confirm_sent BOOLEAN NOT NULL DEFAULT FALSE,
    manual_pause_until  TIMESTAMPTZ,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_appts_phone_start ON appointments_state (phone_e164, start_at);

CREATE TABLE IF NOT EXISTS inbound_messages (
    message_id          TEXT PRIMARY KEY,
    phone_hash          TEXT NOT NULL,
    channel             TEXT NOT NULL DEFAULT 'whatsapp',
    intent              TEXT,
    received_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS outbound_queue (
    id                  BIGSERIAL PRIMARY KEY,
    appointment_id      TEXT REFERENCES appointments_state(appointment_id),
    phone_e164          TEXT NOT NULL,
    template_name       TEXT NOT NULL,
    payload_json        JSONB NOT NULL,
    deferred_until      TIMESTAMPTZ NOT NULL,
    status              TEXT NOT NULL DEFAULT 'QUEUED',
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    sent_at             TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_outbound_due ON outbound_queue (deferred_until) WHERE status = 'QUEUED';

CREATE TABLE IF NOT EXISTS waitlist_offers (
    offer_id            TEXT PRIMARY KEY,
    slot_id             TEXT NOT NULL,
    practitioner_id     TEXT NOT NULL,
    service_type        TEXT NOT NULL,
    freed_slot_mins     INTEGER NOT NULL,
    slot_start_at       TIMESTAMPTZ NOT NULL,
    status              TEXT NOT NULL DEFAULT 'OPEN',
    claimed_by          TEXT,
    offered_phones_json JSONB NOT NULL DEFAULT '[]'::jsonb,
    expires_at          TIMESTAMPTZ NOT NULL,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_waitlist_open_slot ON waitlist_offers (slot_id, status);

CREATE TABLE IF NOT EXISTS patient_cooldowns (
    phone_e164          TEXT PRIMARY KEY,
    last_waitlist_ping  TIMESTAMPTZ,
    last_reminder_at    TIMESTAMPTZ,
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS sms_opt_outs (
    phone_e164          TEXT PRIMARY KEY,
    source_message_id   TEXT,
    opted_out_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS escalation_tickets (
    ticket_id           TEXT PRIMARY KEY,
    appointment_id      TEXT,
    phone_e164          TEXT NOT NULL,
    reason              TEXT NOT NULL,
    summary_text        TEXT NOT NULL,
    status              TEXT NOT NULL DEFAULT 'OPEN',
    slack_channel       TEXT,
    slack_ts            TEXT,
    resolved_by         TEXT,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS workflow_heartbeats (
    service_name        TEXT PRIMARY KEY,
    last_ok_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    status              TEXT NOT NULL DEFAULT 'OK',
    details_json        JSONB NOT NULL DEFAULT '{}'::jsonb
);
