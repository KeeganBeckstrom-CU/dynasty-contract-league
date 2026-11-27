-- ===== v3 pricing: the 10-model contract formula, in the database =====
-- Same math as models.js (calibrated for a 12-team, $1,000 league). Inputs per player:
-- ppg/gp = this season, ppg2/g2 = last season, rnk = position rank, prnk = position PPG rank.
alter table players add column if not exists rank_pos int;
alter table players add column if not exists ppg_rank int;

create or replace function js_round(x double precision) returns int language sql immutable as $$ select floor(x + 0.5)::int $$;
create or replace function pclamp(x double precision) returns int language sql immutable as $$ select greatest(1, least(250, js_round(x))) $$;

create or replace function price_base(pos text, age int, ppg double precision, gp double precision, games double precision,
  ppg2 double precision, g2 double precision, rnk int, prnk int, yrs int) returns int
language plpgsql immutable as $$
declare
  repl double precision := case pos when 'QB' then 13.6 when 'TE' then 10.3 else 10.2 end;
  tagv double precision := case pos when 'QB' then 141 when 'RB' then 166 when 'WR' then 175 else 108 end;
  posw double precision := case pos when 'QB' then .85 when 'TE' then .75 else 1 end;
  s int := case pos when 'QB' then 24 when 'RB' then 22 when 'WR' then 23 else 24 end;
  e int := case pos when 'QB' then 33 when 'RB' then 26 when 'WR' then 28 else 29 end;
  d double precision := case pos when 'QB' then .06 when 'RB' then .12 else .08 end;
  qp double precision; qp2 double precision; fb1 double precision; f double precision;
  am double precision; wp double precision; av double precision; ts double precision; lm double precision;
  lrank int; prime double precision; dyn double precision; v double precision; w double precision;
  m1 int; m2 int; m3 int; m4 int; m5 int; m6 int; m7 int; m8 int; m9 int; m10 int;
  blend double precision; fo double precision; nseas int; tr double precision; young boolean; vet boolean; cliff int; k int;
  vp double precision;
begin
  age := coalesce(age, 26); ppg := coalesce(ppg,0); gp := coalesce(gp,0); games := coalesce(games, gp);
  ppg2 := coalesce(ppg2,0); g2 := coalesce(g2,0); rnk := coalesce(rnk, 999); prnk := coalesce(prnk, 999);
  -- sample size: a season counts fully at 8 games
  fb1 := case when ppg2 > 0 and g2 >= 4 then ppg2 else repl end;
  qp2 := case when ppg2 > 0 then least(1, g2/8) * ppg2 + (1 - least(1, g2/8)) * repl else ppg2 end;
  qp := least(1, gp/8) * ppg + (1 - least(1, gp/8)) * fb1;
  if qp <= 0 and qp2 <= 0 then return 1; end if;  -- no production at all
  am := case when age < s then least(1.12, 1.05 + .03*(s-age)) when age <= e then 1.05 else greatest(.4, 1.05 - d*(age-e)) end;
  -- two-year weighted ppg (75/25 on a breakout)
  w := (case when qp > 0 then .6 else 0 end) + (case when qp2 > 0 then .4 else 0 end);
  v := ((case when qp > 0 then qp*.6 else 0 end) + (case when qp2 > 0 then qp2*.4 else 0 end)) / w;
  if qp2 > 0 and qp >= 1.3 * v then
    w := (case when qp > 0 then .75 else 0 end) + .25;
    wp := ((case when qp > 0 then qp*.75 else 0 end) + qp2*.25) / w;
  else wp := v; end if;
  -- availability over the seasons he played
  av := .6 + .4 * ((case when qp > 0 then least(1, games/17) else 0 end) + (case when qp2 > 0 then least(1, g2/17) else 0 end))
              / ((case when qp > 0 then 1 else 0 end) + (case when qp2 > 0 then 1 else 0 end));
  ts := case when rnk <= 1 then 1 when rnk > 36 then 0 else 1 - (rnk-1)*(.82/35) end;
  young := age <= s + 1; vet := age > e;
  lm := (case when young then array[.9,.97,1.05,1.12,1.2] when vet then array[1.15,1.05,.97,.92,.88] else array[1.05,1,1,1.03,1.06] end)[least(5, greatest(1, yrs))];
  lrank := case when games >= 8 and prnk > 0 then prnk else rnk end;
  prime := greatest(0, e - age + 1);
  vp := greatest(0, qp - repl) * 26.3;
  dyn := .5*vp + .5*vp*least(1.4, greatest(.2, least(prime, yrs)/3.0));
  m1 := pclamp(250 * posw * power(.92, lrank - 1) * am);                -- rank ladder
  m2 := pclamp(vp);                                                    -- points over replacement
  m3 := pclamp(vp * am);                                               -- production x age
  m4 := pclamp(12 * 1000 * 108.6/100 * greatest(0, qp - repl) / 525);  -- share of the cap
  m5 := pclamp(greatest(0, wp - repl) * 26.3);                         -- two-year weighted
  m6 := pclamp(vp * av);                                               -- durability
  m7 := pclamp(dyn);                                                   -- dynasty now + later
  m8 := pclamp(tagv * ts);                                             -- franchise-tag scale
  m9 := pclamp(vp * am * lm);                                          -- length leverage
  m10 := pclamp((.35*greatest(0, wp - repl)*26.3*am + .2*vp*av + .2*tagv*ts + .25*dyn) * lm);  -- the agent
  blend := (m1*5 + m2*10 + m3*15 + m4*10 + m5*15 + m6*10 + m7*10 + m8*5 + m9*5 + m10*15) / 100.0;
  -- fall-off past the cliff age, and track record
  cliff := case pos when 'QB' then 32 when 'RB' then 26 when 'WR' then 28 else 29 end;
  if age <= cliff then fo := 1;
  else
    k := age - cliff;
    fo := case pos
      when 'QB' then (array[.96,.92,.86,.78,.70,.60])[least(6,k)]
      when 'RB' then (array[.92,.82,.70,.58,.45])[least(5,k)]
      when 'WR' then (array[.94,.87,.78,.68,.58])[least(5,k)]
      else (array[.93,.85,.75,.65,.55])[least(5,k)] end;
  end if;
  nseas := (case when ppg > 0 and gp >= 8 then 1 else 0 end) + (case when ppg2 > 0 and g2 >= 8 then 1 else 0 end);
  tr := (array[.75,.85,1])[nseas + 1];
  return pclamp(blend * fo * tr);
