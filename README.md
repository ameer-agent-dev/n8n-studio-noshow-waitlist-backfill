# Appointment Studio (Non-HIPAA) No-Show Prevention & Waitlist Backfill Loop (n8n + Postgres)

Automates appointment reminders, two-step cancellation confirmation, and race-free Top-3 waitlist backfilling for a non-HIPAA 2-practitioner studio (Pilates, salon, or massage; 80–110 bookings/week) using Google Calendar, WhatsApp Business Cloud, Slack, Gmail, Google Sheets, and PostgreSQL. Keeps AI limited to classifying stripped free-text replies while deterministic JavaScript and Postgres enforce DST quiet hours (`08:00–20:00`), `STOP` opt-outs, the 24.0-hour cancellation cutoff, FreeBusy re-checks, and atomic `WHERE claimed_by IS NULL` waitlist locks.

> **Scope note:** Strictly designed for **non-HIPAA** personal-service studios (Pilates, hair/nail salons, massage). Do not deploy this pipeline for medical, dental, or clinical practices handling Protected Health Information (PHI).

## The Problem This Solves

A busy 2-practitioner studio running 80 to 110 appointments a week typically loses $28,500 to $65,000 a year in gross revenue to no-shows and late cancellations, while the front desk spends 5 to 7 hours a week texting reminders, chasing vague replies, and manually messaging waitlist clients whenever a slot opens up.

Off-the-shelf booking SaaS tools ($250–$500/month) send one-way reminders but break down on real client conversations:
- **Accidental slot releases:** A client texts *"might need to cancel tomorrow"* and a naive bot immediately deletes their appointment.
- **Waitlist double-booking races:** A receptionist texts five waitlist clients about a freed 2 PM slot, two reply *"I'll take it"* within 30 seconds, and both get promised the room.
- **After-hours spam and ignored opt-outs:** Reminders fire at 10:30 PM during daylight-saving shifts, or keep messaging a client who already texted `STOP`.
- **Mismatched backfills:** A 90-minute deep-tissue client gets offered a freed 45-minute slot with the wrong practitioner.

This suite recovers $8,500 to $22,000/year in lost capacity by enforcing deterministic studio rules in PostgreSQL while letting clients reply naturally over WhatsApp.

## System Architecture

![Studio No-Show Prevention and Waitlist Backfill Architecture Overview](assets/01-architecture-overview.png)

| Workflow | Role | Trigger / Invocation |
|---|---|---|
| `MW00` — `MW00-studio-noshow-orchestrator.json` | Runs the 15-minute reminder sweep, 02:00 nightly 14-day log purge, raw-body HMAC-verified inbound reply webhook, and front-desk Slack action webhook (both responding `200 OK` immediately). | 15m Schedule + 02:00 Nightly Schedule + 2 Webhooks (`POST /webhook/studio-inbound-reply`, `POST /webhook/studio-slack-action`) |
| `SW01` — `SW01-reminder-scheduler-quiet-hours-opt-out-gate.json` | Fetches 49-hour Google Calendar bookings, loads `appointments_state`, `outbound_queue`, `patient_cooldowns`, and `sms_opt_outs`, consolidates back-to-back sessions, enforces DST `08:00–20:00` quiet hours, sends Meta Utility Templates with Gmail + Slack fallback, and updates Sheets (`PUT values.update`). | Sub-workflow (`MW00`) |
| `SW02` — `SW02-inbound-reply-dedupe-ai-intent-classifier.json` | Normalizes E.164 phones, scrubs PII, deduplicates `message_id` in Postgres, upserts `sms_opt_outs`, bypasses the LLM completely for deterministic keywords (`STOP`, `Confirm Cancel`, `CLAIM`, `CONFIRM`), and classifies only stripped free-text replies (`temp: 0`, 10s timeout). | Sub-workflow (`MW00`) |
| `SW03` — `SW03-deterministic-policy-waitlist-backfill-engine.json` | Enforces the 24.0-hour cancellation cutoff, sends the two-step `"Confirm Cancel"` prompt before releasing any slot, verifies Google Calendar FreeBusy, ranks Top-3 waitlist candidates matching `(practitioner_id, service_type, duration_mins <= freed_slot_mins)`, and resolves claims with an atomic `WHERE claimed_by IS NULL` lock plus winner and runner-up notices. | Sub-workflow (`MW00` & `SW04`) |
| `SW04` — `SW04-front-desk-escalation-approval-handler.json` | Opens `escalation_tickets` with a 24-hour `manual_pause_until` freeze on auto-reminders, posts Slack Block Kit cards with a 30-minute Gmail fallback, atomically locks resolutions (`OPEN -> RESOLVED`), and hands off approved slot releases to `SW03`. | Sub-workflow (`MW00`) |
| `SW05` — `SW05-global-error-handler-silent-watchdog.json` | Captures errors with PII scrubbing and 60-minute SHA-256 cooldown, plus a 30-minute daytime (`08:00–20:00`) watchdog that stays silent when healthy and alerts if the 15-minute sweep heartbeat goes quiet for >35 minutes. | Error Trigger + 30m Daytime Schedule |

