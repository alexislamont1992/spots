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

create table if not exists public.plan_members (
  plan_id    uuid not null references public.plans(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  status     text not null check (status in ('going','waitlist','passed')),
  updated_at timestamptz not null default now(),       -- waitlist order
  primary key (plan_id, user_id)
);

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
declare pl plans; n int; cur text; st text;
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
declare pl plans; was text; nxt uuid;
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
      return 'promoted';
    end if;
  end if;
  return coalesce(was, 'none');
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
  public.leave_plan(uuid), public.search_users(text), public.add_to_crew(uuid, uuid) from anon, public;
grant execute on function public.join_crew(text), public.join_plan(uuid), public.pass_plan(uuid),
  public.leave_plan(uuid), public.crew_name_by_code(text), public.search_users(text),
  public.add_to_crew(uuid, uuid), public.is_username_available(text) to authenticated;
grant execute on function public.crew_name_by_code(text), public.is_username_available(text) to anon;

-- ---------- Row Level Security ----------
alter table public.profiles     enable row level security;
alter table public.crews        enable row level security;
alter table public.crew_members enable row level security;
alter table public.plans        enable row level security;
alter table public.plan_members enable row level security;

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

grant select, insert, update, delete on public.profiles, public.crews, public.plans to authenticated;
grant select, delete on public.crew_members to authenticated;
grant select on public.plan_members to authenticated;

-- ---------- Realtime ----------
do $$
declare t text;
begin
  foreach t in array array['plans','plan_members','crew_members'] loop
    if not exists (select 1 from pg_publication_tables
                   where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;
