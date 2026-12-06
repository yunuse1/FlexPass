# FlexPass demo video - on-screen text (silent cut, v3)

No narration and no music. The video is 1920x1080, 30 fps, H.264 with a silent AAC track (for player compatibility), two cuts: main `FlexPass_Demo.mp4` (about 3:00, every demo clip at 1x) and backup `FlexPass_Demo_2min.mp4` (under 2:00, same recordings sped up about 1.5x, no phone check-in scene; for the 2-minute limit). Every scene carries its message in the lower-left caption card (bold title + one line) and a small lower-right pill naming the section. The previous cut (studio-only story) is kept as `FlexPass_Demo_v2.mp4`; the earlier voiced cut as `FlexPass_Demo_voice.mp4`.

v3 answers the feedback "it looks like a Pilates studio only": it adds a "One app, many facilities" section (studio vs campus club wording, class types), shows several class types on the calendar, and adds short feature scenes (waitlist, membership freeze, penalty points).

Build (docs/video/build): `node cards.mjs` (cards and slides) -> `node demo.mjs` (live browser recordings; MUTATES demo data: booking request, approval, plan assignment, membership freeze, facility name/type; afterwards run `npx supabase db query --remote --yes -f supabase/kurulum/demo_seed.sql` and verify) -> `node assemble.mjs` for the main cut and `VARIANT=B node assemble.mjs` for the 2-minute cut (captions, fades, silent AAC; `TRIM` in plan.mjs cuts dead holds at clip ends). The facility clip is recorded last because it changes the live facility type. `narrate.mjs` is skipped unless `VOICE=1`. Storyboard and durations: `plan.mjs`; look: `style.mjs`. Figures in the Value section are from report section 5.11 and are assumptions.

## 0. Opening card (4.0 s)
FlexPass / Membership & session passes for studios and campus clubs / Group 21 · SWE307

## Section 1 - Problem
Section card: "1 · Problem" / Why studios and campus clubs need a better tool
Slide: "The problem" - Small studios and campus clubs run on tools never built for this
- WhatsApp groups: for booking and "is there a place left?"
- Excel sheets: for plans, credits and payments
- No-shows: empty places and quietly lost revenue
Caption: The problem / Spreadsheets and chat groups miscount credits and leak revenue

## Section 2 - Architecture (architecture.png)
Section card: "2 · Architecture" / How the pieces fit together
Captions: Static PWA client (Plain HTML, CSS and JavaScript, no build step) | Auth + row level security (Role-based sign-in; RLS on every table) | Secure RPC functions (Booking, credits and check-in run on the server) | Realtime, Edge, pg_cron (Live updates, admin tools, no-show and expiry jobs)

## Section 3 - Member app
Section card: "3 · Member app" / Sign in, calendar, booking and My Membership
Captions: Member signs in (Username and password; the password stays masked) | Any class type (Yoga, pilates, HIIT, reformer: one calendar, live capacity) | Pick a class (An upcoming class opens its booking window) | Send a booking request (The request now waits for instructor approval) | My Membership (Plan, validity dates, remaining credits and every payment)

## Section 4 - One app, many facilities
Section card: "4 · One app, many facilities" / Studio or campus club: one setting switches names and wording
Admin menu, Settings (zoomed 2x): class types list, then the facility name is deleted and "Istinye Rowing Club" typed, the type list is opened and Campus club picked, Save facility; after reload the top bar says Istinye Rowing Club and the menu says Session management.
Captions: Open Settings (Admin menu, then Settings: Facility and class types) | Any class type (Pilates Mat, Reformer, Yoga, HIIT and your own types) | Rename the facility (Delete the old name, then type Istinye Rowing Club) | Pick Campus club (Facility type changes from Studio to Campus club) | Save (Save facility: the app reloads with the new name) | New wording everywhere (Class becomes Session and Instructor becomes Coach)

## Section 5 - Everyday features
Section card: "5 · Everyday features" / Waitlist, membership freeze and penalty points
Captions: Waitlist for full classes (A full class shows the position on its waitlist) | Freeze a membership (Pick the dates in the member's Membership dialog) | Frozen for a set period (Status and freeze dates show in the dialog) | Penalty points (No-shows and late arrivals add points; members can appeal)

## Section 6 - Staff & admin
Section card: "6 · Staff & admin" / Approvals, dashboard, plan assignment and QR check-in
Captions: Instructor: Approvals (New booking requests wait in one list) | One-click approval (The member's place is confirmed) | Admin dashboard (Active members, monthly revenue, expiring memberships, waitlist) | Plans (Unlimited, class packs and drop-in plans) | Assign a plan (Pick a member and a plan in one dialog) | Simulated payment (Plan and payment are recorded together; no real gateway) | QR check-in poster (The studio shows a QR code and a six-character code) | Check in from the phone (The member opens Check-in and types the code)

## Section 7 - Mobile
Section card: "7 · Mobile" / The same app on a phone, 390 px wide
Captions: Mobile view (390 px) (The same app on a phone, no horizontal scrolling) | My Membership on mobile (Plan and remaining credits at a glance)

## Section 8 - Value
Section card: "8 · Value" / Pricing and estimated benefit (report section 5.11)
Slide: Planned SaaS subscription (report section 5.11)
- 2,500 TRY per month - Studio plan
- 90,000 TRY per year - Campus club licence
- 7 to 44 % cheaper than entry plans of Mindbody, Glofox, Momence
- Estimated benefit: about 157,600 TRY per studio per year (admin time, fewer no-shows, fewer errors)
- All figures are assumptions, not validated with customers. Currency: TRY, nominal.

## Closing card (3.0 s)
FlexPass / Group 21 · SWE307 · Istinye University / Thank you