## Where AI Stops & Deterministic Code Takes Over

| LLM Responsibility (`SW02` Free-Text Branch Only) | Deterministic Code + PostgreSQL (`SW01`, `SW02`, `SW03`, `SW04`, `MW00`) |
|---|---|
| Classifying stripped free-text replies into 6 fixed intents (`confirm`, `reschedule_request`, `cancel_intent`, `running_late`, `service_question`, `ambiguous`) | Bypassing the LLM entirely for `STOP`, `Confirm Cancel`, `CLAIM`, and `CONFIRM` |
| Drafting a warm, brief reply suggestion (`temp: 0`, 10s timeout; falls back to `ambiguous` on error) | Enforcing DST-aware `08:00–20:00` quiet hours, `outbound_queue` deferral, back-to-back consolidation, and `sms_opt_outs` |
| — | Requiring explicit two-step `"Confirm Cancel"` text before releasing any `>= 24.0h` booking, and escalating `< 24.0h` cancellations to front desk |
| — | Filtering waitlist candidates by `(practitioner_id, service_type, duration_mins <= freed_slot_mins)` and re-checking Google Calendar FreeBusy |
| — | Acquiring atomic `WHERE claimed_by IS NULL` claim locks, booking the winner on Calendar, sending runner-up notices, and purging >14-day message logs nightly |

## Walkthrough With Workflow Overviews

### 1. Inbound Reply Dedupe, Opt-Out & Deterministic Keyword Bypass (`SW02`)

![Inbound Reply Dedupe and AI Intent Classifier](assets/02-stage-intake-guardrail.png)

Before any LLM is called, `SW02` normalizes the sender phone to E.164, scrubs PII, inserts `message_id` into `inbound_messages` (`ON CONFLICT DO NOTHING`), and checks for exact compliance or confirmation tokens. A `STOP` message immediately writes `sms_opt_outs` and exits without touching OpenAI; `Confirm Cancel` and `CLAIM` also bypass the model completely.

### 2. Deterministic 24.0h Cutoff, Two-Step Cancel & Atomic Claim Lock (`SW03`)

![Deterministic Policy and Waitlist Backfill Engine](assets/03-stage-deterministic-engine.png)

When a client sends an initial `cancel_intent` 30 hours before their session, `SW03` does **not** release the calendar slot—it replies asking for the exact phrase `Confirm Cancel`. Only after that second confirmation (and a live Google Calendar FreeBusy check) does `SW03` open a waitlist offer and ping the Top-3 matching clients via Meta Utility Template. When replies come back, `UPDATE waitlist_offers SET claimed_by = $2, status = 'CLAIMED' WHERE offer_id = $1 AND claimed_by IS NULL RETURNING *` ensures exactly one client wins the slot while everyone else gets a polite runner-up notice.

### 3. Front-Desk Escalation & 24-Hour Manual Pause (`SW04`)

![Front-Desk Escalation and Approval Handler](assets/04-stage-hitl-approval.png)

Late cancellations (`< 24.0h`), reschedule requests, running-late messages, and ambiguous texts route to `SW04`. It opens an escalation ticket, sets a 24-hour `manual_pause_until` so automated reminders never talk over the front desk, posts an interactive Slack card (with email fallback), and hands off to `SW03` only if staff click Release to Waitlist.

## Setup & Safe Testing (Mock Data First)

1. **Apply the PostgreSQL schema:**
   ```bash
   psql "$DATABASE_URL" -f sql/schema.sql
   ```
   Creates `appointments_state`, `inbound_messages`, `outbound_queue`, `waitlist_offers`, `patient_cooldowns`, `sms_opt_outs`, `escalation_tickets`, and `workflow_heartbeats`.
2. **Import sub-workflows first, then `MW00`:**
   Import `workflows/SW01-*.json` through `workflows/SW05-*.json`, note their workflow IDs, then import `workflows/MW00-*.json`.
3. **Wire workflow IDs and Error Workflow:**
   Replace all `REPLACE_WITH_S4_SW0X_WORKFLOW_ID` placeholders in `MW00` and `SW04` (which calls `SW03`), and attach `S4-SW05` as Error Workflow for `MW00` and `SW01`–`SW04`.
4. **Bind credentials:**
   Connect PostgreSQL, Google Calendar OAuth2 (use a dedicated studio calendar email ID, not `"primary"`), WhatsApp Business Cloud, Slack API, Gmail OAuth2, OpenAI API, and SMTP credentials. Leave `MW00` and `SW01`–`SW04` **inactive**.
5. **Run safe mock-data dry runs:**
   - **Initial `cancel_intent` 30h out:** Should send the two-step `"Confirm Cancel"` prompt and must **not** release the calendar slot yet.
   - **Late cancel (`< 24.0h`):** Must escalate to `SW04` and apply the 24-hour manual pause.
   - **`"STOP"` inbound message:** Must bypass the LLM completely and upsert `sms_opt_outs`.

## Notes

- Built for n8n (`executionOrder: "v1"`) and PostgreSQL 14+.
- Strictly for non-HIPAA personal-service studios; no medical/PHI fields or retention policies are included.
- MIT License.
