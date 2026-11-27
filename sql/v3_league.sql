-- ===== v3 league features: feed, history, cuts, rookie draft, pick/cap trades, queue, commissioner =====

-- ---------- tables ----------
alter table leagues add column if not exists cut_pct int not null default 50;          -- share of salary left as dead money on a release
alter table leagues add column if not exists rookie_rounds int not null default 3;
alter table leagues add column if not exists rookie_status text;                        -- null | 'draft' | 'done'
alter table league_members add column if not exists free_cut_season int;
alter table league_members add column if not exists claim_code text;
alter table contracts drop constraint if exists contracts_acquired_check;
alter table contracts add constraint contracts_acquired_check check (acquired in ('draft','signed','fa','tag','trade','extension','rookie'));
alter table dead_money add column if not exists kind text not null default 'release';  -- release | cap_trade

create table if not exists league_events(
  id bigserial primary key, league_id uuid not null references leagues(id) on delete cascade,
  at timestamptz not null default now(), kind text not null, actor uuid, other uuid, player_id text, data jsonb not null default '{}');
create index if not exists league_events_lg on league_events(league_id, at desc);

create table if not exists league_seasons(
  league_id uuid not null references leagues(id) on delete cascade, season int not null,
  champion uuid, standings jsonb not null default '[]', teams jsonb not null default '{}', primary key (league_id, season));

create table if not exists rookie_picks(
  id uuid primary key default gen_random_uuid(), league_id uuid not null references leagues(id) on delete cascade,
  season int not null, round int not null, original_user uuid not null, owner uuid not null,
  pick_no int, player_id text references players(id), made_at timestamptz, skipped boolean not null default false);
create index if not exists rookie_picks_lg on rookie_picks(league_id, season);

create table if not exists draft_queue(
  league_id uuid not null references leagues(id) on delete cascade, user_id uuid not null,
  player_id text not null references players(id), rank int not null, primary key (league_id, user_id, player_id));

alter table trades add column if not exists give_picks uuid[] not null default '{}';
alter table trades add column if not exists get_picks uuid[] not null default '{}';
alter table trades add column if not exists give_cap int not null default 0;
alter table trades add column if not exists get_cap int not null default 0;

alter table league_events enable row level security;
alter table league_seasons enable row level security;
alter table rookie_picks enable row level security;
alter table draft_queue enable row level security;
drop policy if exists "events read" on league_events;
create policy "events read" on league_events for select to authenticated using (is_member(league_id));
drop policy if exists "seasons read" on league_seasons;
create policy "seasons read" on league_seasons for select to authenticated using (is_member(league_id));
drop policy if exists "rpicks read" on rookie_picks;
create policy "rpicks read" on rookie_picks for select to authenticated using (is_member(league_id));
drop policy if exists "queue read own" on draft_queue;
create policy "queue read own" on draft_queue for select to authenticated using (user_id = auth.uid());
grant select on league_events, league_seasons, rookie_picks, draft_queue to authenticated;
-- claim codes stay private to the commissioner (read through league_snapshot only)
revoke select on league_members from authenticated;
grant select (league_id, user_id, team_name, slot, autodraft, tag_season, free_cut_season) on league_members to authenticated;

-- ---------- activity feed ----------
create or replace function log_event(p_league uuid, p_kind text, p_actor uuid, p_player text default null, p_data jsonb default '{}', p_other uuid default null)
returns void language sql security definer set search_path = public as $$
  insert into league_events(league_id, kind, actor, other, player_id, data) values (p_league, p_kind, p_actor, p_other, p_player, coalesce(p_data,'{}'));
$$;

create or replace function trg_contract_ins() returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform log_event(new.league_id, 'sign', new.user_id, new.player_id,
    jsonb_build_object('how', new.acquired, 'salary', coalesce(new.next_salary, new.salary), 'years', coalesce(new.next_years, new.years_left)));
  return new;
