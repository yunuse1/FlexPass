# FlexPass — PLAN

QUOTA: Codex weekly 9%, 5h 44% (2 Dec 21:55). Claude live data unavailable → default claude.
Deadline: 6 Dec 2026 23:59 (SWE307 Group 21).

## Product
FlexPass = configurable membership & session-pass system for small studios (pilates, yoga, dance, gym,
martial arts) AND campus clubs. One deployment = one facility; `facility_type` ('studio' | 'campus_club')
switches wording (Class/Instructor vs Session/Coach). Base: Yagiz011/club_managment (rowing team
booking + QR/location check-in + penalty system, vanilla JS PWA + Supabase).

## Tasks
| # | Task | Owner | Accept |
|---|---|---|---|
| T1 | Generalize: branding from one config, all UI text → English, remove rowing-specific names/emoji/SVG, class types table, generic penalty seeds | Codex sol (medium) | grep for BEAVERS/🦫 and the old Turkish rowing terms returns nothing in public/ and latest seeds; every page loads |
| T2 | Membership migration: plans, memberships, payments, credit rules, waitlist, expiry cron, RPCs + SQL test | Codex sol (high) | new migration applies after existing ones; supabase/tests/membership_test.sql passes |
| T3 | UI: My Membership page, admin Plans, admin Member membership + payment, admin Dashboard | Codex sol (medium) after T1+T2 | pages work at 390px and 1440px, use existing css/style.css patterns |
| T4 | Review diff (logic + RLS/security) | inceleyici-opus | no blocking findings |
| T5 | README in English: run steps, demo accounts, screenshots list | Sonnet | README complete |

T1 and T2 touch different files (T1: public/**, seed text in a NEW migration only; T2: new migration + tests) → parallel.

## T2 data model (spec)
- `membership_plans`: id, name, kind ('unlimited'|'pack'|'drop_in'), duration_days int>0, credits int null
  (required for pack/drop_in, null for unlimited; drop_in=1), price numeric(10,2)>=0, max_freeze_days int default 0,
  active bool, sort int, created_at.
- `memberships`: id, member_id → profiles, plan_id → membership_plans, start_date, end_date,
  credits_left int null, status ('active'|'frozen'|'expired'|'cancelled'), frozen_from date null,
  frozen_until date null, created_by, created_at, updated_at. At most one active/frozen membership per member (partial unique index).
- `payments`: id, membership_id, member_id, amount numeric(10,2)>0, method ('cash'|'card'|'transfer'), paid_at, note, recorded_by. (Simulated — no gateway.)
- `waitlist`: id, class_id, session_date, member_id, position, created_at, status ('waiting'|'promoted'|'removed'); unique (class_id,session_date,member_id) where waiting.

## Business rules (decision table source)
Booking request allowed only if ALL: member active profile; membership status='active'; session date between start_date and end_date;
plan unlimited OR credits_left > (count of member's future approved bookings not yet attended); session not full → else goes to waitlist.
Check-in (check_in success): pack/drop_in → credits_left -1 (never below 0).
No-show (existing auto "no_show" penalty job): pack/drop_in → also credits_left -1.
Late cancel (cancelled past window, approved): pack/drop_in → credits_left -1.
Cancellation/rejection frees a spot → first waiting entry promoted to a booking request + notification.
Freeze: admin sets frozen_from/frozen_until ≤ max_freeze_days → status frozen, end_date extended by frozen days; daily cron unfreezes.
Expiry: daily pg_cron → active with end_date < today OR (pack/drop_in AND credits_left=0) → 'expired' + notification; 7 days before end → reminder notification.

## Notes
- No Docker locally → SQL tests need a remote Supabase project (user must create free project / link).
- AI Usage Statement: code generated with Codex/Claude; each owner (Kadir backend, Yağız frontend) must review and be able to explain.
