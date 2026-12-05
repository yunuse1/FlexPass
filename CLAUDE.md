# Club Management Site (based on ISU BEAVERS)

> This is the original AI instruction file of the upstream project (Yagiz011/club_managment, by Yağız Yılmaz), translated into English with the English names used in this repository. It describes the original rowing-club behavior; FlexPass generalizes it (see README.md and PLAN.md).

## Project
A site for classes, bookings, attendance and penalty points for the members and managers of a rowing club (example name: ISU BEAVERS). This repository is an independent course project separated from the club's live site; it has no connection to the live site or its database. The site is not published on the internet and runs on a computer with a local server. See README.md for setup. The QR poster points to the SITE_URL value in config.js (or, if empty, to the address the site was opened at). The interface language is English. Members mostly use the site from their phones. Time zone: Europe/Istanbul.

## Technology
- Front end: plain HTML, CSS and vanilla JavaScript (ES modules). Many files, no build tool.
- Back end: Supabase (PostgreSQL, Auth, Row Level Security, Edge Functions, Realtime). We do not write our own server.
- The published files of the site are in the public/ folder (HTML, css/, js/, admin/, management/). supabase/ and CLAUDE.md are not published.
- In local development, serve the site with a simple local server (do not open it with file://): `python3 -m http.server 8000 -d public`.
- No hosting: the site only runs locally (Netlify etc. are not used). Every developer uses their own Supabase project; the address and publishable key are in public/js/config.js.
- Keep dependencies to a minimum. Ask before adding a new library or tool.
- External libraries are loaded from our own site, not from a CDN (public/vendor): supabase-js 2.49.4 (UMD, MIT), qrcode-generator 1.4.4 (MIT). Fonts are in public/fonts. The site depends only on its own files and Supabase.
- Database tests are in supabase/tests/ (SQL scripts that are rolled back at the end): `supabase db query --remote --yes -f supabase/tests/<file>.sql`. All of them are run after every database change.

## Design
- Mobile-first, then large screens.
- Simple, clean, pleasant, lively. Navy (#13254a) + sand (#efe5d1) palette, lots of white space, emoji (🦫 club symbol, 🚣 class). Headings use Barlow Condensed (local file in public/fonts).
- Must open fast; images must be optimized.
- Installable like an app (PWA): public/manifest.webmanifest, icons in public/icons (blue #1976d2 background + 🦫). Home-screen name "ISU BEAVERS". The manifest/icon lines used in the other pages must also be added to every new HTML page. No offline mode (no service worker).
- Touch-friendly, large buttons. Accessible color contrast.

## Roles and sign-in
- Three roles: member, instructor and admin. There can be several instructors and admins.
- In classes the instructor has almost the same authority as an admin: adds, edits and deletes all classes; decides all booking requests, cancellation requests and penalty appeals; adds penalties manually; sees all member information (including the admin note).
- What the instructor CANNOT do: add, delete or deactivate members, edit member information and roles, password operations (temporary password, requests, unlock), location/cancellation/WhatsApp/QR settings, manual attendance. These are for admins only. (In Settings the instructor can only change the attendance rules and penalty types.)
- The instructor cannot book classes as a member and does not take attendance; they can sign in at any time and see their own classes.
- Sign-in is with username + password. There is NO public sign-up (sign-up and email verification are off in Supabase). Only admins create accounts and choose usernames.
- The Supabase Auth email is generated from the username (username@members.flexpass) and is never shown to the user.
- Passwords cannot be read; the admin CANNOT SEE a password. The admin can set a temporary password and edit the username. A member who signs in with a temporary password is asked for a new password at first sign-in. Passwords have at least 8 characters.
- The forgot-password screen does not send email: the member sends an "ask the administrator to reset my password" request, admins see the requests in the panel and give a temporary password.
- The Supabase service_role key is NEVER put in browser code or in the repository. Admin operations such as creating accounts, resetting passwords and deleting members are done with Edge Functions, and the function checks on the server that the caller is an admin.
- Failed sign-in: after 5 attempts, a 15-minute lockout (an admin can unlock).
- The last active admin cannot be deleted, deactivated or demoted; an admin cannot delete themselves.

## Classes
- A class is added in one of two ways: "Repeats every week" (weekday) or "One-off" (a specific date; visible only that day and booked only for that date).
- Class information: name (fixed list: Training, Trial, Technique, Basics), instructor (a single instructor account; an admin cannot be a class instructor and there is no "My classes" screen for admins), weekday/date, start and end time, capacity, optional details. A class with history is not deleted, it is made inactive.
- Capacity is a number from 0 to 50. Only approved bookings take a place; a request cannot be sent or approved for a full session; a weekly booking is approved only if there is room in all upcoming sessions. Capacity 0 = "Closed to member booking": members cannot book themselves, only the instructor/admin adds people, and there is no person limit.
- Class details are visible to members; for a weekly class the details of each date can also be changed separately (`session_details`).
- Instructor note: one editable note per session (class + date); all instructors and admins write it before or after the class and only instructors + admins can see it (`session_notes`).
- Bookings and attendance are kept per session (class + date) of a class on a specific date.
- When booking, the member chooses "Every week" or "This date only". Each request is approved once (by an instructor or admin). Statuses: pending, approved, rejected, cancelled. The member sees their requests on the "My booking status" screen and can always withdraw a pending request. A rejected request is shown in a red box at the top of the "My booking status" page until the member says "OK".
- The instructor and admin can add a member directly to a class (approved; capacity and date rules apply). Members are searched by typing a name and several can be selected. A member who has a pending request is not added this way; the request is approved from the Approvals screen.
- The member's calendar starts from today and goes at most two months ahead.

### Cancellation request
- A member cannot cancel an approved booking (a single date, or one week of a weekly booking) directly; with "🙅 I can't come" they write a mandatory note (3-500 characters) and send a cancellation request. The request can be withdrawn.
- Cancellation deadline: 20:00 the day before the class (for example for a class at 12:00 on 12 May the last moment is 20:00 on 11 May; the day and time come from Settings). A request sent after this deadline is marked "⏰ Late cancellation request". After the class has started a request CANNOT be sent; if the member got a penalty they appeal.
- The instructor/admin reads the note under Approvals → "Cancellation requests" and decides: "Approve (+N points)" writes a cancellation penalty, "Approve without penalty" does not, "Reject" (optional explanation) keeps the member booked. On approval a single booking is cancelled; for a weekly booking that week is counted as "can't attend". If the class time arrives while the decision is pending and a "no-show" penalty is written: with a penalized approval it turns into the cancellation penalty, with an approval without penalty it is deleted.
- Leaving a weekly booking completely does not wait for approval; the member leaves all weeks immediately. If the cancellation deadline of the next class has passed, a "late cancellation" penalty is written automatically for that day (not written if that week is already "can't attend").
- After a request/leave, two WhatsApp buttons are shown to the member: "Message the instructor on WhatsApp" (a ready message to the instructor's number; the number is entered from Members, the member sends it themselves) and the WhatsApp group (link from Settings). The site does not send automatic WhatsApp messages.

### Screens
- Calendar: always opens in "Week" view; horizontal day strip, "Day"/"Week", time axis, class tiles (open / booked / pending / full / closed). On the member's "Classes" page they book from the tile; on the member's home page the classes of the next 10 days are a horizontal strip.
- Instructor "My classes": at the top tomorrow's classes open with their participants (and today's remaining classes, if any, also at the top), below them the next 2 weeks in a folder; with "Pick date" up to 2 months. In each class "Add participant"/"Remove".
- Class management (instructor + admin) has three tabs: "Calendar" (add/remove participants from the tile, edit the class, that date's details and instructor note; a yellow dot if there is a pending request and Approve/Reject in the window), "Class list" (add/edit/delete) and "Completed classes" (default last 30 days; attended/booked, instructor note).
- Approvals (instructor + admin): cancellation requests, penalty appeals, booking requests; the badge in the menu is the total of the three. For instructors there is an "Only my classes" filter.
- Members (admin; the instructor can only view): All/Member/Instructor/Admin filter, newest added on top. Deleting a member (admin only, confirmed by typing the username): everything is permanently deleted, including bookings, attendance, penalties, appeals, notifications and photo; a person who is a class instructor cannot be deleted before their classes are given to another instructor. "Inactive" is used only to turn off sign-in.
- Profile (the round avatar at the top right between 🔔 and Sign out): upload/remove photo, "about me" (at most 150 characters), change password, club members (alphabetical). Photos are in the private "profile-photos" bucket (only signed-in active users see them; everyone uploads/deletes only in their own folder); before upload they are shrunk to a 320 px square JPEG. A person without a photo is shown with their initials on a fixed color.
- Members can see each other's full name, phone, photo and "about me" text (and also names in the class "Who is in?" list). Emergency contact, admin note and penalty points are NOT visible to other members. Admin and instructor see all information.

### Notifications
- In-app notifications (🔔, with unread count; kept for 60 days; created only by database triggers; they arrive through Supabase Realtime without refreshing the page and an open page refreshes itself). There is NO phone push notification for now.
- Instructors + admins: booking request, cancellation request, leaving a weekly booking, penalty appeal.
- Admins only: withdrawal of a pending request, undoing a "can't attend" mark, password reset request.
- Member: request approved/rejected, added to/removed from a class, booking cancelled because the class was removed/changed, cancellation request result (with penalty points if any), penalty received/penalty deleted, appeal result. A person does not get a notification for their own action.

## Attendance (QR + location)
- One location (outdoors) and a printed fixed poster: QR + 6-digit code (Settings → 📷 Create QR; printed, renewed with "Generate new code"). The QR opens `/check-in.html?code=XXXXXX` with the phone camera; if the person is not signed in they return there after signing in. The member can also type the code by hand. The code is secret: it is read only with an admin function.
- Validation is done ON THE SERVER; the browser is not trusted. The location is taken only at the moment of scanning (no continuous tracking, works only over HTTPS); if permission is denied a clear message is shown to the member.
- Location settings (admin only): facility coordinates, allowed distance (150 m), worst location accuracy (200 m), "Location check on" switch. When off, the location is only recorded and does not block (it cannot be turned on without entering coordinates).
- Every scan attempt (accepted/rejected) is written to the `attendance_attempts` table with location, accuracy, distance and result; after 8 wrong code attempts in 10 minutes the person is blocked.
- If an unbooked member scans (and a class is open at that time) attendance is recorded as "walk-in", no penalty.
- The admin can add/delete manual attendance; when manual attendance is added, the "no-show" penalty of that session becomes an excuse (it comes back if deleted).

## Penalty points
- Timing (relative to the class start; the durations are changed in Settings → Attendance rules by instructor and admin): opens 30 min before the start; scanning at least 5 min before is ON TIME (no points); within the last 5 min LAST MINUTE; until 10 min after the start LATE; after that closed. Someone with an approved booking who never scans is a NO-SHOW.
- Penalty types are in the `penalty_types` table (code, name, points, sanction, automatic, active); points and sanctions are changed in Settings → Penalty types and points and apply only to later penalties (issued penalties stay fixed).
  - Automatic: last_minute 1 (wash the boat/equipment), late 2 (may not be admitted to the class), no_show 5, cancellation 2, late_cancellation 3 (wash the boat/equipment).
  - Manual (instructor/admin "➕ Add points"; several members, date and note; the member gets a notification): training fewer than 2 times a week 1, missing a race without an excuse 5 (costs and registration fee), equipment/boat damage 3 (repair), not following safety rules 4 (leaves the water that day), concealing an injury 1 (no training until a physiotherapist assessment). New types are added from Settings and manual types can be removed from the list.
  - Sanctions are informational; the site blocks nothing.
- "No-show" penalties are produced in the database every 10 minutes (pg_cron) and when the relevant pages open; only sessions after `settings.penalties_start_at` count. A person whose cancellation request was approved before the session, who left on their own or who was removed by a manager does not get "no-show".
- The instructor and admin can delete / bring back a penalty with "accept excuse".
- Appeal: the member appeals an active penalty within 14 days of the penalty, once and with a mandatory note (a withdrawn one does not count). It is decided under Approvals → "Penalty appeals". Accepted: the penalty is deleted. Rejected: the penalty stays. The member gets a notification with an explanation.
- Member screens: "📋 My attendance" (classes attended/missed, totals, rules) and "🟥 My penalty points" (reason, date, sanction, note and appeal of each penalty). The member sees only their own penalties.
- Instructor/admin "🟥 Penalty points": "Summary" (who has how much, why, details, excuse/bring back, pending appeal) and "➕ Add points" tabs.
- Not yet: automatic application of the graduated sanctions in the PDF (ISU SPORT team rules), the captain role, the point deletion policy.

## Data security
- Row Level Security (RLS) is mandatory on every table. A member sees only their own data and the allowed public data; writes are restricted by role (mostly only through security definer functions).
- Never commit secrets (keys, .env); add them to .gitignore.
- Keep database changes as migration files in the repository.

## To do
- Next: payment tracking (monthly 3000 TL membership fee; the admin tracks it, the member sees their own payments on the "My membership" page). Details will be asked before starting.
- Announcements: the admin adds/edits/deletes, members see them on the home page.
- Rank: points are earned by attending classes, rank is calculated from points; point amounts and rank names are not decided, keep them configurable in one place and ask.
- Later: push notifications, waitlist, test data cleanup before going live (with the user's approval).

## Way of working
- Move in small steps. First show a plan, get my approval, then write.
- If a rule is unclear, do not assume, ask me.
- Commit to git after every working step.
- At the end of every step explain how I can test on my computer and from my phone.
- Write everything I have to do by hand (such as Supabase settings) as numbered steps.
- Keep explanations in English and simple.
