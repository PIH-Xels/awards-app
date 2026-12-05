-- Gold Standard Awards: paste this whole file into Supabase > SQL Editor > Run.
-- Also enable: Authentication > Sign In / Providers > "Allow anonymous sign-ins".

create table if not exists event (
  id int primary key,
  name text not null default '',
  categories jsonb not null default '[]',
  people jsonb not null default '[]',
  stage text not null default 'setup',
  date text not null default '',
  results jsonb not null default '{}'
);

create table if not exists host_secret (code text not null);   -- no policies: unreachable from the browser

create table if not exists profiles (            -- who each browser is; private to that person
  user_id uuid primary key default auth.uid(),
  name text not null
);

create table if not exists noms (
  id uuid primary key default gen_random_uuid(),
  author uuid not null default auth.uid(),
  cat int not null,
  nominee text not null,
  reason text not null check (char_length(reason) between 1 and 140),
  created timestamptz not null default now(),
  unique (author, cat)
);

create table if not exists votes (               -- nobody can read others' votes, host gets totals only
  id uuid primary key default gen_random_uuid(),
  voter uuid not null default auth.uid(),
  cat int not null,
  nominee text not null,
  unique (voter, cat)
);

alter table event enable row level security;
alter table host_secret enable row level security;
alter table profiles enable row level security;
alter table noms enable row level security;
alter table votes enable row level security;

drop policy if exists event_read on event;
create policy event_read on event for select using (true);

drop policy if exists prof_own on profiles;
create policy prof_own on profiles for all using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists noms_read on noms;
create policy noms_read on noms for select using (true);
drop policy if exists noms_ins on noms;
create policy noms_ins on noms for insert with check (
  author = auth.uid()
  and nominee <> coalesce((select name from profiles where user_id = auth.uid()), '')
  and exists (select 1 from event where stage = 'nominate'));
drop policy if exists noms_upd on noms;
create policy noms_upd on noms for update using (author = auth.uid()) with check (
  author = auth.uid()
  and nominee <> coalesce((select name from profiles where user_id = auth.uid()), '')
  and exists (select 1 from event where stage = 'nominate'));

drop policy if exists votes_own_read on votes;
create policy votes_own_read on votes for select using (voter = auth.uid());
drop policy if exists votes_ins on votes;
create policy votes_ins on votes for insert with check (
  voter = auth.uid()
  and nominee <> coalesce((select name from profiles where user_id = auth.uid()), '')
  and exists (select 1 from event where stage = 'vote'));

-- Table permissions (row-level security above decides what each row allows)
grant usage on schema public to anon, authenticated;
grant select on event to anon, authenticated;
grant select, insert, update, delete on profiles to authenticated;
grant select, insert, update on noms to authenticated;
grant select, insert on votes to authenticated;
revoke all on host_secret from anon, authenticated;

-- Host functions (checked against the host passcode, first caller sets it)
create or replace function host_check(code text) returns boolean
language plpgsql security definer set search_path = public as $$
declare s text;
begin
  select host_secret.code into s from host_secret limit 1;
  return s is null or s = code;
end $$;

create or replace function host_save(code text, patch jsonb) returns boolean
language plpgsql security definer set search_path = public as $$
declare s text;
begin
  select host_secret.code into s from host_secret limit 1;
  if s is null then insert into host_secret values (code);
  elsif s <> code then return false; end if;
  insert into event (id, name, categories, people, stage, date, results)
  values (1, coalesce(patch->>'name',''), coalesce(patch->'categories','[]'), coalesce(patch->'people','[]'),
          coalesce(patch->>'stage','setup'), coalesce(patch->>'date',''), coalesce(patch->'results','{}'))
  on conflict (id) do update set
    name = coalesce(patch->>'name', event.name),
    categories = coalesce(patch->'categories', event.categories),
    people = coalesce(patch->'people', event.people),
    stage = coalesce(patch->>'stage', event.stage),
    date = coalesce(patch->>'date', event.date),
    results = coalesce(patch->'results', event.results);
  return true;
end $$;

create or replace function host_delete_nom(code text, nid uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare s text;
begin
  select host_secret.code into s from host_secret limit 1;
  if s is null or s <> code then return false; end if;
  delete from noms where id = nid;
  return true;
end $$;

create or replace function host_tally(code text) returns table (cat int, nominee text, n bigint)
language plpgsql security definer set search_path = public as $$
declare s text;
begin
  select host_secret.code into s from host_secret limit 1;
  if s is null or s <> code then return; end if;
  return query select v.cat, v.nominee, count(*) from votes v group by v.cat, v.nominee;
end $$;

create or replace function host_vote_count(code text) returns bigint
language plpgsql security definer set search_path = public as $$
declare s text; c bigint;
begin
  select host_secret.code into s from host_secret limit 1;
  if s is null or s <> code then return 0; end if;
  select count(*) into c from votes; return c;
end $$;
