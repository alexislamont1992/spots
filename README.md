# Spots ⛳

Post a plan (tee time, run, dinner) with a set number of spots. Your crew grabs them from the site or a texted link: no app to install, just a username and password.

- **Accounts**: log in with a username and password, on any device. Usernames show as `@alexis`.
- **Crews**: the people you invite from (golf circle, run club, family). Search for people by username or name and add them, or share the crew's invite link.
- **First dibs**: pick a few people who see a plan first; the rest of the crew sees it when the window ends.
- **Auto-close**: when the spots are full the plan shows *Filled*; anyone after that goes on the waitlist.
- **Waitlist**: if someone drops out, the first person on the waitlist moves up automatically.
- **Share**: every plan has a Share button that opens the phone's share sheet (or copies the link) to text it.
- Swipe right to join, left to pass. Updates arrive live.
- **Notifications**: a bell with an unread count, plus phone notifications (web push) once you install Spots to your Home Screen.

It's a static site on GitHub Pages with Supabase as the database (same setup as Run Inc).
Files: `index.html`, `styles.css`, `app.js`, `config.js` (Supabase URL/key, public push key), `schema.sql`,
`sw.js` + `manifest.webmanifest` + `icons/` (installable app and push), `supabase/functions/send-push/` (Edge Function)
and `scripts/reset-password.mjs`.

## Setup

### 1. Supabase
1. <https://supabase.com> → **New project** (Free plan). Name it `spots`.
2. **Authentication → Sign In / Providers → Email** → turn **off** **Confirm email** → Save.
   (Logins use hidden `username@spots.app` emails that can't receive mail. See *Accounts* below.)
3. **SQL Editor → New query** → paste all of `schema.sql` → **Run**. Safe to re-run after changes.
4. **Project Settings → API** (or **Connect**) → copy the **Project URL** and the **anon / publishable** key into `config.js`
   and into `.github/workflows/keep-supabase-awake.yml`.
   ⚠️ Never use the `service_role` / secret key.

### 2. GitHub Pages
1. Push this folder to a public repo named `spots`.
2. Repo **Settings → Pages**: Source = *Deploy from a branch*, Branch = `main`, folder `/ (root)` → Save.
3. After a minute it's live at `https://<your-username>.github.io/spots/`.

### 3. Try it
1. Open the site → **Create account** → tap **Crews** → create *Golf buddies* → **Add people** (search by username) or **Invite link** → text it.
2. **+ New plan** → pick the crew, time, spots, and optionally first dibs.

## Accounts
- Someone with username `alexis` signs in to Supabase as `alexis@spots.app`. People only ever see the username; the email is never shown and can't receive mail.
- The `@username` in `profiles` is set by the database from the login email, so it can't be faked or changed from the browser. Display names can be changed any time (tap your name).
- Opening an invite link while logged out shows the invite; after logging in or creating an account you join that crew.
- People who used the old name-only version keep their crews and plans: **Create account** turns their existing session into a real account (same user id).

### Resetting a password
Reset emails can't work (the emails aren't real), so reset passwords from your Mac:

