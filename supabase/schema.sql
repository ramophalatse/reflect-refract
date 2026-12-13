-- Reflect & Refract pre-work: storage and report.
-- Tables live in the private schema "rr", which the Data API does not expose.
-- The page reaches them only through the three functions below, each of
-- which checks a personal link token or the facilitator key.
--
-- Anonymity:
-- * rr.done records that a link was used, and when (team progress).
-- * Answers sit in rr.pool: one row holding a shuffled array, with no token
--   and no timestamp, reshuffled on every write, so row order and
--   transaction ids cannot tie an answer to a done record.
-- * The report (rr_state with the facilitator key) returns answers only
--   once everyone has submitted or the due date has passed. Existing answers
--   become final at that point. Unused links can still submit once.
-- * Links carry neutral labels (Link 1..n).

create extension if not exists pgcrypto with schema extensions;

create schema if not exists rr;
revoke all on schema rr from public, anon, authenticated;

create table if not exists rr.settings (
  id          int primary key default 1 check (id = 1),
  team_size   int not null default 6 check (team_size between 1 and 20),
  due         date,
  commitments jsonb not null default '[]'::jsonb,
  admin_hash  text not null
);

create table if not exists rr.roster (
  token text primary key check (length(token) >= 16),
  label text not null
);

create table if not exists rr.done (
  token text primary key references rr.roster(token) on delete cascade,
  at    timestamptz not null default now()
);

-- items: [{ rid, h (bcrypt of the sender's update key), a (answers) }, ...]
create table if not exists rr.pool (
  id    int primary key default 1 check (id = 1),
  items jsonb not null default '[]'::jsonb
);
insert into rr.pool (id, items) values (1, '[]'::jsonb) on conflict (id) do nothing;

alter table rr.settings enable row level security;
alter table rr.roster   enable row level security;
alter table rr.done     enable row level security;
alter table rr.pool     enable row level security;

create or replace function rr.report_open(p_due date, p_team_size int, p_submitted int)
returns boolean
language sql
volatile
set search_path = ''
as $$
  select p_submitted >= p_team_size
    or coalesce((clock_timestamp() at time zone 'Africa/Johannesburg')::date > p_due, false);
$$;

create or replace function public.rr_state(p_token text default null, p_admin text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  s rr.settings;
  is_admin boolean;
  is_member boolean;
  n_done int;
  is_open boolean;
begin
  -- Wait for any accepted submission or settings change before opening the report.
  select * into s from rr.settings where id = 1 for share;
  is_admin  := p_admin is not null and s.admin_hash = extensions.crypt(p_admin, s.admin_hash);
  is_member := p_token is not null and exists (select 1 from rr.roster where token = p_token);
  if not (is_admin or is_member) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  select count(*) into n_done from rr.done;
  is_open := rr.report_open(s.due, s.team_size, n_done);
  return jsonb_build_object(
    'admin', is_admin,
    'teamSize', s.team_size,
    'due', s.due,
    'commitments', s.commitments,
    'done', coalesce((select jsonb_agg(round(extract(epoch from d.at) * 1000) order by d.at) from rr.done d), '[]'::jsonb),
    'me', is_member and exists (select 1 from rr.done where token = p_token),
    'open', is_open,
    'responses', case when is_admin and is_open then
      coalesce((select jsonb_agg(e->'a' order by md5(e->>'rid')) from rr.pool p, jsonb_array_elements(p.items) e where p.id = 1), '[]'::jsonb) end
  );
end;
$$;

create or replace function public.rr_submit(p_token text, p_rid uuid, p_secret text, p_a jsonb)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  s rr.settings;
  n_done int;
  v jsonb;
  el jsonb;
  nv jsonb;
begin
  if p_token is null or not exists (select 1 from rr.roster where token = p_token) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if p_rid is null or length(coalesce(p_secret, '')) < 16
     or p_a is null or jsonb_typeof(p_a) <> 'object' or length(p_a::text) > 20000 then
    raise exception 'bad_input' using errcode = '22023';
  end if;

  -- Serialise submissions and settings changes with each other and report reads.
  select * into strict s from rr.settings where id = 1 for update;
  select items into v from rr.pool where id = 1 for update;
  select e into el from jsonb_array_elements(v) e where e->>'rid' = p_rid::text;

  if el is not null then
    if el->>'h' <> extensions.crypt(p_secret, el->>'h') then
      raise exception 'not_allowed' using errcode = '42501';
    end if;
    select count(*) into n_done from rr.done;
    if rr.report_open(s.due, s.team_size, n_done) then
      raise exception 'collection_closed' using errcode = 'P0001';
    end if;
    select jsonb_agg(case when e->>'rid' = p_rid::text then jsonb_set(e, '{a}', p_a) else e end) into nv
      from jsonb_array_elements(v) e;
  else
    if exists (select 1 from rr.done where token = p_token) then
      raise exception 'already_submitted' using errcode = 'P0001';
    end if;
    nv := v || jsonb_build_array(jsonb_build_object('rid', p_rid::text, 'h', extensions.crypt(p_secret, extensions.gen_salt('bf')), 'a', p_a));
    insert into rr.done (token) values (p_token);
  end if;

  update rr.pool
     set items = (select coalesce(jsonb_agg(e order by random()), '[]'::jsonb) from jsonb_array_elements(nv) e)
   where id = 1;
end;
$$;

create or replace function public.rr_save_settings(p_admin text, p_team_size int, p_due date, p_commitments jsonb)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  s rr.settings;
  n_done int;
  next_size int := greatest(1, least(20, coalesce(p_team_size, 6)));
begin
  select * into s from rr.settings where id = 1 for update;
  if not found or p_admin is null or s.admin_hash <> extensions.crypt(p_admin, s.admin_hash) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if jsonb_typeof(p_commitments) <> 'array' or jsonb_array_length(p_commitments) > 30 or length(p_commitments::text) > 20000 then
    raise exception 'bad_input' using errcode = '22023';
  end if;
  if next_size <> s.team_size or p_due is distinct from s.due then
    select count(*) into n_done from rr.done;
    if rr.report_open(s.due, s.team_size, n_done) then
      raise exception 'collection_closed' using errcode = 'P0001';
    end if;
  end if;
  update rr.settings
     set team_size = next_size,
         due = p_due,
         commitments = p_commitments
   where id = 1;
end;
$$;

revoke all on function public.rr_state(text, text) from public;
revoke all on function public.rr_submit(text, uuid, text, jsonb) from public;
revoke all on function public.rr_save_settings(text, int, date, jsonb) from public;
grant execute on function public.rr_state(text, text) to anon, authenticated;
grant execute on function public.rr_submit(text, uuid, text, jsonb) to anon, authenticated;
grant execute on function public.rr_save_settings(text, int, date, jsonb) to anon, authenticated;

-- Seeding (run separately, never committed with real values):
--   insert into rr.settings (admin_hash, team_size, due, commitments)
--     values (extensions.crypt('<facilitator key>', extensions.gen_salt('bf')), 6, '<yyyy-mm-dd>', '<commitments json>');
--   insert into rr.roster (token, label) values ('<random hex>', 'Link 1'), ...;