end $$;
drop trigger if exists contract_ins on contracts;
create trigger contract_ins after insert on contracts for each row execute function trg_contract_ins();

create or replace function trg_contract_upd() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.next_years is not null and old.next_years is null and new.acquired <> 'rookie' and old.acquired is not distinct from new.acquired then
    perform log_event(new.league_id, case when new.next_tag then 'tag' else 'extend' end, new.user_id, new.player_id,
      jsonb_build_object('salary', new.next_salary, 'years', new.next_years));
  end if;
  return new;
end $$;
drop trigger if exists contract_upd on contracts;
create trigger contract_upd after update on contracts for each row execute function trg_contract_upd();

create or replace function trg_talk_upd() returns trigger language plpgsql security definer set search_path = public as $$
declare h jsonb;
begin
  if jsonb_array_length(new.hist) > jsonb_array_length(old.hist) then
    h := new.hist -> (jsonb_array_length(new.hist) - 1);
    if h->>'k' in ('low','walk') then
      perform log_event(new.league_id, case when h->>'k' = 'walk' then 'walk' else 'lowball' end, new.user_id, new.player_id,
        jsonb_build_object('tier', h->>'tier', 'pct', h->'pct', 'offer', h->'a', 'counter', h->'c'));
    end if;
  end if;
  return new;
end $$;
drop trigger if exists talk_upd on negotiations;
create trigger talk_upd after update on negotiations for each row execute function trg_talk_upd();

create or replace function trg_member_ins() returns trigger language plpgsql security definer set search_path = public as $$
begin perform log_event(new.league_id, 'join', new.user_id, null, jsonb_build_object('team', new.team_name)); return new; end $$;
drop trigger if exists member_ins on league_members;
create trigger member_ins after insert on league_members for each row execute function trg_member_ins();

create or replace function trg_league_upd() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.phase is distinct from old.phase or new.season is distinct from old.season then
    perform log_event(new.id, 'phase', null, null, jsonb_build_object('phase', new.phase, 'season', new.season));
  end if;
  if new.champion is not null and old.champion is null then
    perform log_event(new.id, 'champion', new.champion, null, jsonb_build_object('season', new.season));
    insert into league_seasons(league_id, season, champion, standings, teams)
    values (new.id, new.season, new.champion,
      coalesce((select jsonb_agg(to_jsonb(s)) from league_standings(new.id) s), '[]'),
      coalesce((select jsonb_object_agg(user_id, team_name) from league_members where league_id = new.id), '{}'))
    on conflict (league_id, season) do update set champion = excluded.champion, standings = excluded.standings, teams = excluded.teams;
  end if;
  if new.rookie_status is distinct from old.rookie_status and new.rookie_status is not null then
    perform log_event(new.id, 'rookie_draft', null, null, jsonb_build_object('status', new.rookie_status));
  end if;
  return new;
end $$;
drop trigger if exists league_upd on leagues;
create trigger league_upd after update on leagues for each row execute function trg_league_upd();

