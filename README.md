# Resident Hub

A Swedish and English web app for housing associations (BRFs). Each BRF has its own residents, laundry bookings, notices, public chat channels, direct messages, meetings, parking spaces, contacts, and fee information.

**Stack:** Next.js 16 (App Router, TypeScript), Tailwind CSS 4, Supabase (Postgres, Auth, Realtime, row-level security), next-intl, web push and email (Resend), deployed on Vercel.

**Contents:** [1 Requirements](#1-requirements) · [2 Secrets](#2-secrets-read-this-first) · [3 Supabase](#3-set-up-the-database-supabase) · [4 Run locally](#4-run-it-on-your-computer) · [5 Deploy](#5-deploy-to-vercel) · [6 Scheduled job](#6-the-scheduled-job) · [7 QR code](#7-qr-code-and-the-laundry-room-sign) · [Tests](#tests) · [Privacy](#privacy-by-design)

## 1. Requirements

- Node.js 22 and npm
- A free [Supabase](https://supabase.com) account (database, login, live chat)
- A [Vercel Pro](https://vercel.com) project for production hosting and five-minute jobs
- Optional: a [Resend](https://resend.com) account (email)

## 2. Secrets (read this first)

A **secret** is a key that gives access to something. Anyone who has it can act as the app, so it must never be public.

| Variable | Secret? | What it does |
|---|---|---|
| `NEXT_PUBLIC_APP_URL` | no | Address of the app (used for the QR code and links in emails) |
| `NEXT_PUBLIC_SUPABASE_URL` | no | Supabase project address |
| `NEXT_PUBLIC_SUPABASE_ANON_KEY` | no | Supabase publishable key (`sb_publishable_…`). It is meant for the browser, and the database rules protect the data |
| `SUPABASE_SERVICE_ROLE_KEY` | **yes** | Supabase secret key (`sb_secret_…`). It **bypasses all database rules** |
| `CRON_SECRET` | **yes** | Password for `/api/cron/dispatch`, so only your scheduler can call it |
| `VAPID_PRIVATE_KEY` | **yes** | Signs web push messages. The public key `NEXT_PUBLIC_VAPID_PUBLIC_KEY` and `VAPID_SUBJECT` are not secret |
| `RESEND_API_KEY` | **yes** | Lets the app send email through your Resend account. `EMAIL_FROM` is not secret |
| `TURNSTILE_SECRET_KEY` | **yes** | Sign-up bot check (optional). The site key is not secret |

**Rules**

1. Secrets live in only two places: the file `.env.local` on your computer, and **Vercel → Settings → Environment Variables**.
2. Never commit them. `.env.local` is already in `.gitignore`; check with `git status` before every commit.
3. A name starting with `NEXT_PUBLIC_` is sent to every visitor's browser. Never give a secret that name.
4. Never paste a secret in chat, email, slides, the report or a screenshot.
5. If a secret leaks, make a new one at once (Supabase: Project Settings → API Keys; Resend: API Keys; Vercel: edit the variable) and redeploy. The old one is then useless.

Make your own random values:

```bash
openssl rand -hex 32                 # for CRON_SECRET
npx web-push generate-vapid-keys     # for the two VAPID keys
```

## 3. Set up the database (Supabase)

You do this once per Supabase project. All tables, rules and functions are SQL files in `supabase/migrations`, and the Supabase CLI applies them for you in the right order.

1. Create a project at supabase.com. Remember the **database password** you choose.
2. Log in and link the folder to your project (the project ref is in the project's address, 20 letters):

   ```bash
   npx supabase@latest login
   npx supabase@latest link --project-ref <your-project-ref>
   ```

3. Create all tables, rules and functions:

   ```bash
   npx supabase@latest db push --remote
   ```

4. To initialize the original Lindgården association on a fresh instance, load its base data. Skip this step if you are provisioning other associations or already have Lindgården data.

   ```bash
   npx supabase@latest db query --remote -f supabase/seed.sql
   ```

5. Demo content for **testing only**, never on a real production project:

   ```bash
   npx supabase@latest db query --remote -f supabase/demo.sql
   ```

6. In the Supabase dashboard open **Authentication → URL Configuration**. Set Site URL to your app address and add `<address>/auth/callback` to Redirect URLs.
7. In **Project Settings → API Keys** copy the project URL, the publishable key and the secret key into `.env.local` (section 4).

For a database set up through the SQL Editor, apply only the missing migrations in filename order. The three `20261217` migrations move existing records, accounts, and bookings into the Lindgården BRF. If the existing database has more than two admins, resolve those role assignments before applying the migrations. Existing admins keep their roles and can enter their mobile numbers in **Settings → Account**.

### Onboard a BRF

Enable email confirmation in Supabase Auth. The product team provisions an association in the Supabase SQL Editor using a unique association code and the first admin’s email address.

```sql
select public.provision_brf('granbacken', 'Brf Granbacken', 'first-admin@example.se');
```

Share `<app-url>/signup?brf=granbacken` with the designated first admin. They sign up with that email, confirm it, sign in, and enter their mobile number to activate the admin account. Provisioning creates the BRF’s laundry schedule and chat channels.

For the pre-existing Lindgården BRF on a fresh instance, set the first admin’s email and share `/signup?brf=lindgarden`.

```sql
update public.brfs
set first_admin_email = 'first-admin@example.se'
where slug = 'lindgarden';
```

In **Admin → Residents**, the first admin can add flats, copy the resident sign-up link, correct flat assignments, approve applicants, and deactivate accounts. To appoint a second admin, approve their resident account, ask them to register their mobile number under **Settings → Account**, and set their role to Admin. Each BRF has two admin positions. An inactive admin’s position can be freed by changing their role.

In **Admin → Parking**, admins can add spaces and assign them to flats. Residents see their own flat’s assignments under **Parking**.

The product team can look up admin contacts in the SQL Editor.

```sql
select b.name as association, p.full_name, p.email, p.phone
from public.profiles p
join public.brfs b on b.id = p.brf_id
where p.role = 'admin' and p.status = 'active'
order by b.name, p.admin_slot;
```

## 4. Run it on your computer

```bash
npm install
npm run dev        # http://localhost:3000
```

Before `npm run dev`, create a file named `.env.local` in the project root with these lines (values from section 3 and the table in section 2):

```
NEXT_PUBLIC_APP_URL=http://localhost:3000
NEXT_PUBLIC_SUPABASE_URL=
NEXT_PUBLIC_SUPABASE_ANON_KEY=
SUPABASE_SERVICE_ROLE_KEY=
CRON_SECRET=
```

Push and email are optional. Add `NEXT_PUBLIC_VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`, `RESEND_API_KEY` and `EMAIL_FROM` when you want them. Without them the app still works and those messages are skipped.

## 5. Deploy to Vercel

1. Import the GitHub repository into a Vercel Pro project.
2. Add every variable from section 2 under Settings → Environment Variables. Set `NEXT_PUBLIC_APP_URL` to the Vercel address.
3. Deploy. Redeploy after you change a variable, because changes only apply to new deployments.
4. Put the Vercel address in Supabase's URL Configuration (section 3, step 6).

## 6. The scheduled job

Vercel Pro calls `GET /api/cron/dispatch` every five minutes using the schedule in `vercel.json`. Set `CRON_SECRET` in the production environment so Vercel sends it as the bearer token. Use one scheduler per Supabase environment. The job releases laundry no-shows, queues reminders, and sends pending pushes and emails.

Apply the database migrations before deploying the new worker. Pause any existing scheduler during the rollout and resume it after the new worker is live. Test the job with a staging database and test recipients before enabling it in production.

- Each worker claims one delivery at a time. An abandoned claim expires after three minutes and uses one attempt.
- Temporary provider failures retry after five minutes, then fifteen minutes. The worker makes up to three attempts per delivery. Pushes respect each resident's Stockholm quiet hours (22:00–07:00).
- Emails keep the same Resend idempotency key and stop retrying 23 hours after the first send attempt, within Resend's 24-hour window. Push retries remember which devices already received an accepted send. A lost provider response can still cause Web Push to be sent again, with the same browser notification tag.
- **Admin → Notifications** can requeue eligible failed or skipped deliveries for that BRF. Sent deliveries and emails outside the retry window cannot be requeued.

Check Vercel function logs for failed runs. In Supabase, check the most recent laundry run in `app_settings` under `last_job_run` and inspect notification queue age and failures.

```sql
select channel, status, attempts, next_attempt_at, error, created_at
from public.notification_deliveries
order by created_at desc
limit 20;
```

Set `RESEND_API_KEY` and `EMAIL_FROM` with a verified sender domain for notification emails. Set up custom SMTP separately in Supabase Auth for signup confirmation and password resets.

## 7. QR code and the laundry room sign

- House info → App shows a QR code for the app address (`NEXT_PUBLIC_APP_URL`). It is drawn on the server with the `qrcode` library.
- For the laundry room, make a QR code and an NFC tag that both open `https://<your-app>/scan`. Signed-in residents land on the check-in page.

## Tests

```bash
npm test                 # unit tests (Vitest)
npm run test:db          # BRF isolation, booking concurrency and retries (local PostgreSQL with psql and dblink)
npm run typecheck
npm run lint
npm run check:messages   # every text exists in Swedish and English
```

## Privacy by design

- Payment status is never shown to residents. Payment records are readable only by the treasurer, enforced in the database.
- Chats show flat numbers, never names. Direct messages are private; an admin can read one only after a flat has reported it to the board.
- Board contact details are stored only with consent (database constraint).
- Row-level security is on for every table.
