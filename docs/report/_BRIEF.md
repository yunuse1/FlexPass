# FlexPass — shared brief for report writers

Course: SWE307 Software Engineering, Istinye University, Fall 2026, Dr. Alper Öner. Group 21, Section 1.
Deadline: 6 Dec 2026 23:59. Grading 0/50/100 — any missing item drops to 50. Write in clear academic English.
Report headings MUST be exactly 5.1 … 5.15 (see ANNOUNCEMENT summary below).

## Product
FlexPass is a mobile-friendly membership & session-pass system with two sides (member app + staff/admin panel)
for small fitness/wellness studios (pilates, yoga, dance, gym, martial arts) and university campus clubs.
One deployment = one facility; a setting switches facility type (studio / campus club) and wording.
Base: a teammate's earlier rowing-club booking/attendance app, generalized and extended.

### Features (system scope)
Member: username+password login (lockout after 5 failed tries, temporary password → forced change);
browse weekly calendar of classes/sessions (up to 2 months); booking request (weekly or single date) → staff approval;
join waitlist when full, auto-promotion when a spot frees; cancellation request with cancellation window;
QR + 6-digit code check-in with server-side geolocation check; "My Membership" (plan, remaining credits, end date,
payments); attendance history; penalty points with one appeal within 14 days; profile & photo; in-app realtime notifications.
Instructor/Coach: manage classes (type, time, capacity 0–50), approve/reject bookings and cancellation requests,
attendance lists, session notes, manual penalties, decide appeals.
Admin: members (create, edit, temp password, unlock, deactivate, delete), roles; membership plans
(unlimited / N-class pack / drop-in; duration, price, freeze allowance); assign membership + record simulated payment
(cash/card/transfer — no real payment gateway); freeze/unfreeze/cancel membership; dashboard (active members,
expiring in 7 days, revenue this month, check-ins today, waitlist); settings (facility name/type, cancellation window,
check-in time rules, location radius, QR poster/regenerate code, class types, penalty types).
Automation (pg_cron): no-show penalty + credit deduction every 10 min; daily expiry/unfreeze/7-day reminder.
Out of scope: real online payment, native mobile apps, multi-branch, push notifications, marketing/CRM.

### Key business rules (for decision table / state machine)
Booking allowed only if: active membership AND date within membership AND (unlimited plan OR credits_left > reserved upcoming)
AND session not full (else waitlist offered). Check-in / no-show / late cancellation deduct 1 credit on pack & drop-in.
Credits 0 or end_date passed → expired. Freeze (≤ plan max_freeze_days) extends end_date. Membership states:
active, frozen, expired, cancelled.

### Tech stack
Frontend: HTML + CSS + vanilla JavaScript ES modules, mobile-first PWA, no build step.
Backend: Supabase — PostgreSQL 17 with Row Level Security on every table, business logic in SECURITY DEFINER
SQL functions called via PostgREST RPC, Supabase Auth, Edge Functions (Deno/TypeScript) for login and admin user ops,
Realtime for notifications, Storage for profile photos, pg_cron for scheduled jobs. Hosting: static files + Supabase cloud.
Main tables: profiles (profiles), classes (classes), bookings (bookings), attendance (attendance), penalties (penalties),
penalty_types, penalty_appeals, cancellation_requests, notifications, settings, class_types, membership_plans, memberships,
payments, waitlist. 

## Team (Group 21, Section 1)
| Name | ID | Primary role | Secondary |
|---|---|---|---|
| Mustafa Kılıç (leader) | 2309011050 | Business Analyst | — |
| Batuhan Şahin | 2309111080 | Project Manager | — |
| Kadir Yılmaz | 2309011048 | Backend Developer | — |
| Yunus Emre Çelikkıran | 2309011137 | QA / Test Engineer | Business Analyst |
| Hüseyin Özkan | 2409011026 | Value / Finance Analyst | — |
| İsmet Efe Balık | 2509011061 | System Architect | — |
| Yağız Yılmaz | 2309011040 | Frontend / Mobile Developer | UX/UI Designer |

Section ownership: 5.1 Mustafa · 5.2 Mustafa · 5.3 Hüseyin · 5.4 Mustafa · 5.5 Batuhan · 5.6 Yunus Emre ·
5.7 İsmet Efe · 5.8 Kadir (+İsmet Efe) · 5.9 Hüseyin · 5.10 Hüseyin · 5.11 Hüseyin · 5.12 Yunus Emre (tests) + Yağız (screenshots) ·
5.13 Mustafa · 5.14 Mustafa · 5.15 Mustafa.

## Writing rules
- Output Markdown files in docs/report/ named like `5.2-problem-scope-stakeholders.md`.
- Diagrams: Mermaid source in docs/diagrams/<name>.mmd (one diagram per file) and reference them from the markdown as
  `![caption](../diagrams/<name>.png)` (PNG is rendered later). Use Mermaid only (flowchart, sequenceDiagram, classDiagram,
  stateDiagram-v2, erDiagram, gantt). Keep labels short.
- Show every calculation step-by-step with stated assumptions (FP, COCOMO, NPV, ROI, payback).
- Currency: Turkish lira (TRY). Year 0 = 2027.
- NEVER invent survey results, interview quotes, or references. Evidence that requires real people is left as a clearly
  marked `> TODO (team): ...` block with the exact instrument to use. References must be real and verifiable (DOI/URL).
- Do not touch code files.