end $$;

-- deterministic "flexibility" per player (how far below his ask he will still sign), same as the Negotiation Room
create or replace function name_hash(t text) returns int language plpgsql immutable as $$
declare h bigint := 7; i int;
begin
  for i in 1..length(t) loop h := (h * 31 + ascii(substr(t, i, 1))) % 100003; end loop;
  return h;
end $$;

-- position ranks from this season's numbers, then new prices for everyone
create or replace function reprice_players() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  with r as (
    select id,
      case when coalesce(games,0) > 0 then rank() over (partition by pos order by coalesce(ppg,0) * coalesce(games,0) desc) else 999 end rk,
      case when coalesce(games,0) > 0 then rank() over (partition by pos order by (coalesce(games,0) > 0) desc, coalesce(ppg,0) desc) else 999 end prk
    from players)
  update players p set rank_pos = r.rk, ppg_rank = r.prk from r where r.id = p.id;

  insert into player_asks(player_id, b1, b2, b3, b4, b5, flex)
  select id, b[1], b[2], b[3], b[4], b[5],
    round(least(.95, greatest(.85, .86 + .06 * b[3] / 250.0 + ((name_hash(name) % 100) / 100.0 - .5) * .04))::numeric, 4)
  from (select p.id, p.name, array(select price_base(p.pos, p.age, p.ppg, p.games, p.games, p.ppg_prev, p.games_prev, p.rank_pos, p.ppg_rank, y)
                                   from generate_series(1,5) y order by y) b
        from players p) x
  on conflict (player_id) do update set b1 = excluded.b1, b2 = excluded.b2, b3 = excluded.b3, b4 = excluded.b4, b5 = excluded.b5, flex = excluded.flex;
  get diagnostics n = row_count;
  -- franchise tag price: average 1-year price of the top 5 at each position
  insert into tag_prices(pos, amount)
  select pos, round(avg(b1))::int from (select p.pos, a.b1, row_number() over (partition by p.pos order by a.b1 desc) rn
    from player_asks a join players p on p.id = a.player_id) t where rn <= 5 group by pos
  on conflict (pos) do update set amount = excluded.amount;
  return n;
end $$;
revoke all on function reprice_players() from public, anon, authenticated;
-- ===== v3 player pool refresh + injuries (ESPN team rosters, pulled from inside the database) =====
alter table players add column if not exists injury text;          -- Questionable / Doubtful / Out / Injured Reserve / Suspended
alter table players add column if not exists experience int;       -- NFL seasons; 0 = rookie
alter table players add column if not exists stats_season int;
alter table players add column if not exists seen_at timestamptz;  -- last time he was on an NFL roster
update players set stats_season = 2026 where stats_season is null;

create table if not exists espn_roster_runs(team text primary key, at timestamptz not null);
alter table espn_roster_runs enable row level security;

create or replace function slugify(t text) returns text language sql immutable as $$
  select trim(both '-' from regexp_replace(lower(regexp_replace(coalesce(t,''), '[''.]', '', 'g')), '[^a-z0-9]+', '-', 'g'));
$$;

