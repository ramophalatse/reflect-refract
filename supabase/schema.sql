-- Reflect & Refract pre-work: storage and report.
-- Tables live in the private schema "rr", which the Data API does not expose.
-- The page reaches them only through the three functions at the bottom,
-- each of which checks a personal link token or the facilitator key.
-- Answers are stored without any link to the person who sent them.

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

-- One row per teammate. token is the secret in their personal link.
create table if not exists rr.roster (
  token text primary key check (length(token) >= 16),
  label text not null
);

-- Who has taken part, and when (drives the team progress pane).
create table if not exists rr.done (
  token text primary key references rr.roster(token) on delete cascade,
  at    timestamptz not null default now()
);

-- The anonymous answers. No token, no timestamp.
-- secret_hash lets the sender's own browser update its answer later.
create table if not exists rr.responses (
  rid         uuid primary key,
  secret_hash text not null,
  a           jsonb not null
);

alter table rr.settings  enable row level security;
alter table rr.roster    enable row level security;
alter table rr.done      enable row level security;
alter table rr.responses enable row level security;

-- Team progress for a teammate; plus names, settings and answers for the facilitator.
create or replace function public.rr_state(p_token text default null, p_admin text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  s rr.settings;
  is_admin boolean;
  is_member boolean;
begin
  select * into s from rr.settings where id = 1;
  is_admin  := p_admin is not null and s.admin_hash = extensions.crypt(p_admin, s.admin_hash);
  is_member := p_token is not null and exists (select 1 from rr.roster where token = p_token);
  if not (is_admin or is_member) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'admin', is_admin,
    'teamSize', s.team_size,
    'due', s.due,
    'commitments', s.commitments,
    'done', coalesce((select jsonb_agg(round(extract(epoch from d.at) * 1000) order by d.at) from rr.done d), '[]'::jsonb),
    'me', is_member and exists (select 1 from rr.done where token = p_token),
    'names', case when is_admin then coalesce((select jsonb_agg(r.label order by d.at) from rr.done d join rr.roster r using (token)), '[]'::jsonb) end,
    'responses', case when is_admin then coalesce((select jsonb_agg(x.a order by md5(x.rid::text)) from rr.responses x), '[]'::jsonb) end
  );
end;
$$;

-- Send or update one person's answers.
create or replace function public.rr_submit(p_token text, p_rid uuid, p_secret text, p_a jsonb)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  h text;
begin
  if p_token is null or not exists (select 1 from rr.roster where token = p_token) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if p_rid is null or length(coalesce(p_secret, '')) < 16
     or p_a is null or jsonb_typeof(p_a) <> 'object' or length(p_a::text) > 20000 then
    raise exception 'bad_input' using errcode = '22023';
  end if;

  select secret_hash into h from rr.responses where rid = p_rid;
  if found then
    if h <> extensions.crypt(p_secret, h) then
      raise exception 'not_allowed' using errcode = '42501';
    end if;
    update rr.responses set a = p_a where rid = p_rid;
  else
    if exists (select 1 from rr.done where token = p_token) then
      raise exception 'already_submitted' using errcode = 'P0001';
    end if;
    insert into rr.responses (rid, secret_hash, a)
      values (p_rid, extensions.crypt(p_secret, extensions.gen_salt('bf')), p_a);
    insert into rr.done (token) values (p_token);
  end if;
end;
$$;

-- Facilitator settings: team size, due date, commitments.
create or replace function public.rr_save_settings(p_admin text, p_team_size int, p_due date, p_commitments jsonb)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  s rr.settings;
begin
  select * into s from rr.settings where id = 1;
  if p_admin is null or s.admin_hash <> extensions.crypt(p_admin, s.admin_hash) then
    raise exception 'not_allowed' using errcode = '42501';
  end if;
  if jsonb_typeof(p_commitments) <> 'array' or jsonb_array_length(p_commitments) > 30 or length(p_commitments::text) > 20000 then
    raise exception 'bad_input' using errcode = '22023';
  end if;
  update rr.settings
     set team_size = greatest(1, least(20, coalesce(p_team_size, 6))),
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
--   insert into rr.roster (token, label) values ('<random hex>', '<first name>'), ...;
