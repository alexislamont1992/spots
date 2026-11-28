-- Spots — Supabase schema
-- Paste into Supabase → SQL Editor → New query → Run. Safe to re-run.
-- Requires: Authentication → Sign In / Providers → Email → "Confirm email" turned OFF
-- (logins use hidden username@spots.app emails that can't receive mail).

-- ---------- Tables ----------
create table if not exists public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  name       text not null check (char_length(name) between 1 and 40),
  created_at timestamptz not null default now()
);
-- Username = the part before "@spots.app" in the account's login email (see profiles_set_username).
-- Null for old anonymous accounts until they create a real account.
alter table public.profiles add column if not exists username text unique;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'profiles_username_format') then
    alter table public.profiles add constraint profiles_username_format
      check (username is null or username ~ '^[a-z0-9_]{3,20}$');
  end if;
end $$;

create table if not exists public.crews (
  id          uuid primary key default gen_random_uuid(),
  name        text not null check (char_length(name) between 1 and 50),
  invite_code text not null unique default substr(replace(gen_random_uuid()::text, '-', ''), 1, 10),
  created_by  uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at  timestamptz not null default now()
);

create table if not exists public.crew_members (
  crew_id   uuid not null references public.crews(id) on delete cascade,
  user_id   uuid not null references auth.users(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (crew_id, user_id)
);

create table if not exists public.plans (
  id          uuid primary key default gen_random_uuid(),
  crew_id     uuid not null references public.crews(id) on delete cascade,
  host        uuid not null default auth.uid() references auth.users(id) on delete cascade,
  activity    text not null default 'Golf' check (activity in ('Golf','Run','Dinner','Other')),
  title       text not null check (char_length(title) between 1 and 80),
  place       text check (place is null or char_length(place) <= 80),
  note        text check (note is null or char_length(note) <= 240),
  starts_at   timestamptz not null,
  spots       int not null check (spots between 2 and 20),
  core        uuid[] not null default '{}',          -- people with first dibs
  open_all_at timestamptz not null default now(),    -- when everyone else in the crew can see it
  cancelled   boolean not null default false,
  created_at  timestamptz not null default now()
);
create index if not exists plans_crew_starts_idx on public.plans (crew_id, starts_at);
-- Notifications: the host's time zone (so "Sat 8:10am" reads right) and "already sent" flags
-- for the scheduled ones. Existing plans count as already notified; new plans start false.
alter table public.plans add column if not exists tz text not null default 'UTC';
alter table public.plans add column if not exists window_notified boolean not null default true;
alter table public.plans add column if not exists reminder_sent   boolean not null default true;
alter table public.plans alter column window_notified set default false;
alter table public.plans alter column reminder_sent   set default false;

create table if not exists public.plan_members (
  plan_id    uuid not null references public.plans(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  status     text not null check (status in ('going','waitlist','passed')),
  updated_at timestamptz not null default now(),       -- waitlist order
  primary key (plan_id, user_id)
);

-- In-app notifications (the bell). Rows are only ever created by the database functions below.
create table if not exists public.notifications (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users(id) on delete cascade,
  kind       text not null,
  plan_id    uuid references public.plans(id) on delete cascade,
  crew_id    uuid references public.crews(id) on delete cascade,
  title      text not null,
  body       text,
  url        text,                                     -- relative to the site, e.g. ?plan=<id>
  read_at    timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists notifications_user_idx on public.notifications (user_id, created_at desc);
alter table public.notifications drop constraint if exists notifications_kind_check;
alter table public.notifications add constraint notifications_kind_check check (kind in
  ('new_plan','window_open','joined','dropped','filled','promoted','cancelled','reminder','updated'));

-- Web push: one row per device that turned notifications on.
create table if not exists public.push_subscriptions (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  endpoint   text not null unique,
  p256dh     text not null,
  auth       text not null,
  created_at timestamptz not null default now()
);
create index if not exists push_subscriptions_user_idx on public.push_subscriptions (user_id);

-- ---------- Helpers (security definer = run as owner, bypass RLS safely) ----------
create or replace function public.is_crew_member(c uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from crew_members where crew_id = c and user_id = auth.uid());
$$;

create or replace function public.shares_crew(u uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from crew_members a join crew_members b on a.crew_id = b.crew_id
    where a.user_id = auth.uid() and b.user_id = u);
$$;

create or replace function public.can_see_plan(p uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from plans pl
    where pl.id = p and is_crew_member(pl.crew_id)
      and (pl.host = auth.uid() or auth.uid() = any(pl.core) or now() >= pl.open_all_at));
$$;

-- ---------- Notifications ----------
-- "18 holes, Sat 8:10am" in the host's time zone.
create or replace function public.plan_line(pl public.plans) returns text
language sql stable set search_path = public as $$
  select pl.title || ', ' || to_char(pl.starts_at at time zone pl.tz, 'Dy FMHH12:MIam');
$$;

create or replace function public.spots_notify(u uuid, k text, pl public.plans, t text, b text) returns void
language sql security definer set search_path = public as $$
  insert into notifications (user_id, kind, plan_id, crew_id, title, body, url)
  values (u, k, pl.id, pl.crew_id, t, b, '?plan=' || pl.id);
$$;

create or replace function public.spots_left_text(pl public.plans) returns text
language sql stable security definer set search_path = public as $$
  select case when n <= 0 then 'full, waitlist open' when n = 1 then '1 spot left' else n || ' spots left' end
  from (select pl.spots - count(*)::int as n from plan_members where plan_id = pl.id and status = 'going') x;
$$;

-- Before a plan is saved: valid time zone, and whether the "open to everyone" moment has already passed.
create or replace function public.plans_prepare() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.tz is null or not exists (select 1 from pg_timezone_names where name = new.tz) then new.tz := 'UTC'; end if;
  new.window_notified := new.open_all_at <= now() + interval '2 minutes';   -- no first-dibs window
  new.reminder_sent := false;
  return new;
end $$;
drop trigger if exists plans_prepare on public.plans;
create trigger plans_prepare before insert on public.plans
  for each row execute function public.plans_prepare();

-- new_plan: whoever can already see it (first-dibs people, or the whole crew when there's no window).
create or replace function public.plans_notify_new() returns trigger
language plpgsql security definer set search_path = public as $$
declare host_name text;
begin
  select name into host_name from profiles where id = new.host;
  insert into notifications (user_id, kind, plan_id, crew_id, title, body, url)
  select m.user_id, 'new_plan', new.id, new.crew_id,
         coalesce(host_name, 'Someone') || case when new.window_notified then ' posted a plan' else ' gave you first dibs' end,
         plan_line(new) || ' · ' || (new.spots - 1) || case when new.spots - 1 = 1 then ' spot' else ' spots' end || ' open',
         '?plan=' || new.id
  from crew_members m
  where m.crew_id = new.crew_id and m.user_id <> new.host
    and (new.window_notified or m.user_id = any(new.core));
  return new;
end $$;
drop trigger if exists plans_notify_new on public.plans;
create trigger plans_notify_new after insert on public.plans
  for each row execute function public.plans_notify_new();

-- cancelled: everyone going or on the waitlist.
create or replace function public.plans_notify_cancel() returns trigger
language plpgsql security definer set search_path = public as $$
declare host_name text;
begin
  if old.cancelled or not new.cancelled then return new; end if;
  select name into host_name from profiles where id = new.host;
  insert into notifications (user_id, kind, plan_id, crew_id, title, body, url)
  select pm.user_id, 'cancelled', new.id, new.crew_id, 'Cancelled: ' || new.title,
         coalesce(host_name, 'The host') || ' cancelled ' || plan_line(new), '?plan=' || new.id
  from plan_members pm
  where pm.plan_id = new.id and pm.status in ('going','waitlist') and pm.user_id <> new.host;
  return new;
end $$;
drop trigger if exists plans_notify_cancel on public.plans;
create trigger plans_notify_cancel after update of cancelled on public.plans
  for each row execute function public.plans_notify_cancel();

-- Every 5 minutes (pg_cron): window_open and reminder notifications, each sent once per plan.
create or replace function public.spots_tick() returns void
language plpgsql security definer set search_path = public as $$
declare pl plans; host_name text;
begin
  for pl in select * from plans where not window_notified and open_all_at <= now() for update skip locked loop
    if not pl.cancelled and pl.starts_at > now() then
      select name into host_name from profiles where id = pl.host;
      insert into notifications (user_id, kind, plan_id, crew_id, title, body, url)
      select m.user_id, 'window_open', pl.id, pl.crew_id,
             'Open to the crew: ' || coalesce(host_name, 'someone') || '''s plan',
             plan_line(pl) || ' · ' || spots_left_text(pl), '?plan=' || pl.id
      from crew_members m
      where m.crew_id = pl.crew_id and m.user_id <> pl.host and not (m.user_id = any(pl.core))
        and not exists (select 1 from plan_members x where x.plan_id = pl.id and x.user_id = m.user_id);
    end if;
    update plans set window_notified = true where id = pl.id;
  end loop;

  for pl in select * from plans
            where not reminder_sent and not cancelled and starts_at > now() and starts_at <= now() + interval '2 hours'
            for update skip locked loop
    insert into notifications (user_id, kind, plan_id, crew_id, title, body, url)
    select pm.user_id, 'reminder', pl.id, pl.crew_id, 'Starting soon: ' || pl.title,
           plan_line(pl) || coalesce(' · ' || pl.place, ''), '?plan=' || pl.id
    from plan_members pm where pm.plan_id = pl.id and pm.status = 'going';
    update plans set reminder_sent = true where id = pl.id;
  end loop;

  delete from notifications where created_at < now() - interval '60 days';
end $$;

-- Each new notification row is sent as a web push by the send-push Edge Function.
-- The function URL and shared secret live in Supabase Vault (see README), never in this file.
-- If pg_net or the secrets aren't set up, notifications still appear in the app's bell.
create or replace function public.notifications_push() returns trigger
language plpgsql security definer set search_path = public as $$
declare fn_url text; secret text;
begin
  if not exists (select 1 from pg_extension where extname = 'pg_net') then return new; end if;
  begin
    select max(decrypted_secret) filter (where name = 'spots_push_url'),
           max(decrypted_secret) filter (where name = 'spots_webhook_secret')
      into fn_url, secret
      from vault.decrypted_secrets where name in ('spots_push_url', 'spots_webhook_secret');
    if fn_url is null or secret is null then return new; end if;
    perform net.http_post(
      url     := fn_url,
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-webhook-secret', secret),
      body    := jsonb_build_object('id', new.id));
  exception when others then
    raise warning 'push not queued for notification %: %', new.id, sqlerrm;   -- never block the action
  end;
  return new;
end $$;
drop trigger if exists notifications_push on public.notifications;
create trigger notifications_push after insert on public.notifications
  for each row execute function public.notifications_push();

-- The username always comes from the login email, never from what the browser sends,
-- so nobody can take or fake someone else's @username by editing their profile.
create or replace function public.profiles_set_username() returns trigger
language plpgsql security definer set search_path = public as $$
declare e text;
begin
  select lower(email) into e from auth.users where id = new.id;
  if e like '%@spots.app' and split_part(e, '@', 1) ~ '^[a-z0-9_]{3,20}$' then
    new.username := split_part(e, '@', 1);
  else
    new.username := null;
  end if;
  return new;
end $$;
drop trigger if exists profiles_set_username on public.profiles;
create trigger profiles_set_username before insert or update on public.profiles
  for each row execute function public.profiles_set_username();
-- Fill usernames for accounts that already exist (no-op when nothing changed).
update public.profiles p set name = p.name
  from auth.users u
  where u.id = p.id and p.username is distinct from
    case when lower(u.email) like '%@spots.app' and split_part(lower(u.email), '@', 1) ~ '^[a-z0-9_]{3,20}$'
         then split_part(lower(u.email), '@', 1) end;

-- Crew creator becomes a member; plan host is automatically "going".
create or replace function public.crews_add_creator() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into crew_members (crew_id, user_id) values (new.id, new.created_by) on conflict do nothing;
  return new;
end $$;
drop trigger if exists crews_add_creator on public.crews;
create trigger crews_add_creator after insert on public.crews
  for each row execute function public.crews_add_creator();

create or replace function public.plans_add_host() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into plan_members (plan_id, user_id, status) values (new.id, new.host, 'going') on conflict do nothing;
  return new;
end $$;
drop trigger if exists plans_add_host on public.plans;
create trigger plans_add_host after insert on public.plans
  for each row execute function public.plans_add_host();

-- ---------- Actions (atomic: the plan row is locked while spots are counted) ----------
create or replace function public.crew_name_by_code(code text) returns text
language sql stable security definer set search_path = public as $$
  select name from crews where invite_code = code;
$$;

create or replace function public.join_crew(code text) returns uuid
language plpgsql security definer set search_path = public as $$
declare c uuid;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select id into c from crews where invite_code = code;
  if c is null then raise exception 'invite not found'; end if;
  insert into crew_members (crew_id, user_id) values (c, auth.uid()) on conflict do nothing;
  return c;
end $$;

create or replace function public.join_plan(p uuid) returns text
language plpgsql security definer set search_path = public as $$
declare pl plans; n int; cur text; st text; me_name text;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select * into pl from plans where id = p for update;
  if not found or pl.cancelled then return 'gone'; end if;
  if not can_see_plan(p) then return 'locked'; end if;
  if pl.starts_at < now() then return 'past'; end if;
  select status into cur from plan_members where plan_id = p and user_id = auth.uid();
  if cur in ('going','waitlist') then return cur; end if;
  select count(*) into n from plan_members where plan_id = p and status = 'going';
  st := case when n < pl.spots then 'going' else 'waitlist' end;
  insert into plan_members (plan_id, user_id, status, updated_at) values (p, auth.uid(), st, now())
    on conflict (plan_id, user_id) do update set status = excluded.status, updated_at = now();
  -- joined / filled → host
  if pl.host <> auth.uid() then
    select coalesce(name, 'Someone') into me_name from profiles where id = auth.uid();
    perform spots_notify(pl.host, 'joined', pl,
      coalesce(me_name, 'Someone') || case when st = 'going' then ' joined' else ' joined the waitlist' end,
      plan_line(pl));
    if st = 'going' and n + 1 >= pl.spots then
      perform spots_notify(pl.host, 'filled', pl, 'Your plan is full', plan_line(pl));
    end if;
  end if;
  return st;
end $$;

create or replace function public.pass_plan(p uuid) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not can_see_plan(p) then return 'locked'; end if;
  insert into plan_members (plan_id, user_id, status) values (p, auth.uid(), 'passed')
    on conflict (plan_id, user_id) do nothing;
  return 'passed';
end $$;

create or replace function public.leave_plan(p uuid) returns text
language plpgsql security definer set search_path = public as $$
declare pl plans; was text; nxt uuid; me_name text; nxt_name text;
begin
  select * into pl from plans where id = p for update;
  if not found then return 'gone'; end if;
  if pl.host = auth.uid() then raise exception 'host cannot leave, cancel the plan instead'; end if;
  delete from plan_members where plan_id = p and user_id = auth.uid() returning status into was;
  if was = 'going' then
    select user_id into nxt from plan_members
      where plan_id = p and status = 'waitlist' order by updated_at limit 1;
    if nxt is not null then
      update plan_members set status = 'going', updated_at = now() where plan_id = p and user_id = nxt;
    end if;
    -- dropped → host; promoted → the person who moved up
    if not pl.cancelled and pl.starts_at > now() then
      select name into me_name from profiles where id = auth.uid();
      select name into nxt_name from profiles where id = nxt;
      perform spots_notify(pl.host, 'dropped', pl, coalesce(me_name, 'Someone') || ' dropped out',
        plan_line(pl) || ' · ' || case when nxt is not null
          then coalesce(nxt_name, 'Someone') || ' moved up from the waitlist' else '1 spot open' end);
      if nxt is not null then
        perform spots_notify(nxt, 'promoted', pl, 'You''re in! A spot opened up', plan_line(pl));
      end if;
    end if;
    if nxt is not null then return 'promoted'; end if;
  end if;
  return coalesce(was, 'none');
end $$;

-- Host edits a posted plan. Crew and first dibs stay fixed. Spots can't drop below who's going;
-- extra spots go to the waitlist in order. A new time re-arms the 2-hour reminder.
-- Everyone going or waitlisted hears about a new time or place.
create or replace function public.edit_plan(p uuid, new_activity text, new_title text, new_place text,
  new_note text, new_starts_at timestamptz, new_spots int) returns text
language plpgsql security definer set search_path = public as $$
declare pl plans; upd plans; n int; nxt uuid; moved boolean; host_name text;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  select * into pl from plans where id = p for update;
  if not found or pl.cancelled then return 'gone'; end if;
  if pl.host <> auth.uid() then raise exception 'only the host can edit this plan'; end if;
  if pl.starts_at < now() then return 'past'; end if;
  if new_starts_at is null or new_starts_at < now() then raise exception 'pick a time in the future'; end if;
  select count(*) into n from plan_members where plan_id = p and status = 'going';
  if new_spots is null or new_spots < greatest(2, n) then
    raise exception '% already going, so it needs at least % spots', n, greatest(2, n);
  end if;
  update plans set
    activity = coalesce(new_activity, activity), title = trim(new_title),
    place = nullif(trim(coalesce(new_place, '')), ''), note = nullif(trim(coalesce(new_note, '')), ''),
    starts_at = new_starts_at, spots = new_spots,
    reminder_sent = case when new_starts_at = pl.starts_at then reminder_sent else false end
  where id = p returning * into upd;

  -- More spots than people going: move people up from the waitlist, first come first served.
  loop
    exit when n >= upd.spots;
    select user_id into nxt from plan_members where plan_id = p and status = 'waitlist' order by updated_at limit 1;
    exit when nxt is null;
    update plan_members set status = 'going', updated_at = now() where plan_id = p and user_id = nxt;
    perform spots_notify(nxt, 'promoted', upd, 'You''re in! A spot opened up', plan_line(upd));
    n := n + 1;
  end loop;

  moved := upd.starts_at is distinct from pl.starts_at or upd.place is distinct from pl.place;
  if moved then
    select name into host_name from profiles where id = pl.host;
    insert into notifications (user_id, kind, plan_id, crew_id, title, body, url)
    select pm.user_id, 'updated', p, upd.crew_id, 'Plan changed: ' || upd.title,
           'Now ' || plan_line(upd) || coalesce(' · ' || upd.place, ''), '?plan=' || p
    from plan_members pm
    where pm.plan_id = p and pm.status in ('going','waitlist') and pm.user_id <> pl.host;
    return 'notified';
  end if;
  return 'saved';
end $$;

-- ---------- Accounts and people search ----------
-- Callable while logged out (the sign-up form checks as you type).
create or replace function public.is_username_available(u text) returns boolean
language sql stable security definer set search_path = public as $$
  select lower(coalesce(u, '')) ~ '^[a-z0-9_]{3,20}$'
    and not exists (select 1 from auth.users where lower(email) = lower(u) || '@spots.app')
    and not exists (select 1 from profiles where username = lower(u));
$$;

-- Signed-in only. Returns just id, username and display name; never emails or anything else.
create or replace function public.search_users(q text)
returns table (id uuid, username text, name text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare s text;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  s := lower(trim(leading '@' from trim(coalesce(q, ''))));
  if char_length(s) < 2 then return; end if;
  s := replace(replace(replace(s, '\', '\\'), '%', '\%'), '_', '\_');   -- treat % and _ literally
  return query
    select p.id, p.username, p.name from profiles p
    where p.username is not null and p.id <> auth.uid()
      and (p.username like s || '%' or p.name ilike '%' || s || '%')
    order by (p.username like s || '%') desc, p.username
    limit 20;
end $$;

-- Any member of a crew can add someone to it (same trust level as sharing its invite link).
create or replace function public.add_to_crew(c uuid, u uuid) returns text
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if not is_crew_member(c) then raise exception 'you are not in this crew'; end if;
  if not exists (select 1 from profiles where id = u and username is not null) then
    raise exception 'user not found';
  end if;
  insert into crew_members (crew_id, user_id) values (c, u) on conflict do nothing;
  return case when found then 'added' else 'already' end;
end $$;

revoke execute on function public.join_crew(text), public.join_plan(uuid), public.pass_plan(uuid),
  public.leave_plan(uuid), public.search_users(text), public.add_to_crew(uuid, uuid),
  public.edit_plan(uuid, text, text, text, text, timestamptz, int) from anon, public;
grant execute on function public.join_crew(text), public.join_plan(uuid), public.pass_plan(uuid),
  public.leave_plan(uuid), public.crew_name_by_code(text), public.search_users(text),
  public.add_to_crew(uuid, uuid), public.is_username_available(text),
  public.edit_plan(uuid, text, text, text, text, timestamptz, int) to authenticated;
grant execute on function public.crew_name_by_code(text), public.is_username_available(text) to anon;
-- Internal notification functions: the database calls these, never the browser.
revoke execute on function public.spots_notify(uuid, text, public.plans, text, text), public.spots_tick(),
  public.plan_line(public.plans), public.spots_left_text(public.plans) from anon, authenticated, public;

-- ---------- Row Level Security ----------
alter table public.profiles     enable row level security;
alter table public.crews        enable row level security;
alter table public.crew_members enable row level security;
alter table public.plans        enable row level security;
alter table public.plan_members enable row level security;
alter table public.notifications enable row level security;
alter table public.push_subscriptions enable row level security;

drop policy if exists "profiles read"   on public.profiles;
drop policy if exists "profiles insert" on public.profiles;
drop policy if exists "profiles update" on public.profiles;
create policy "profiles read"   on public.profiles for select to authenticated using (id = auth.uid() or shares_crew(id));
create policy "profiles insert" on public.profiles for insert to authenticated with check (id = auth.uid());
create policy "profiles update" on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists "crews read"   on public.crews;
drop policy if exists "crews insert" on public.crews;
drop policy if exists "crews update" on public.crews;
drop policy if exists "crews delete" on public.crews;
create policy "crews read"   on public.crews for select to authenticated using (created_by = auth.uid() or is_crew_member(id));
create policy "crews insert" on public.crews for insert to authenticated with check (created_by = auth.uid());
create policy "crews update" on public.crews for update to authenticated using (created_by = auth.uid()) with check (created_by = auth.uid());
create policy "crews delete" on public.crews for delete to authenticated using (created_by = auth.uid());

drop policy if exists "crew members read"  on public.crew_members;
drop policy if exists "crew members leave" on public.crew_members;
create policy "crew members read"  on public.crew_members for select to authenticated using (is_crew_member(crew_id));
create policy "crew members leave" on public.crew_members for delete to authenticated using (user_id = auth.uid());

drop policy if exists "plans read"   on public.plans;
drop policy if exists "plans insert" on public.plans;
drop policy if exists "plans update" on public.plans;
drop policy if exists "plans delete" on public.plans;
create policy "plans read" on public.plans for select to authenticated
  using (is_crew_member(crew_id) and (host = auth.uid() or auth.uid() = any(core) or now() >= open_all_at));
create policy "plans insert" on public.plans for insert to authenticated
  with check (host = auth.uid() and is_crew_member(crew_id));
create policy "plans update" on public.plans for update to authenticated using (host = auth.uid()) with check (host = auth.uid());
create policy "plans delete" on public.plans for delete to authenticated using (host = auth.uid());

drop policy if exists "plan members read" on public.plan_members;
create policy "plan members read" on public.plan_members for select to authenticated using (can_see_plan(plan_id));
-- No direct writes to plan_members: joining, passing and leaving go through the functions above.

drop policy if exists "notifications read"      on public.notifications;
drop policy if exists "notifications mark read" on public.notifications;
create policy "notifications read"      on public.notifications for select to authenticated using (user_id = auth.uid());
create policy "notifications mark read" on public.notifications for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
-- No insert policy: notifications are only created by the database functions above.

drop policy if exists "push subs read"   on public.push_subscriptions;
drop policy if exists "push subs insert" on public.push_subscriptions;
drop policy if exists "push subs update" on public.push_subscriptions;
drop policy if exists "push subs delete" on public.push_subscriptions;
create policy "push subs read"   on public.push_subscriptions for select to authenticated using (user_id = auth.uid());
create policy "push subs insert" on public.push_subscriptions for insert to authenticated with check (user_id = auth.uid());
create policy "push subs update" on public.push_subscriptions for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());   -- re-saving the same device
create policy "push subs delete" on public.push_subscriptions for delete to authenticated using (user_id = auth.uid());

grant select, insert, update, delete on public.profiles, public.crews, public.plans to authenticated;
-- Direct updates: hosts may only cancel. Edits go through edit_plan(), so first dibs and the
-- "already notified" flags can't be tampered with.
revoke update on public.plans from authenticated;
grant update (cancelled) on public.plans to authenticated;
grant select, delete on public.crew_members to authenticated;
grant select on public.plan_members to authenticated;
revoke all on public.notifications from anon, authenticated;
grant select on public.notifications to authenticated;
grant update (read_at) on public.notifications to authenticated;
revoke all on public.push_subscriptions from anon, authenticated;
grant select, insert, update, delete on public.push_subscriptions to authenticated;
-- Server side only (send-push Edge Function, scripts/reset-password.mjs). This project doesn't
-- grant service_role on new tables automatically, so say exactly what it needs.
grant select on public.notifications to service_role;
grant select, delete on public.push_subscriptions to service_role;
grant select on public.profiles to service_role;

-- ---------- Realtime ----------
do $$
declare t text;
begin
  foreach t in array array['plans','plan_members','crew_members','notifications'] loop
    if not exists (select 1 from pg_publication_tables
                   where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- ---------- Scheduled notifications (pg_cron) ----------
-- Needs Database → Extensions → pg_cron enabled. Re-running updates the same job.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('spots-tick', '*/5 * * * *', 'select public.spots_tick()');
  else
    raise notice 'pg_cron is not enabled yet: window_open and reminder notifications will not be sent.';
  end if;
end $$;