create or replace function espn_take_roster(js jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare tm text := espn_team(js->'team'->>'abbreviation'); a jsonb; grp text; v_pos text; pid text; inj text; eid text; nm text;
begin
  if tm is null then return; end if;
  for grp, a in select g->>'position', i from jsonb_array_elements(js->'athletes') g, jsonb_array_elements(g->'items') i
                where g->>'position' in ('offense','injuredReserveOrOut','suspended') loop
    v_pos := a->'position'->>'abbreviation';
    continue when v_pos not in ('QB','RB','WR','TE');
    eid := a->>'id'; nm := a->>'fullName';
    inj := case when grp = 'suspended' then 'Suspended' else a->'injuries'->0->>'status' end;
    select id into pid from players where espn_id = eid;
    if pid is null then
      select min(id) into pid from players where espn_id is null and norm_name(name) = norm_name(nm) and players.pos = v_pos having count(*) = 1;
      if pid is not null then update players set espn_id = eid where id = pid; end if;
    end if;
    if pid is null then
      pid := slugify(nm) || '-' || lower(v_pos);
      if exists(select 1 from players where id = pid) then pid := pid || '-' || eid; end if;
      insert into players(id, name, pos, nfl_team, age, jersey, status, ppg, games, ppg_prev, games_prev, espn_id, stats_season)
      values (pid, nm, v_pos, tm, (a->>'age')::int, nullif(a->>'jersey','')::int, 'ACT', 0, 0, 0, 0, eid, espn_season());
    end if;
    update players set nfl_team = tm, pos = v_pos, name = nm, age = coalesce((a->>'age')::int, age),
      jersey = coalesce(nullif(a->>'jersey','')::int, jersey),
      status = case when inj = 'Injured Reserve' then 'RES' else 'ACT' end,
      injury = inj, experience = (a->'experience'->>'years')::int, seen_at = now()
    where id = pid;
  end loop;
  insert into espn_roster_runs(team, at) values (tm, now()) on conflict (team) do update set at = excluded.at;
end $$;

create or replace function espn_queue_rosters() returns void
language plpgsql security definer set search_path = public, net as $$
declare i int;
begin
  for i in 1..34 loop
    perform espn_get('roster', i::text, 'https://site.api.espn.com/apis/site/v2/sports/football/nfl/teams/' || i || '/roster');
  end loop;
end $$;

-- after the rosters land: season stats from our own box scores, free agents, new prices
create or replace function finish_player_refresh() returns int
language plpgsql security definer set search_path = public as $$
declare yr int := espn_season(); n int;
begin
  -- a new NFL season: this year's numbers become last year's
  update players set ppg_prev = ppg, games_prev = games, ppg = 0, games = 0, stats_season = yr
  where coalesce(stats_season, 0) < yr and exists(select 1 from player_week_stats s where s.season = yr);
  update players p set games = s.g, ppg = round(s.t / s.g, 1)
  from (select player_id, count(*) g, sum(pts) t from player_week_stats where season = yr group by player_id) s
  where s.player_id = p.id;
  -- only when every team's roster came in within the hour: anyone not on a roster is a free agent
  if (select count(*) from espn_roster_runs where at > now() - interval '1 hour') >= 32 then
    update players set nfl_team = 'FA', injury = null where seen_at is null or seen_at < now() - interval '2 hours';
  end if;
  n := reprice_players();
  return n;
end $$;

-- the minute job also reads roster responses
create or replace function espn_tick() returns void
language plpgsql security definer set search_path = public, net as $$
declare r record; yr int := espn_season(); w int; touched int[] := '{}'; js jsonb; g record; i int;
begin
  for r in select q.id, q.kind, q.ref, h.status_code, h.content from espn_requests q join net._http_response h on h.id = q.id loop
    begin
      if r.status_code = 200 then
        js := r.content::jsonb;
        if r.kind = 'board' then perform espn_take_board(js);
        elsif r.kind = 'roster' then perform espn_take_roster(js);
        elsif r.kind = 'sum' then
          perform espn_take_summary(r.ref, js);
          select week into w from nfl_games where event_id = r.ref;
          touched := touched || w;
        end if;
      end if;
    exception when others then null;
    end;
    delete from espn_requests where id = r.id;
  end loop;
  delete from espn_requests where created < now() - interval '10 minutes';

  perform espn_get('board', null, 'https://site.api.espn.com/apis/site/v2/sports/football/nfl/scoreboard');
  if (select count(*) from nfl_games where season = yr) < 272
     and not exists(select 1 from espn_requests where kind = 'board' and ref = 'sched') then
    for i in 1..18 loop
      perform espn_get('board', 'sched', format('https://site.api.espn.com/apis/site/v2/sports/football/nfl/scoreboard?dates=%s&seasontype=2&week=%s', yr, i));
    end loop;
  end if;
  for g in select event_id from nfl_games
           where season = yr and not finalized and kickoff <= now()
             and (pulled_at is null or pulled_at < now() - interval '50 seconds')
           order by kickoff limit 20 loop
    if not exists(select 1 from espn_requests where kind = 'sum' and ref = g.event_id) then
      perform espn_get('sum', g.event_id, 'https://site.api.espn.com/apis/site/v2/sports/football/nfl/summary?event=' || g.event_id);
    end if;
  end loop;

  w := nfl_current_week(yr);
  perform materialize_lineups(yr, w);
  touched := touched || w;
  for w in select distinct unnest(touched) loop
    if w is not null then perform update_scores(yr, w); end if;
  end loop;
  for r in select id from leagues where phase = 'season' and season = yr and champion is null loop
    perform check_playoffs(r.id);
  end loop;
end $$;

-- auto lineups skip anyone listed Out, Doubtful, on IR or suspended
create or replace function auto_lineup(p_league uuid, p_user uuid, p_season int, p_week int)
returns table(slot text, player_id text) language plpgsql stable security definer set search_path = public as $$
declare s text; used text[] := '{}'; pick text; has_games boolean;
begin
  has_games := exists(select 1 from nfl_games g where g.season = p_season and g.week = p_week);
  foreach s in array lineup_slots() loop
    select c.player_id into pick
    from contracts c join players p on p.id = c.player_id
    where c.league_id = p_league and c.user_id = p_user and slot_ok(s, p.pos)
      and not (c.player_id = any(used)) and coalesce(p.status,'ACT') <> 'RES'
      and coalesce(p.injury, '') not in ('Out','Doubtful','Injured Reserve','Suspended')
      and (not has_games or exists(select 1 from nfl_games g where g.season = p_season and g.week = p_week and (g.home = p.nfl_team or g.away = p.nfl_team)))
    order by coalesce(nullif(p.ppg,0), p.ppg_prev, 0) desc
    limit 1;
    if pick is not null then used := used || pick; end if;
    slot := s; player_id := pick; return next; pick := null;
  end loop;
end $$;

revoke all on function espn_take_roster(jsonb), espn_queue_rosters(), finish_player_refresh(), espn_tick(), auto_lineup(uuid,uuid,int,int), slugify(text)
  from public, anon, authenticated;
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
-- ===== v3 part 2: rookie draft picks, queue, trades, phases, commissioner, read helpers =====

-- ---------- draft queue ----------
create or replace function set_queue(p_league uuid, p_players text[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  delete from draft_queue where league_id = p_league and user_id = auth.uid();
  insert into draft_queue(league_id, user_id, player_id, rank)
  select p_league, auth.uid(), x.pid, x.o from unnest(p_players) with ordinality x(pid, o)
  where exists(select 1 from players where id = x.pid)
  on conflict do nothing;
end $$;

-- startup draft auto-pick: the owner's queue first, then the best affordable player
create or replace function autopick_player(p_league uuid, p_user uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare lg leagues; budget int; cushion int; pid text;
begin
  select * into lg from leagues where id = p_league;
  budget := lg.cap - team_cap_used(p_league, p_user) - lg.min_salary * (lg.roster_size - team_roster_count(p_league, p_user) - 1);
  cushion := round(lg.cap * .04);
  select q.player_id into pid from draft_queue q join player_asks a on a.player_id = q.player_id
  where q.league_id = p_league and q.user_id = p_user
    and not exists(select 1 from contracts c where c.league_id = p_league and c.player_id = q.player_id)
    and least(lg.max_salary, greatest(lg.min_salary, round(a.b3 * lg.cap / 1000.0)::int)) <= budget
  order by q.rank limit 1;
  if pid is not null then return pid; end if;
  with have as (select p.pos, count(*) n from contracts c join players p on p.id = c.player_id
                where c.league_id = p_league and c.user_id = p_user group by p.pos),
  target(pos, n) as (values ('QB',3),('RB',8),('WR',9),('TE',3)),
  pool as (select a.player_id, p.pos, a.b3, p.ppg,
             least(lg.max_salary, greatest(lg.min_salary, round(a.b3 * lg.cap / 1000.0)::int)) ask
           from player_asks a join players p on p.id = a.player_id
           where p.nfl_team <> 'FA'
             and not exists(select 1 from contracts c where c.league_id = p_league and c.player_id = a.player_id))
  select pool.player_id into pid from pool
  where pool.ask <= budget
  order by (pool.ask <= budget - cushion) desc,
           (coalesce((select h.n from have h where h.pos = pool.pos),0) < (select t.n from target t where t.pos = pool.pos)) desc,
           pool.b3 desc, pool.ppg desc nulls last
  limit 1;
  return pid;
end $$;

-- ---------- rookie draft picks ----------
create or replace function do_rookie_pick(p_league uuid, p_user uuid, p_player text) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; pk rookie_picks; total int; sal int; yrs int;
begin
  select * into l from leagues where id = p_league for update;
  if l.rookie_status is distinct from 'draft' then raise exception 'The rookie draft is not running'; end if;
  pk := rookie_on_clock(p_league);
  if pk.id is null then raise exception 'The rookie draft is over'; end if;
  if pk.owner <> p_user then raise exception 'It is not your pick'; end if;
  if not rookie_eligible(p_league, p_player) then raise exception 'Only unsigned rookies can be drafted'; end if;
  select count(*) into total from rookie_picks where league_id = p_league and season = l.season + 1;
  sal := rookie_salary(pk.pick_no, total); yrs := case when pk.round = 1 then 4 else 3 end;
  if team_roster_next(p_league, p_user) >= roster_limit(l) then raise exception 'Your offseason roster is full (% players). Release someone to make room.', roster_limit(l); end if;
  if team_cap_next(p_league, p_user) + sal > l.cap then raise exception 'His $% rookie deal does not fit under next season''s cap', sal; end if;
  update rookie_picks set player_id = p_player, made_at = now() where id = pk.id;
  insert into contracts(league_id, user_id, player_id, salary, years_left, acquired, signed_season, next_salary, next_years)
  values (p_league, p_user, p_player, 0, 1, 'rookie', l.season, sal, yrs);
  if rookie_on_clock(p_league) is null or (rookie_on_clock(p_league)).id is null then
    update leagues set rookie_status = 'done', pick_deadline = null where id = p_league;
  else
    update leagues set pick_deadline = case when pick_seconds > 0 then now() + make_interval(secs => pick_seconds) end where id = p_league;
  end if;
end $$;

-- auto-pick a rookie: queue first, then the best-priced rookie; skip the pick if the team has no room
create or replace function rookie_autopick(p_league uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare l leagues; pk rookie_picks; pid text;
begin
  select * into l from leagues where id = p_league;
  pk := rookie_on_clock(p_league);
  if pk.id is null then return false; end if;
  select q.player_id into pid from draft_queue q where q.league_id = p_league and q.user_id = pk.owner and rookie_eligible(p_league, q.player_id) order by q.rank limit 1;
  if pid is null then
    select p.id into pid from players p left join player_asks a on a.player_id = p.id
    where coalesce(p.experience, 99) = 0 and not exists(select 1 from contracts c where c.league_id = p_league and c.player_id = p.id)
    order by coalesce(a.b3, 0) desc, p.ppg desc nulls last, p.age nulls last limit 1;
  end if;
  begin
    if pid is null then raise exception 'no rookies'; end if;
    perform do_rookie_pick(p_league, pk.owner, pid);
  exception when others then
    update rookie_picks set skipped = true where id = pk.id;
    perform log_event(p_league, 'rookie_skip', pk.owner, null, jsonb_build_object('pick', pk.pick_no));
    if (rookie_on_clock(p_league)).id is null then update leagues set rookie_status = 'done', pick_deadline = null where id = p_league;
    else update leagues set pick_deadline = case when pick_seconds > 0 then now() + make_interval(secs => pick_seconds) end where id = p_league; end if;
  end;
  return true;
end $$;

create or replace function run_rookie_auto(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare i int := 0; pk rookie_picks;
begin
  loop
    exit when i >= 40 or (select rookie_status from leagues where id = p_league) is distinct from 'draft';
    pk := rookie_on_clock(p_league);
    exit when pk.id is null;
    exit when not exists(select 1 from league_members where league_id = p_league and user_id = pk.owner and autodraft);
    perform rookie_autopick(p_league); i := i + 1;
  end loop;
end $$;

create or replace function rookie_pick(p_league uuid, p_player text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform do_rookie_pick(p_league, auth.uid(), p_player);
  perform log_event(p_league, 'rookie_pick', auth.uid(), p_player, '{}');
  perform run_rookie_auto(p_league);
end $$;

create or replace function draft_expire(p_league uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  if auth.uid() is not null and not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league;
  if l.pick_deadline is null or l.pick_deadline > now() then return false; end if;
  if l.phase = 'draft' then perform autopick_now(p_league); perform run_autodraft(p_league); return true; end if;
  if l.rookie_status = 'draft' then perform rookie_autopick(p_league); perform run_rookie_auto(p_league); return true; end if;
  return false;
end $$;

create or replace function draft_sweep() returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in select id from leagues where (phase = 'draft' or rookie_status = 'draft') and pick_deadline is not null and pick_deadline <= now() loop
    begin perform draft_expire(r.id); exception when others then null; end;
  end loop;
  for r in select id from leagues where phase = 'draft' loop
    begin perform run_autodraft(r.id); exception when others then null; end;
  end loop;
  for r in select id from leagues where rookie_status = 'draft' loop
    begin perform run_rookie_auto(r.id); exception when others then null; end;
  end loop;
end $$;

create or replace function set_autodraft(p_league uuid, p_user uuid, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  select * into l from leagues where id = p_league;
  if auth.uid() <> p_user and auth.uid() is distinct from l.commissioner then
    raise exception 'You can only change auto-draft for your own team';
  end if;
  update league_members set autodraft = p_on where league_id = p_league and user_id = p_user;
  perform run_autodraft(p_league);
  perform run_rookie_auto(p_league);
end $$;

-- the startup draft finishing also creates the next two years of rookie picks
create or replace function finish_draft(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; wk int;
begin
  select * into l from leagues where id = p_league;
  wk := coalesce((select min(week) from (select week, min(kickoff) k from nfl_games where season = l.season group by week) x where x.k > now()), l.start_week);
  update leagues set phase = 'season', pick_deadline = null,
    start_week = greatest(start_week, wk),
    reg_end = greatest(reg_end, least(17, greatest(start_week, wk) + 1))
  where id = p_league;
  perform make_schedule(p_league);
  perform make_rookie_picks(p_league, l.season + 1);
  perform make_rookie_picks(p_league, l.season + 2);
end $$;

-- ---------- trades: players, rookie picks and cap space ----------
drop function if exists trade_check(uuid, uuid, uuid, text[], text[]);
create or replace function trade_check(p_league uuid, a uuid, b uuid, a_gives text[], b_gives text[], a_picks uuid[], b_picks uuid[], a_cap int, b_cap int) returns void
language plpgsql stable security definer set search_path = public as $$
declare l leagues; a_out int; b_out int; nm text; ca int; cb int; ra int; rb int; tn text;
begin
  select * into l from leagues where id = p_league;
  if l.phase not in ('season','fa') then raise exception 'Trades open after the draft'; end if;
  if a_cap < 0 or b_cap < 0 then raise exception 'Cap amounts cannot be negative'; end if;
  select name into nm from players p where p.id = any(a_gives)
    and not exists(select 1 from contracts c where c.league_id = p_league and c.user_id = a and c.player_id = p.id) limit 1;
  if nm is not null then raise exception '% is no longer on that roster', nm; end if;
  select name into nm from players p where p.id = any(b_gives)
    and not exists(select 1 from contracts c where c.league_id = p_league and c.user_id = b and c.player_id = p.id) limit 1;
  if nm is not null then raise exception '% is no longer on that roster', nm; end if;
  if exists(select 1 from unnest(a_picks) x where not exists(select 1 from rookie_picks r where r.id = x and r.owner = a and r.player_id is null and r.league_id = p_league))
  or exists(select 1 from unnest(b_picks) x where not exists(select 1 from rookie_picks r where r.id = x and r.owner = b and r.player_id is null and r.league_id = p_league)) then
    raise exception 'One of those draft picks is no longer available';
  end if;
  -- money in the window that matters (this season, or next season during free agency)
  select coalesce(sum(case when l.phase = 'fa' then (case when next_years is not null then next_salary when years_left > 1 then salary else 0 end) else salary end),0)
    into a_out from contracts where league_id = p_league and player_id = any(a_gives);
  select coalesce(sum(case when l.phase = 'fa' then (case when next_years is not null then next_salary when years_left > 1 then salary else 0 end) else salary end),0)
    into b_out from contracts where league_id = p_league and player_id = any(b_gives);
  ca := cap_now(l, a) - a_out + b_out + a_cap - b_cap;
  cb := cap_now(l, b) - b_out + a_out + b_cap - a_cap;
  if ca > l.cap then select team_name into tn from league_members where league_id=p_league and user_id=a; raise exception 'The trade puts % over the cap', tn; end if;
  if cb > l.cap then select team_name into tn from league_members where league_id=p_league and user_id=b; raise exception 'The trade puts % over the cap', tn; end if;
  ra := roster_now(l, a) - (select count(*) from contracts where league_id = p_league and player_id = any(a_gives) and (l.phase <> 'fa' or next_years is not null or years_left > 1))
                         + (select count(*) from contracts where league_id = p_league and player_id = any(b_gives) and (l.phase <> 'fa' or next_years is not null or years_left > 1));
  rb := roster_now(l, b) - (select count(*) from contracts where league_id = p_league and player_id = any(b_gives) and (l.phase <> 'fa' or next_years is not null or years_left > 1))
                         + (select count(*) from contracts where league_id = p_league and player_id = any(a_gives) and (l.phase <> 'fa' or next_years is not null or years_left > 1));
  if ra > roster_limit(l) or rb > roster_limit(l) then raise exception 'The trade leaves a roster over % players', roster_limit(l); end if;
end $$;

drop function if exists propose_trade(uuid, uuid, text[], text[], text);
create or replace function propose_trade(p_league uuid, p_to uuid, p_give text[], p_get text[], p_note text default null,
  p_give_picks uuid[] default '{}', p_get_picks uuid[] default '{}', p_give_cap int default 0, p_get_cap int default 0)
returns uuid language plpgsql security definer set search_path = public as $$
declare tid uuid;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  if p_to = auth.uid() or not exists(select 1 from league_members where league_id = p_league and user_id = p_to) then
    raise exception 'Pick another team to trade with';
  end if;
  if coalesce(array_length(p_give,1),0) + coalesce(array_length(p_get,1),0) + coalesce(array_length(p_give_picks,1),0)
     + coalesce(array_length(p_get_picks,1),0) + coalesce(p_give_cap,0) + coalesce(p_get_cap,0) = 0 then
    raise exception 'Add something to the trade';
  end if;
  perform trade_check(p_league, auth.uid(), p_to, coalesce(p_give,'{}'), coalesce(p_get,'{}'), coalesce(p_give_picks,'{}'), coalesce(p_get_picks,'{}'), coalesce(p_give_cap,0), coalesce(p_get_cap,0));
  insert into trades(league_id, proposer, receiver, give_players, get_players, note, give_picks, get_picks, give_cap, get_cap)
  values (p_league, auth.uid(), p_to, coalesce(p_give,'{}'), coalesce(p_get,'{}'), left(p_note, 280),
          coalesce(p_give_picks,'{}'), coalesce(p_get_picks,'{}'), coalesce(p_give_cap,0), coalesce(p_get_cap,0)) returning id into tid;
  return tid;
end $$;

-- cap space moves as a one-season charge on the sender and a credit to the receiver
create or replace function move_cap(l leagues, p_from uuid, p_to uuid, p_amt int) returns void
language plpgsql security definer set search_path = public as $$
declare yrs int := case when l.phase = 'fa' then 2 else 1 end;
begin
  if coalesce(p_amt,0) <= 0 then return; end if;
  insert into dead_money(league_id, user_id, player_name, salary, years_left, kind) values
    (l.id, p_from, 'Cap sent to ' || (select team_name from league_members where league_id = l.id and user_id = p_to), p_amt, yrs, 'cap_trade'),
    (l.id, p_to, 'Cap from ' || (select team_name from league_members where league_id = l.id and user_id = p_from), -p_amt, yrs, 'cap_trade');
end $$;

create or replace function apply_trade(t trades) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; pid text;
begin
  select * into l from leagues where id = t.league_id;
  update contracts set user_id = t.receiver, acquired = 'trade' where league_id = t.league_id and player_id = any(t.give_players);
  update contracts set user_id = t.proposer, acquired = 'trade' where league_id = t.league_id and player_id = any(t.get_players);
  update rookie_picks set owner = t.receiver where id = any(t.give_picks);
  update rookie_picks set owner = t.proposer where id = any(t.get_picks);
  perform move_cap(l, t.proposer, t.receiver, t.give_cap);
  perform move_cap(l, t.receiver, t.proposer, t.get_cap);
  foreach pid in array t.give_players || t.get_players loop
    perform cancel_trades_with(t.league_id, pid);
    perform clear_unlocked_lineups(t.league_id, pid);
  end loop;
  update trades set status = 'cancelled' where league_id = t.league_id and status = 'pending' and id <> t.id
    and (give_picks && (t.give_picks || t.get_picks) or get_picks && (t.give_picks || t.get_picks));
end $$;

create or replace function respond_trade(p_trade uuid, p_accept boolean)
returns void language plpgsql security definer set search_path = public as $$
declare t trades;
begin
  select * into t from trades where id = p_trade for update;
  if t.id is null or t.status <> 'pending' then raise exception 'That trade is no longer open'; end if;
  if t.receiver <> auth.uid() then raise exception 'Only the other team can answer this trade'; end if;
  if not p_accept then update trades set status = 'rejected' where id = p_trade; return; end if;
  perform trade_check(t.league_id, t.proposer, t.receiver, t.give_players, t.get_players, t.give_picks, t.get_picks, t.give_cap, t.get_cap);
  update trades set status = 'accepted' where id = p_trade;
  perform apply_trade(t);
  perform log_event(t.league_id, 'trade', t.proposer, null, jsonb_build_object('trade', t.id), t.receiver);
end $$;

-- ---------- phases ----------
create or replace function advance_phase(p_league uuid)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues; over text;
begin
  select * into l from leagues where id = p_league;
  if l.commissioner is distinct from auth.uid() then raise exception 'Only the commissioner can advance the league'; end if;
  if l.phase = 'season' then
    -- archive the season (the champion trigger does this too when there is one)
    insert into league_seasons(league_id, season, champion, standings, teams)
    values (p_league, l.season, l.champion,
      coalesce((select jsonb_agg(to_jsonb(s)) from league_standings(p_league) s), '[]'),
      coalesce((select jsonb_object_agg(user_id, team_name) from league_members where league_id = p_league), '{}'))
    on conflict (league_id, season) do update set standings = excluded.standings, teams = excluded.teams, champion = coalesce(league_seasons.champion, excluded.champion);
    update leagues set phase = 'fa', rookie_status = null where id = p_league;
    update trades set status = 'cancelled' where league_id = p_league and status = 'pending';
  elsif l.phase = 'fa' then
    if l.rookie_status = 'draft' then raise exception 'Finish the rookie draft first'; end if;
    select string_agg(m.team_name || ' (' || team_roster_next(p_league, m.user_id) || ')', ', ') into over
    from league_members m where m.league_id = p_league and team_roster_next(p_league, m.user_id) > l.roster_size;
    if over is not null then raise exception 'These teams must cut down to % players first: %', l.roster_size, over; end if;
    select string_agg(m.team_name, ', ') into over
    from league_members m where m.league_id = p_league and team_cap_next(p_league, m.user_id) > l.cap;
    if over is not null then raise exception 'These teams are over next season''s cap: %', over; end if;
    update contracts set years_left = years_left - 1 where league_id = p_league;
    update contracts set salary = next_salary, years_left = next_years,
      acquired = case when next_tag then 'tag' when acquired in ('rookie','fa') then acquired else 'extension' end, signed_season = l.season + 1
    where league_id = p_league and next_years is not null;
    update contracts set next_salary = null, next_years = null, next_tag = false where league_id = p_league;
    delete from contracts where league_id = p_league and years_left <= 0;
    update dead_money set years_left = years_left - 1 where league_id = p_league;
    delete from dead_money where league_id = p_league and years_left <= 0;
    update trades set status = 'cancelled' where league_id = p_league and status = 'pending';
    delete from rookie_picks where league_id = p_league and season <= l.season + 1 and player_id is null;
    update leagues set phase = 'season', season = season + 1, start_week = 1, reg_end = 14, champion = null, rookie_status = null where id = p_league;
    perform make_schedule(p_league);
    perform make_rookie_picks(p_league, l.season + 3);
  else
    raise exception 'The league moves to the season when the draft ends';
  end if;
end $$;

-- ---------- commissioner tools ----------
create or replace function must_commish(p_league uuid) returns leagues
language plpgsql stable security definer set search_path = public as $$
declare l leagues;
begin
  select * into l from leagues where id = p_league;
  if l.commissioner is distinct from auth.uid() then raise exception 'Only the commissioner can do that'; end if;
  return l;
end $$;

create or replace function commish_undo_pick(p_league uuid) returns text
language plpgsql security definer set search_path = public as $$
declare l leagues := must_commish(p_league); pk draft_picks; rp rookie_picks; nm text;
begin
  if l.phase = 'draft' then
    select * into pk from draft_picks where league_id = p_league and player_id is not null order by pick_no desc limit 1;
    if pk.pick_no is null then raise exception 'No picks to undo'; end if;
    -- auto-draft would just re-make the pick, so turn it off for that team
    update league_members set autodraft = false where league_id = p_league and user_id = pk.user_id;
    delete from contracts where league_id = p_league and player_id = pk.player_id;
    update draft_picks set player_id = null where league_id = p_league and pick_no = pk.pick_no;
    update leagues set pick_deadline = case when pick_seconds > 0 then now() + make_interval(secs => pick_seconds) end where id = p_league;
    select name into nm from players where id = pk.player_id;
  elsif l.rookie_status in ('draft','done') then
    select * into rp from rookie_picks where league_id = p_league and season = l.season + 1 and (player_id is not null or skipped) order by pick_no desc limit 1;
    if rp.id is null then raise exception 'No rookie picks to undo'; end if;
    update league_members set autodraft = false where league_id = p_league and user_id = rp.owner;
    delete from contracts where league_id = p_league and player_id = rp.player_id and acquired = 'rookie';
    update rookie_picks set player_id = null, made_at = null, skipped = false where id = rp.id;
    update leagues set rookie_status = 'draft', pick_deadline = case when pick_seconds > 0 then now() + make_interval(secs => pick_seconds) end where id = p_league;
    select name into nm from players where id = rp.player_id;
  else
    raise exception 'There is no draft running';
  end if;
  perform log_event(p_league, 'commish', auth.uid(), null, jsonb_build_object('action', 'undo_pick', 'player', nm));
  return nm;
end $$;

create or replace function commish_cancel_trade(p_trade uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t trades; l leagues;
begin
  select * into t from trades where id = p_trade;
  l := must_commish(t.league_id);
  if t.status <> 'pending' then raise exception 'Only open offers can be vetoed'; end if;
  update trades set status = 'cancelled' where id = p_trade;
  perform log_event(t.league_id, 'commish', auth.uid(), null, jsonb_build_object('action', 'veto', 'trade', t.id), t.proposer);
end $$;

-- undo an accepted trade, as long as everything is still where the trade put it
create or replace function commish_reverse_trade(p_trade uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t trades; l leagues; back trades;
begin
  select * into t from trades where id = p_trade for update;
  l := must_commish(t.league_id);
  if t.status <> 'accepted' then raise exception 'Only accepted trades can be reversed'; end if;
  if exists(select 1 from unnest(t.give_players) x where not exists(select 1 from contracts c where c.league_id = t.league_id and c.player_id = x and c.user_id = t.receiver))
  or exists(select 1 from unnest(t.get_players) x where not exists(select 1 from contracts c where c.league_id = t.league_id and c.player_id = x and c.user_id = t.proposer))
  or exists(select 1 from unnest(t.give_picks) x where not exists(select 1 from rookie_picks r where r.id = x and r.owner = t.receiver and r.player_id is null))
  or exists(select 1 from unnest(t.get_picks) x where not exists(select 1 from rookie_picks r where r.id = x and r.owner = t.proposer and r.player_id is null)) then
    raise exception 'Some of those players or picks have moved since, so it cannot be reversed';
  end if;
  back := t; back.proposer := t.receiver; back.receiver := t.proposer;
  back.give_players := t.give_players; back.get_players := t.get_players;
  -- flip: what the receiver got goes back to the proposer
  update contracts set user_id = t.proposer where league_id = t.league_id and player_id = any(t.give_players);
  update contracts set user_id = t.receiver where league_id = t.league_id and player_id = any(t.get_players);
  update rookie_picks set owner = t.proposer where id = any(t.give_picks);
  update rookie_picks set owner = t.receiver where id = any(t.get_picks);
  delete from dead_money where league_id = t.league_id and kind = 'cap_trade' and user_id in (t.proposer, t.receiver)
    and abs(salary) in (t.give_cap, t.get_cap) and (t.give_cap > 0 or t.get_cap > 0);
  update trades set status = 'cancelled', note = coalesce(note || ' ', '') || '[reversed by commissioner]' where id = p_trade;
  perform log_event(t.league_id, 'commish', auth.uid(), null, jsonb_build_object('action', 'reverse', 'trade', t.id), t.proposer);
end $$;

create or replace function commish_edit_contract(p_league uuid, p_player text, p_salary int, p_years int) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues := must_commish(p_league); c contracts;
begin
  select * into c from contracts where league_id = p_league and player_id = p_player;
  if c.player_id is null then raise exception 'Nobody has that player'; end if;
  if p_salary < 0 or p_salary > l.max_salary or p_years < 1 or p_years > 5 then raise exception 'Salary $0–$% and 1–5 years', l.max_salary; end if;
  update contracts set salary = p_salary, years_left = p_years where league_id = p_league and player_id = p_player;
  perform log_event(p_league, 'commish', auth.uid(), p_player, jsonb_build_object('action', 'edit', 'from', c.salary || ' x ' || c.years_left, 'to', p_salary || ' x ' || p_years), c.user_id);
end $$;

create or replace function commish_drop_player(p_league uuid, p_player text) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues := must_commish(p_league); c contracts;
begin
  select * into c from contracts where league_id = p_league and player_id = p_player;
  if c.player_id is null then raise exception 'Nobody has that player'; end if;
  delete from contracts where league_id = p_league and player_id = p_player;
  perform cancel_trades_with(p_league, p_player);
  perform clear_unlocked_lineups(p_league, p_player);
  perform log_event(p_league, 'commish', auth.uid(), p_player, jsonb_build_object('action', 'drop'), c.user_id);
end $$;

-- hand a team to someone new: the commissioner makes a one-time code, the new owner enters it
create or replace function commish_claim_code(p_league uuid, p_user uuid) returns text
language plpgsql security definer set search_path = public as $$
declare l leagues := must_commish(p_league); code text;
begin
  if not exists(select 1 from league_members where league_id = p_league and user_id = p_user) then raise exception 'No such team'; end if;
  code := upper(substr(encode(gen_random_bytes(6), 'hex'), 1, 8));
  update league_members set claim_code = code where league_id = p_league and user_id = p_user;
  return code;
end $$;

create or replace function claim_team(p_code text, p_team text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare m league_members; me uuid := auth.uid(); lid uuid; old uuid;
begin
  if me is null then raise exception 'Sign in first'; end if;
  select * into m from league_members where claim_code = upper(trim(p_code));
  if m.user_id is null then raise exception 'That team code is not valid'; end if;
  lid := m.league_id; old := m.user_id;
  if exists(select 1 from league_members where league_id = lid and user_id = me) then raise exception 'You already have a team in this league'; end if;
  update league_members set user_id = me, claim_code = null, team_name = coalesce(nullif(trim(p_team),''), team_name) where league_id = lid and user_id = old;
  update contracts set user_id = me where league_id = lid and user_id = old;
  update dead_money set user_id = me where league_id = lid and user_id = old;
  update draft_picks set user_id = me where league_id = lid and user_id = old;
  update rookie_picks set owner = me where league_id = lid and owner = old;
  update rookie_picks set original_user = me where league_id = lid and original_user = old;
  update lineups set user_id = me where league_id = lid and user_id = old;
  update negotiations set user_id = me where league_id = lid and user_id = old;
  update trades set proposer = me where league_id = lid and proposer = old;
  update trades set receiver = me where league_id = lid and receiver = old;
  update matchups set home = me where league_id = lid and home = old;
  update matchups set away = me where league_id = lid and away = old;
  update draft_queue set user_id = me where league_id = lid and user_id = old;
  update leagues set commissioner = me where id = lid and commissioner = old;
  update leagues set champion = me where id = lid and champion = old;
  update league_seasons set champion = me where league_id = lid and champion = old;
  perform log_event(lid, 'claim', me, null, jsonb_build_object('team', m.team_name), old);
  return lid;
end $$;

create or replace function commish_transfer(p_league uuid, p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues := must_commish(p_league);
begin
  if not exists(select 1 from league_members where league_id = p_league and user_id = p_user) then raise exception 'No such team'; end if;
  update leagues set commissioner = p_user where id = p_league;
  perform log_event(p_league, 'commish', auth.uid(), null, jsonb_build_object('action', 'transfer'), p_user);
end $$;

create or replace function commish_remove_team(p_league uuid, p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues := must_commish(p_league);
begin
  if l.phase <> 'setup' then raise exception 'Teams can only be removed before the draft. Hand the team to a new owner instead.'; end if;
  if p_user = l.commissioner then raise exception 'Transfer the commissioner role first'; end if;
  delete from league_members where league_id = p_league and user_id = p_user;
end $$;

-- ---------- read helpers ----------
create or replace function league_snapshot(p_league uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l leagues; isc boolean;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league;
  isc := l.commissioner = auth.uid();
  return jsonb_build_object(
    'now', now(),
    'league', to_jsonb(l) || jsonb_build_object('week', least(greatest(nfl_current_week(l.season), l.start_week), l.reg_end + 2)),
    'members', coalesce((select jsonb_agg(jsonb_build_object('user_id',m.user_id,'team',m.team_name,'slot',m.slot,'name',p.display_name,
        'autodraft',m.autodraft,'tag_used',m.tag_season = l.season,'free_cut_used',m.free_cut_season = l.season,
        'cap_used',team_cap_used(p_league,m.user_id),'roster',team_roster_count(p_league,m.user_id),
        'cap_next',team_cap_next(p_league,m.user_id),'roster_next',team_roster_next(p_league,m.user_id),
        'claim_code', case when isc then m.claim_code end) order by m.slot nulls last, m.team_name)
      from league_members m join profiles p on p.id = m.user_id where m.league_id = p_league), '[]'),
    'contracts', coalesce((select jsonb_agg(jsonb_build_object('player_id',c.player_id,'user_id',c.user_id,'salary',c.salary,'years_left',c.years_left,
        'acquired',c.acquired,'next_salary',c.next_salary,'next_years',c.next_years,'next_tag',c.next_tag)) from contracts c where c.league_id = p_league), '[]'),
    'dead', coalesce((select jsonb_agg(to_jsonb(d)) from dead_money d where d.league_id = p_league), '[]'),
    'picks', case when l.phase = 'draft' then coalesce((select jsonb_agg(jsonb_build_object('pick_no',k.pick_no,'round',k.round,'user_id',k.user_id,'player_id',k.player_id) order by k.pick_no)
        from draft_picks k where k.league_id = p_league), '[]') else '[]' end,
    'rookie_picks', coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'season',r.season,'round',r.round,'original',r.original_user,'owner',r.owner,
        'pick_no',r.pick_no,'player_id',r.player_id,'skipped',r.skipped) order by r.season, r.pick_no nulls last, r.round)
        from rookie_picks r where r.league_id = p_league and r.season > l.season), '[]'),
    'queue', coalesce((select jsonb_agg(q.player_id order by q.rank) from draft_queue q where q.league_id = p_league and q.user_id = auth.uid()), '[]'),
    'standings', coalesce((select jsonb_agg(to_jsonb(s)) from league_standings(p_league) s), '[]'),
    'trades', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from trades t where t.league_id = p_league
        and (t.proposer = auth.uid() or t.receiver = auth.uid() or t.status = 'accepted' or isc) and t.created_at > now() - interval '120 days'), '[]'));
end $$;

create or replace function league_feed(p_league uuid, p_before bigint default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  return coalesce((select jsonb_agg(to_jsonb(e) order by e.id desc) from
    (select * from league_events where league_id = p_league and (p_before is null or id < p_before) order by id desc limit 60) e), '[]');
end $$;

create or replace function league_history(p_league uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  return jsonb_build_object(
    'seasons', coalesce((select jsonb_agg(to_jsonb(s) order by s.season desc) from league_seasons s where s.league_id = p_league), '[]'),
    -- every finished regular-season and playoff game, all seasons
    'games', coalesce((select jsonb_agg(jsonb_build_object('season',m.season,'week',m.week,'kind',m.kind,'home',m.home,'away',m.away,'hp',m.home_pts,'ap',m.away_pts))
       from matchups m where m.league_id = p_league and week_final(m.season, m.week)), '[]'),
    'contracts', coalesce((select jsonb_agg(jsonb_build_object('at',e.at,'kind',e.kind,'user',e.actor,'player',e.player_id,'data',e.data) order by e.at desc)
       from league_events e where e.league_id = p_league and e.kind in ('sign','extend','tag','release')), '[]'));
end $$;

-- ---------- permissions ----------
do $$
declare f record;
begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prokind = 'f' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
grant execute on function
  create_league(text,text,int,int,int), join_league(text,text), rename_team(uuid,text), league_settings(uuid,int,int),
  start_draft(uuid), draft_pick_player(uuid,text,int,int), draft_expire(uuid), set_autodraft(uuid,uuid,boolean), set_queue(uuid,text[]),
  make_offer(uuid,text,int,int), take_counter(uuid,text,int), use_tag(uuid,text), release_player(uuid,text,boolean),
  set_lineup(uuid,int,jsonb), propose_trade(uuid,uuid,text[],text[],text,uuid[],uuid[],int,int), respond_trade(uuid,boolean), cancel_trade(uuid),
  advance_phase(uuid), league_snapshot(uuid), week_view(uuid,int), league_feed(uuid,bigint), league_history(uuid),
  start_rookie_draft(uuid), rookie_pick(uuid,text),
  commish_undo_pick(uuid), commish_cancel_trade(uuid), commish_reverse_trade(uuid), commish_edit_contract(uuid,text,int,int),
  commish_drop_player(uuid,text), commish_claim_code(uuid,uuid), claim_team(text,text), commish_transfer(uuid,uuid), commish_remove_team(uuid,uuid)
to authenticated;
grant execute on function is_member(uuid) to authenticated;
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
