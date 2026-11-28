# Spots ⛳

Post a plan (tee time, run, dinner) with a set number of spots. Your crew grabs them from the site or a texted link: no app to install, just a username and password.

- **Accounts**: log in with a username and password, on any device. Usernames show as `@alexis`.
- **Crews**: the people you invite from (golf circle, run club, family). Search for people by username or name and add them, or share the crew's invite link.
- **First dibs**: pick a few people who see a plan first; the rest of the crew sees it when the window ends.
- **Auto-close**: when the spots are full the plan shows *Filled*; anyone after that goes on the waitlist.
- **Waitlist**: if someone drops out, the first person on the waitlist moves up automatically.
- **Share**: every plan has a Share button that opens the phone's share sheet (or copies the link) to text it.
- Swipe right to join, left to pass. Updates arrive live.

It's a static site on GitHub Pages with Supabase as the database (same setup as Run Inc).
Files: `index.html`, `styles.css`, `app.js`, `config.js` (Supabase URL/key) and `schema.sql`.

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

## How it's built
- Joining, passing and dropping out run as database functions (`join_plan`, `pass_plan`, `leave_plan`) that lock the plan row while counting spots, so two people can't grab the last spot at once.
- Row Level Security: you only see crews you're in, plans in those crews (after the first-dibs window unless you're on the list), and names of people who share a crew with you. Nobody can write to the roster directly. People search (`search_users`) only works when logged in and returns just id, username and display name; adding someone (`add_to_crew`) requires being in that crew.
- After changing `app.js`, `styles.css` or `config.js`, bump the `?v=` numbers in `index.html` so phones load the new files.

## Known limits (prototype)
- No self-serve "forgot password": you reset passwords with the script above.
- No notifications yet. People find out from the link you text; push or SMS would come later.
- Free Supabase projects pause after a week without activity; the **Keep Supabase awake** action pings it every 3 days.
