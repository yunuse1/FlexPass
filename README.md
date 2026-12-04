# FlexPass

FlexPass is a membership and session-pass app for one studio or campus club per deployment. It supports class scheduling, bookings, QR and location check-in, penalty points, notifications, and administrator-managed facility and class settings. The interface is a static, mobile-first PWA backed by Supabase.

## Stack

- HTML, CSS, and vanilla JavaScript modules in `public/`; no build step
- Supabase PostgreSQL, Auth, Row Level Security, Edge Functions, and Realtime in `supabase/`
- Vendored Supabase JS and QR code libraries in `public/vendor/`

## Setup

1. Create a Supabase project. In **Authentication → Sign In / Providers → Email**, turn off public sign-up and email confirmation. Note the project ID.
2. From the repository root, link the project and apply migrations and Edge Functions:

   ```sh
   npx supabase login
   npx supabase link --project-ref PROJECT_ID
   npx supabase db push
   npx supabase functions deploy
   ```

3. Set `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` in `public/js/config.js` using the project's API settings. Never put a service-role or secret key in public files.
4. Create the first administrator in **Authentication → Users → Add user**. Use `username@members.flexpass` as the internal email and a password of at least eight characters. Check **Auto Confirm User**. Run `supabase/setup/first_admin.sql` in the SQL Editor after filling in its placeholders. Later accounts can be created in the app.
5. Start the local server:

   ```sh
   python3 -m http.server 8000 -d public
   ```

Open `http://localhost:8000` and sign in. Geolocation check-in works on localhost or HTTPS. For phone testing on the same Wi-Fi, open `http://YOUR_COMPUTER_IP:8000`; browser geolocation may be unavailable on that address.

Edge Functions: set the `ALLOWED_ORIGIN` secret (for example `https://app.example.com`) to restrict CORS to the production host; when unset, `*` is used.

## Database checks

SQL checks live in `supabase/tests/` and roll back their changes. Run each after applying a new migration, for example:

```sh
npx supabase db query --remote --yes -f supabase/tests/stage2_rules.sql
```

Add database changes as new files in `supabase/migrations/`; do not edit migrations already applied to a project.

## Credits and origin

FlexPass is built on [Yagiz011/club_managment](https://github.com/Yagiz011/club_managment), an earlier rowing-club booking, attendance and penalty app by Yağız Yılmaz (Group 21). The original code used Turkish names, which were translated to English for this course. The team generalized it for studios and campus clubs and added membership plans, credits, simulated payments, waitlist, freezing, the admin dashboard and the privacy changes.