1. Supabase → **Project Settings → API keys** → copy the **service_role** / **secret** key.
2. In this folder, create a file named `.env` (it's in `.gitignore`, so it never gets committed):
   ```
   SUPABASE_URL=https://vprgwjephkxbxbfogdom.supabase.co
   SUPABASE_SERVICE_ROLE_KEY=paste-the-secret-key-here
   ```
3. Run it (Node 18 or newer):
   ```
   node scripts/reset-password.mjs alexis 'new-password-here'
   ```
4. Tell them the new password; they can log in right away.

⚠️ The service role key bypasses every security rule. Keep it only in `.env` on your Mac. Never put it in `config.js`, the workflow, or anywhere in the website.

## Notifications

| Kind | Who gets it | When |
|---|---|---|
| `new_plan` | First-dibs people, or the whole crew if there's no window | A plan is posted |
| `window_open` | The rest of the crew | First-dibs window ends (checked every 5 min) |
| `joined` / `dropped` | The host | Someone joins (or joins the waitlist) / drops out |
| `filled` | The host | The last spot fills |
| `promoted` | The person who moved up | A spot opens and they're first on the waitlist |
| `cancelled` | Everyone going or waitlisted | The host cancels |
| `reminder` | Everyone going | 2 hours before start (checked every 5 min) |
| `updated` | Everyone going or waitlisted | The host changes the time or place |

How it fits together: database functions and triggers write rows to `notifications` (the bell reads those live).
Each new row fires `notifications_push`, which uses **pg_net** to call the **send-push** Edge Function with a shared
secret header. The function looks the row up and sends it to every device the person turned notifications on for
(`push_subscriptions`), deleting devices that have gone away. **pg_cron** runs `spots_tick()` every 5 minutes for
`window_open` and `reminder`.

### Getting notifications on iPhone
iPhone only allows web push for sites added to the Home Screen (iOS 16.4+): open the site in Safari → Share →
**Add to Home Screen** → open Spots from the Home Screen → bell → **Turn on notifications**. Each phone or browser
turns them on separately; logging out turns them off for that device.

### Push setup (one time; re-run any step safely)
Keys: the **public** VAPID key is in `config.js`. The **private** VAPID key and `WEBHOOK_SECRET` live only in
`supabase/functions/.env` on your Mac (git-ignored) and in Supabase secrets. Never commit them.

1. **Extensions**: Supabase → **Database → Extensions** → enable **pg_cron** and **pg_net**.
2. **Schema**: SQL Editor → run all of `schema.sql` (creates the tables, triggers and the `spots-tick` cron job).
3. **Keys** (only if `supabase/functions/.env` is missing): `npx web-push generate-vapid-keys`, put
   `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY` and `WEBHOOK_SECRET=<long random text>` in `supabase/functions/.env`,
   and the public key in `config.js`.
4. **Vault** (lets the database call the function): SQL Editor →
   ```sql
   do $$ begin
     perform vault.create_secret('https://<project-ref>.supabase.co/functions/v1/send-push', 'spots_push_url');
     perform vault.create_secret('<same WEBHOOK_SECRET as in .env>', 'spots_webhook_secret');
   end $$;
   ```
   To change one later: `select vault.update_secret(id, '<new value>') from vault.secrets where name = 'spots_webhook_secret';`
5. **Edge Function** (Supabase CLI: `brew install supabase/tap/supabase`, then `supabase login`):
   ```
   supabase secrets set --project-ref <project-ref> --env-file supabase/functions/.env
   supabase functions deploy send-push --project-ref <project-ref> --no-verify-jwt
   ```
   (`--no-verify-jwt` because the function checks its own `x-webhook-secret` header and rejects everything else.)

### When something doesn't arrive
- **Bell empty too** → the database didn't create it: check the SQL (e.g. `select * from notifications order by created_at desc limit 20;`).
- **In the bell but no push** → `select * from net._http_response order by created desc limit 20;` shows what the
  function answered; Supabase → **Edge Functions → send-push → Logs** shows the details. 401 = the Vault secret and
  `WEBHOOK_SECRET` don't match. No rows at all = pg_net not enabled or the Vault secrets are missing.
- **window_open / reminder missing** → `select * from cron.job_run_details order by start_time desc limit 20;`
- **iPhone gets nothing** → it must be opened from the Home Screen icon, and Settings → Notifications → Spots must be allowed.

## How it's built
- Joining, passing and dropping out run as database functions (`join_plan`, `pass_plan`, `leave_plan`) that lock the plan row while counting spots, so two people can't grab the last spot at once.
- Row Level Security: you only see crews you're in, plans in those crews (after the first-dibs window unless you're on the list), and names of people who share a crew with you. Nobody can write to the roster directly. People search (`search_users`) only works when logged in and returns just id, username and display name; adding someone (`add_to_crew`) requires being in that crew.
- After changing `app.js`, `styles.css` or `config.js`, bump the `?v=` numbers in `index.html` so phones load the new files.
- **Editing a plan** (host only, **Edit** on the card) goes through `edit_plan()`: crew and first dibs stay fixed, spots can't go below who's going (extra spots promote the waitlist), and a new time or place notifies everyone. Direct table updates only allow cancelling, so the notification flags can't be reset.

## Known limits (prototype)
- No self-serve "forgot password": you reset passwords with the script above.
- Free Supabase projects pause after a week without activity; the **Keep Supabase awake** action pings it every 3 days.
