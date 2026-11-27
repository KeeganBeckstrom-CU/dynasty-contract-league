-- ===== v3 phone notifications (Web Push). The 'push' Edge Function sends what lands in push_queue. =====
create table if not exists push_subs(
  endpoint text primary key, user_id uuid not null references auth.users(id) on delete cascade,
  p256dh text not null, auth text not null, created_at timestamptz not null default now());
create table if not exists push_queue(
  id bigserial primary key, user_id uuid not null, title text not null, body text not null, url text,
  created_at timestamptz not null default now(), sent_at timestamptz);
create table if not exists push_once(key text primary key, at timestamptz not null default now());
create table if not exists vapid_keys(id int primary key, public_key text not null, private_key text not null);
alter table push_subs enable row level security;
alter table push_queue enable row level security;
alter table push_once enable row level security;
alter table vapid_keys enable row level security;   -- no policies: only the database and the Edge Function read it

create or replace function vapid_public() returns text language sql stable security definer set search_path = public as $$
  select public_key from vapid_keys where id = 1;
$$;
create or replace function save_push_sub(p_endpoint text, p_p256dh text, p_auth text) returns void
language sql security definer set search_path = public as $$
  insert into push_subs(endpoint, user_id, p256dh, auth) values (p_endpoint, auth.uid(), p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth;
$$;
create or replace function delete_push_sub(p_endpoint text) returns void
language sql security definer set search_path = public as $$
  delete from push_subs where endpoint = p_endpoint and user_id = auth.uid();
$$;
create or replace function my_push_count() returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from push_subs where user_id = auth.uid();
$$;

create or replace function notify(p_user uuid, p_title text, p_body text, p_url text, p_once text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if p_user is null or not exists(select 1 from push_subs where user_id = p_user) then return; end if;
  if p_once is not null then
    insert into push_once(key) values (p_once) on conflict do nothing;
    if not found then return; end if;
  end if;
  insert into push_queue(user_id, title, body, url) values (p_user, p_title, p_body, p_url);
end $$;

-- on the clock (startup draft and rookie draft)
create or replace function trg_clock_notify() returns trigger language plpgsql security definer set search_path = public as $$
declare who uuid; pk int;
begin
  if new.pick_deadline is null or new.pick_deadline is not distinct from old.pick_deadline then return new; end if;
  if new.phase = 'draft' then
    select user_id, pick_no into who, pk from draft_picks where league_id = new.id and player_id is null order by pick_no limit 1;
  elsif new.rookie_status = 'draft' then
    select owner, pick_no into who, pk from rookie_picks where league_id = new.id and season = new.season + 1 and player_id is null and not skipped and pick_no is not null order by pick_no limit 1;
  end if;
  if who is not null and not exists(select 1 from league_members where league_id = new.id and user_id = who and autodraft) then
    perform notify(who, 'You''re on the clock', new.name || ' · pick ' || pk, '#/l/' || new.id || '/draft', 'clock:' || new.id || ':' || new.phase || ':' || coalesce(new.rookie_status,'') || ':' || pk);
  end if;
  return new;
end $$;
drop trigger if exists clock_notify on leagues;
create trigger clock_notify after update of pick_deadline on leagues for each row execute function trg_clock_notify();

-- trade offers and answers
create or replace function trg_trade_notify() returns trigger language plpgsql security definer set search_path = public as $$
declare lname text; from_team text;
begin
  select name into lname from leagues where id = new.league_id;
  if tg_op = 'INSERT' then
    select team_name into from_team from league_members where league_id = new.league_id and user_id = new.proposer;
    perform notify(new.receiver, 'New trade offer', from_team || ' sent you an offer in ' || lname, '#/l/' || new.league_id || '/trades');
  elsif new.status is distinct from old.status and new.status in ('accepted','rejected') then
    select team_name into from_team from league_members where league_id = new.league_id and user_id = new.receiver;
    perform notify(new.proposer, case when new.status = 'accepted' then 'Trade accepted' else 'Trade declined' end,
      from_team || case when new.status = 'accepted' then ' accepted your offer' else ' turned down your offer' end, '#/l/' || new.league_id || '/trades');
  end if;
  return new;
end $$;
drop trigger if exists trade_notify on trades;
create trigger trade_notify after insert or update of status on trades for each row execute function trg_trade_notify();

-- lineup problems: a starter who is out, doubtful, on IR or on bye, before his game (once per player per week)
create or replace function lineup_alerts() returns void
language plpgsql security definer set search_path = public as $$
declare r record; yr int := espn_season(); w int := nfl_current_week(espn_season());
begin
  for r in
    select m.league_id, u.uid, l.name lname, g.slot, p.id pid, p.name pname, p.nfl_team,
           (select gm.kickoff from nfl_games gm where gm.season = yr and gm.week = w and (gm.home = p.nfl_team or gm.away = p.nfl_team)) ko,
           coalesce(p.injury, '') inj
    from matchups m join leagues l on l.id = m.league_id
    cross join lateral (values (m.home), (m.away)) u(uid)
    cross join lateral get_lineup(m.league_id, u.uid, m.season, m.week) g
    join players p on p.id = g.player_id
    where m.season = yr and m.week = w and l.phase = 'season'
  loop
    continue when r.ko is not null and r.ko <= now();
    if r.ko is null or r.inj in ('Out','Doubtful','Injured Reserve','Suspended') then
      perform notify(r.uid, 'Lineup check', r.pname || ' is ' || case when r.ko is null then 'on bye' else lower(r.inj) end || ' this week but in your lineup',
        '#/l/' || r.league_id || '/lineup', 'lu:' || r.league_id || ':' || r.uid || ':' || yr || ':' || w || ':' || r.pid || ':' || coalesce(r.inj,'bye'));
    end if;
  end loop;
end $$;

-- wake the Edge Function when something is waiting
create or replace function push_kick() returns void
language plpgsql security definer set search_path = public, net as $$
begin
  if exists(select 1 from push_queue where sent_at is null) then
    perform net.http_post(url := 'https://ttriyoxliyoyeyigadqj.supabase.co/functions/v1/push', body := '{}'::jsonb,
      headers := '{"Content-Type":"application/json"}'::jsonb, timeout_milliseconds := 20000);
  end if;
  delete from push_queue where sent_at < now() - interval '7 days';
  delete from push_once where at < now() - interval '30 days';
end $$;

revoke all on function notify(uuid,text,text,text,text), lineup_alerts(), push_kick() from public, anon, authenticated;
revoke all on function save_push_sub(text,text,text), delete_push_sub(text), vapid_public(), my_push_count() from public, anon;
grant execute on function save_push_sub(text,text,text), delete_push_sub(text), vapid_public(), my_push_count() to authenticated;
