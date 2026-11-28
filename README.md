# Spots ⛳

Post a plan (tee time, run, dinner) with a set number of spots. Your crew grabs them from a texted link: no app, no account, just their first name.

- **Crews**: the people you invite from (golf circle, run club, family). Share a crew's invite link once.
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
2. **Authentication → Sign In / Providers** → turn on **Allow anonymous sign-ins** → Save.
   (This is what lets friends join with just a name.)
3. **SQL Editor → New query** → paste all of `schema.sql` → **Run**. Safe to re-run after changes.
4. **Project Settings → API** (or **Connect**) → copy the **Project URL** and the **anon / publishable** key into `config.js`
   and into `.github/workflows/keep-supabase-awake.yml`.
   ⚠️ Never use the `service_role` / secret key.

### 2. GitHub Pages
1. Push this folder to a public repo named `spots`.
2. Repo **Settings → Pages**: Source = *Deploy from a branch*, Branch = `main`, folder `/ (root)` → Save.
3. After a minute it's live at `https://<your-username>.github.io/spots/`.

### 3. Try it
1. Open the site, enter your name, tap **Crews** → create *Golf buddies* → **Invite** → text the link.
2. **+ New plan** → pick the crew, time, spots, and optionally first dibs.

## How it's built
- Joining, passing and dropping out run as database functions (`join_plan`, `pass_plan`, `leave_plan`) that lock the plan row while counting spots, so two people can't grab the last spot at once.
- Row Level Security: you only see crews you're in, plans in those crews (after the first-dibs window unless you're on the list), and names of people who share a crew with you. Nobody can write to the roster directly.
- After changing `app.js`, `styles.css` or `config.js`, bump the `?v=` numbers in `index.html` so phones load the new files.

## Known limits (prototype)
- Identity lives in the browser: a new phone or a cleared browser means a new "you". Linking an email for sign-in on other devices is the next step.
- No notifications yet. People find out from the link you text; push or SMS would come later.
- Free Supabase projects pause after a week without activity; the **Keep Supabase awake** action pings it every 3 days.
