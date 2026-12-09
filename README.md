# Appointment Studio No-Show Prevention & Waitlist Backfill (n8n)

Automated reminder scheduling, two-step cancellation handling, and atomic waitlist backfill built for a non-HIPAA 2-practitioner studio (Pilates, salon, or massage; 80–110 bookings/week). Connects Google Calendar, WhatsApp Business Cloud, Gmail, Slack, Google Sheets, OpenAI, and PostgreSQL to recover $8.5k–$22k/year in lost chair capacity and save 5–7 hours/week of front-desk chasing.

> **Scope boundary:** Designed strictly for non-HIPAA appointment studios. Do not use with medical, dental, or protected health information (PHI).

## Operational Problem

No-shows and last-minute cancellations were draining $28.5k–$65k/year in gross studio capacity. Front-desk staff couldn't text waitlisted clients fast enough when a 4:00 PM slot opened, and ad-hoc text blasts created double-bookings when two clients replied `"I'll take it!"` within the same minute. At the same time, automated reminders without quiet-hours rules woke clients at midnight, and single-step cancel bots accidentally released appointments when clients asked ambiguous rescheduling questions.

## Orchestration Map

![Studio Appointment and Waitlist Orchestrator](assets/01-orchestrator-overview.png)

| Workflow File | Display Name | Responsibility |
|---|---|---|
| `workflows/00-studio-orchestrator.json` | Studio Appointment & Waitlist Orchestrator | Runs 15-min reminder sweeps, 2:00 AM 14-day log purge, and signed inbound reply + Slack webhooks; updates `studio_reminder_sweep` heartbeat |
| `workflows/01-reminder-scheduler-quiet-hours.json` | Studio Reminder Scheduler & Quiet Hours | Loads 49h Google Calendar bookings, enforces DST-aware 8 AM–8 PM quiet hours, consolidates back-to-back sessions, honors `sms_opt_outs` |
| `workflows/02-inbound-reply-classifier.json` | Inbound Reply Dedupe & Intent Classifier | Normalizes E.164 phones, deduplicates `message_id`, bypasses LLM on `STOP`/`Confirm Cancel`/`CLAIM`, classifies free-text replies (`temp: 0`) |
| `workflows/03-cancellation-policy-waitlist-backfill.json` | Cancellation Policy & Waitlist Backfill | Enforces 24.0h cutoff, sends two-step `"Confirm Cancel"`, checks FreeBusy, pings top-3 matching waitlist clients, locks claims via `WHERE claimed_by IS NULL` |
| `workflows/04-front-desk-escalation-handler.json` | Front-Desk Escalation & Slack Approvals | Creates `escalation_tickets` with 24h `manual_pause_until` lock, posts Slack cards with 30m email fallback, triggers backfill or approved replies |
| `workflows/05-error-handler-sweep-watchdog.json` | Studio Error Handler & Sweep Watchdog | Enforces 60-min error cooldown and checks `studio_reminder_sweep` every 30 min (8 AM–8 PM) for >35-min silence |

## Guardrail Boundaries

| OpenAI Classifier Scope | Deterministic JS & PostgreSQL Scope |
|---|---|
| Classifying stripped free-text replies (`confirm`, `reschedule_request`, `cancel_intent`, `running_late`, `service_question`, `ambiguous`) | Immediate LLM bypass for `STOP` (writes `sms_opt_outs`), `Confirm Cancel`, and `CLAIM` tokens |
| Drafting warm, studio-appropriate responses for front-desk approval | DST-aware `8:00 AM–8:00 PM` quiet hours, back-to-back session consolidation, and `client_cooldowns` |
| — | Strict 24.0-hour cancellation cutoff, two-step `"Confirm Cancel"` before slot release, and `(practitioner_id, service_type, duration_mins <= freed_slot_mins)` waitlist filtering |
| — | Google Calendar FreeBusy re-check, atomic `WHERE claimed_by IS NULL` claim lock, runner-up notices, and nightly 14-day message purge |

## Workflow Breakdown

### Inbound Reply Dedupe & Intent Classifier (`02-inbound-reply-classifier.json`)

![Inbound Reply Dedupe and Intent Classifier](assets/02-inbound-reply-classifier.png)

Every inbound client text is normalized to E.164, deduplicated against `inbound_messages`, and checked for exact compliance keywords before any AI call happens. A `STOP` message writes directly to `sms_opt_outs` and never touches OpenAI. Free-text replies are scrubbed and classified at temperature `0` with a 10-second timeout and safe `ambiguous` fallback.

### Cancellation Policy & Waitlist Backfill (`03-cancellation-policy-waitlist-backfill.json`)

![Cancellation Policy and Waitlist Backfill](assets/03-waitlist-backfill-engine.png)

Clients cancelling more than 24.0 hours ahead receive a two-step `"Confirm Cancel"` prompt rather than losing their appointment on an accidental tap. Confirmed releases re-check Google Calendar FreeBusy, rank the top three matching waitlist clients, and send Meta Utility Template pings. When multiple clients reply `CLAIM`, PostgreSQL's `WHERE claimed_by IS NULL` atomic lock books exactly one winner and notifies runners-up immediately.

### Front-Desk Escalation & Slack Approvals (`04-front-desk-escalation-handler.json`)

![Front-Desk Escalation and Slack Approvals](assets/04-front-desk-escalation.png)

Late cancellations (<24h), running-late messages, and service questions create an escalation ticket with a 24-hour `manual_pause_until` lock so automation stays quiet while the front desk takes over. Staff resolve tickets in one click from Slack (releasing the slot to backfill or sending an approved reply), with a 30-minute email fallback if Slack goes unread.

## Setup Instructions

1. **Create PostgreSQL tables:**
   ```bash
   psql "$DATABASE_URL" -f sql/schema.sql
   ```
   Provisions `appointments_state`, `inbound_messages`, `outbound_queue`, `waitlist_offers`, `client_cooldowns`, `sms_opt_outs`, `escalation_tickets`, and `workflow_heartbeats`.
2. **Import sub-workflows `01`–`05`, then `00`:**
   Import `workflows/01-*.json` through `workflows/05-*.json`, wire their real n8n IDs into `workflows/00-studio-orchestrator.json` (and wire `03` into `04`), then set `05-error-handler-sweep-watchdog.json` as Error Workflow on `00`–`04`.
3. **Configure credentials & studio IDs:**
   Replace `REPLACE_WITH_CALENDAR_ID`, `REPLACE_WITH_SHEET_ID`, and alert emails, then bind Google Calendar, WhatsApp Business Cloud, Gmail, Slack, Google Sheets, OpenAI, SMTP, and PostgreSQL credentials.
4. **Verify before activation:**
   Pin sample payloads (a 30h `cancel_intent`, a <24h late cancel, and a `STOP` opt-out) with triggers inactive to verify two-step confirmation, escalation, and opt-out writes.

## Notes

- Nightly 2:00 AM cleanup purges message logs older than 14 days automatically.
- Exported JSONs contain zero credentials, instance metadata, or webhook IDs.