-- ---------- next-season money (free agency deals start next season) ----------
create or replace function team_cap_next(p_league uuid, p_user uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce((select sum(case when next_years is not null then next_salary when years_left > 1 then salary else 0 end)
                   from contracts where league_id = p_league and user_id = p_user), 0)::int
       + coalesce((select sum(salary) from dead_money where league_id = p_league and user_id = p_user and years_left > 1), 0)::int;
$$;
create or replace function team_roster_next(p_league uuid, p_user uuid) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from contracts where league_id = p_league and user_id = p_user and (next_years is not null or years_left > 1);
$$;
-- the cap that matters right now: this season in-season, next season during free agency
create or replace function cap_now(l leagues, p_user uuid) returns int language sql stable security definer set search_path = public as $$
  select case when l.phase = 'fa' then team_cap_next(l.id, p_user) else team_cap_used(l.id, p_user) end;
$$;
create or replace function roster_now(l leagues, p_user uuid) returns int language sql stable security definer set search_path = public as $$
  select case when l.phase = 'fa' then team_roster_next(l.id, p_user) else team_roster_count(l.id, p_user) end;
$$;

-- rosters expand in the offseason to make room for rookies; teams cut back before the next season starts
create or replace function roster_limit(l leagues) returns int language sql immutable as $$
  select l.roster_size + case when l.phase = 'fa' then l.rookie_rounds else 0 end;
$$;

create or replace function check_room(l leagues, p_player text, p_salary int, p_mode text) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  -- in free agency everything is measured against next season (an extension adds his new salary and his spot back)
  if roster_now(l, auth.uid()) >= roster_limit(l) then
    raise exception '%roster is full (% players). Release someone first.', case when l.phase = 'fa' then 'Your offseason ' else 'Your ' end, roster_limit(l);
  end if;
  if cap_now(l, auth.uid()) + p_salary > l.cap then
    raise exception 'That is more than your %cap space ($% left)', case when l.phase = 'fa' then 'next-season ' else '' end, l.cap - cap_now(l, auth.uid());
  end if;
end $$;

-- free agency signings start next season; in-season signings start now
create or replace function sign_contract(l leagues, p_user uuid, p_player text, p_salary int, p_years int, p_mode text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_mode = 'extend' then
    update contracts set next_salary = p_salary, next_years = p_years, next_tag = false
    where league_id = l.id and player_id = p_player and user_id = p_user;
  elsif l.phase = 'fa' then
    insert into contracts(league_id,user_id,player_id,salary,years_left,acquired,signed_season,next_salary,next_years)
    values (l.id, p_user, p_player, 0, 1, 'fa', l.season, p_salary, p_years);
  else
    insert into contracts(league_id,user_id,player_id,salary,years_left,acquired,signed_season)
    values (l.id, p_user, p_player, p_salary, p_years, 'signed', l.season);
  end if;
  update negotiations set counter_amt = null, counter_yrs = null
  where league_id = l.id and user_id = p_user and player_id = p_player and season = l.season and phase = l.phase;
end $$;

create or replace function use_tag(p_league uuid, p_player text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l leagues; c contracts; m league_members; amt int; v_pos text;
begin
  select * into l from leagues where id = p_league;
  select * into m from league_members where league_id = p_league and user_id = auth.uid();
  if m.user_id is null then raise exception 'You are not in this league'; end if;
  if l.phase <> 'fa' then raise exception 'The franchise tag is used in free agency'; end if;
  if m.tag_season = l.season then raise exception 'You already used your tag this offseason'; end if;
  select * into c from contracts where league_id = p_league and player_id = p_player and user_id = auth.uid();
  if c.player_id is null then raise exception 'You can only tag your own players'; end if;
  if c.years_left > 1 then raise exception 'You can only tag a player in the last year of his deal'; end if;
  if c.next_years is not null then raise exception 'He is already signed for next season'; end if;
  select p.pos into v_pos from players p where p.id = p_player;
  select round(amount * l.cap / 1000.0)::int into amt from tag_prices where tag_prices.pos = v_pos;
  if team_cap_next(p_league, auth.uid()) + amt > l.cap then raise exception 'The tag ($%) does not fit under next season''s cap', amt; end if;
  update contracts set next_salary = amt, next_years = 1, next_tag = true where league_id = p_league and player_id = p_player;
  update league_members set tag_season = l.season where league_id = p_league and user_id = auth.uid();
  return jsonb_build_object('k','ok','tag',true,'a',amt,'y',1);
end $$;

-- ---------- releases: part of the salary stays as dead money; one free cut each offseason ----------
drop function if exists release_player(uuid, text);
create or replace function release_player(p_league uuid, p_player text, p_free boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c contracts; nm text; l leagues; m league_members; dead int; yrs int;
begin
  select * into l from leagues where id = p_league;
  if l.phase = 'draft' then raise exception 'You cannot release players during the draft'; end if;
  select * into c from contracts where league_id=p_league and player_id=p_player and user_id=auth.uid();
  if c.player_id is null then raise exception 'You do not have this player under contract'; end if;
  select * into m from league_members where league_id = p_league and user_id = auth.uid();
  select name into nm from players where id = p_player;
  if p_free then
    if l.phase <> 'fa' then raise exception 'Free cuts are only in free agency'; end if;
    if m.free_cut_season = l.season then raise exception 'You already used your free cut this offseason'; end if;
    update league_members set free_cut_season = l.season where league_id = p_league and user_id = auth.uid();
    dead := 0;
  else
    dead := ceil(c.salary * l.cut_pct / 100.0)::int;
  end if;
  yrs := c.years_left;
  if dead > 0 then
    insert into dead_money(league_id,user_id,player_name,salary,years_left) values (p_league, auth.uid(), nm, dead, yrs);
  end if;
  delete from contracts where league_id=p_league and player_id=p_player;
  perform cancel_trades_with(p_league, p_player);
  perform clear_unlocked_lineups(p_league, p_player);
  perform log_event(p_league, 'release', auth.uid(), p_player, jsonb_build_object('salary', c.salary, 'dead', dead, 'years', yrs, 'free', p_free));
  return jsonb_build_object('dead', dead, 'years', yrs);
end $$;

-- ---------- rookie picks ----------
create or replace function make_rookie_picks(p_league uuid, p_season int) returns void
language sql security definer set search_path = public as $$
  insert into rookie_picks(league_id, season, round, original_user, owner)
  select p_league, p_season, r, m.user_id, m.user_id
  from league_members m, leagues l, generate_series(1, l.rookie_rounds) r
  where m.league_id = p_league and l.id = p_league
    and not exists(select 1 from rookie_picks x where x.league_id = p_league and x.season = p_season and x.round = r and x.original_user = m.user_id);
$$;

-- rookie salaries by draft slot: $25 for the first pick down to $1; first-rounders get 4 years, the rest 3
create or replace function rookie_salary(p_pick int, p_total int) returns int language sql immutable as $$
  select greatest(1, round(25 - 24.0 * (p_pick - 1) / greatest(1, p_total - 1)))::int;
$$;

create or replace function rookie_eligible(p_league uuid, p_player text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from players p where p.id = p_player and coalesce(p.experience, 99) = 0)
     and not exists(select 1 from contracts c where c.league_id = p_league and c.player_id = p_player);
$$;

create or replace function start_rookie_draft(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; ord uuid[]; n int; k int;
begin
  select * into l from leagues where id = p_league;
  if l.commissioner is distinct from auth.uid() then raise exception 'Only the commissioner can start the rookie draft'; end if;
  if l.phase <> 'fa' then raise exception 'The rookie draft happens in free agency'; end if;
  if l.rookie_status is not null then raise exception 'The rookie draft already ran this offseason'; end if;
  perform make_rookie_picks(p_league, l.season + 1);
  -- worst record picks first; the champion picks last in every round
  select array_agg(u order by (u = l.champion), w, pf) into ord
  from (select s.user_id u, s.w, s.pf from league_standings(p_league) s) x;
  n := array_length(ord, 1);
  for k in 1..n loop
    update rookie_picks set pick_no = (round - 1) * n + k
    where league_id = p_league and season = l.season + 1 and original_user = ord[k];
  end loop;
  update leagues set rookie_status = 'draft',
    pick_deadline = case when pick_seconds > 0 then now() + make_interval(secs => pick_seconds) end
  where id = p_league;
  perform run_rookie_auto(p_league);
end $$;

create or replace function rookie_on_clock(p_league uuid) returns rookie_picks
language sql stable security definer set search_path = public as $$
  select r.* from rookie_picks r join leagues l on l.id = r.league_id
  where r.league_id = p_league and r.season = l.season + 1 and r.player_id is null and r.pick_no is not null
    and not r.skipped
  order by r.pick_no limit 1;
$$;
