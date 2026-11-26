-- ===== v2 lineups, scoring, ESPN feed, standings, playoffs =====
create or replace function slot_ok(p_slot text, p_pos text) returns boolean language sql immutable as $$
  select case
    when p_slot = 'QB' then p_pos = 'QB'
    when p_slot like 'RB%' then p_pos = 'RB'
    when p_slot like 'WR%' then p_pos = 'WR'
    when p_slot = 'TE' then p_pos = 'TE'
    when p_slot like 'FLEX%' then p_pos in ('RB','WR','TE')
    when p_slot = 'SF' then p_pos in ('QB','RB','WR','TE')
    else false end;
$$;
create or replace function lineup_slots() returns text[] language sql immutable as $$
  select array['QB','RB1','RB2','WR1','WR2','TE','FLEX1','FLEX2','SF'];
$$;

-- fantasy points: 1 per catch (1.5 for tight ends)
create or replace function fpts(s jsonb, p_pos text) returns numeric language sql immutable as $$
  select round(
      coalesce((s->>'pass_yds')::numeric,0) * .04 + coalesce((s->>'pass_td')::numeric,0) * 4
    - coalesce((s->>'int')::numeric,0) * 2
    + coalesce((s->>'rush_yds')::numeric,0) * .1 + coalesce((s->>'rush_td')::numeric,0) * 6
    + coalesce((s->>'rec')::numeric,0) * (case when p_pos = 'TE' then 1.5 else 1 end)
    + coalesce((s->>'rec_yds')::numeric,0) * .1 + coalesce((s->>'rec_td')::numeric,0) * 6
    - coalesce((s->>'fum_lost')::numeric,0) * 2 + coalesce((s->>'ret_td')::numeric,0) * 6, 2);
$$;

-- best lineup by season scoring average, skipping IR and bye weeks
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
      and (not has_games or exists(select 1 from nfl_games g where g.season = p_season and g.week = p_week and (g.home = p.nfl_team or g.away = p.nfl_team)))
    order by coalesce(nullif(p.ppg,0), p.ppg_prev, 0) desc
    limit 1;
    if pick is not null then used := used || pick; end if;
    slot := s; player_id := pick; return next; pick := null;
  end loop;
end $$;

create or replace function get_lineup(p_league uuid, p_user uuid, p_season int, p_week int)
returns table(slot text, player_id text) language sql stable security definer set search_path = public as $$
  select s.slot, lu.player_id from unnest(lineup_slots()) with ordinality s(slot, o)
    left join lineups lu on lu.league_id = p_league and lu.user_id = p_user and lu.season = p_season and lu.week = p_week and lu.slot = s.slot
  where exists(select 1 from lineups x where x.league_id = p_league and x.user_id = p_user and x.season = p_season and x.week = p_week)
  union all
  select a.slot, a.player_id from auto_lineup(p_league, p_user, p_season, p_week) a
  where not exists(select 1 from lineups x where x.league_id = p_league and x.user_id = p_user and x.season = p_season and x.week = p_week);
$$;

create or replace function set_lineup(p_league uuid, p_week int, p_slots jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues; s text; nw text; od text; cur jsonb; seen text[] := '{}'; ppos text; pname text;
begin
  select * into l from leagues where id = p_league;
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  if l.phase = 'setup' or l.phase = 'draft' then raise exception 'Lineups open after the draft'; end if;
  if not exists(select 1 from matchups m where m.league_id = p_league and m.season = l.season and m.week = p_week
                and auth.uid() in (m.home, m.away)) then raise exception 'You have no game in week %', p_week; end if;
  select coalesce(jsonb_object_agg(g.slot, g.player_id), '{}') into cur from get_lineup(p_league, auth.uid(), l.season, p_week) g;
  foreach s in array lineup_slots() loop
    nw := nullif(p_slots->>s, '');
    od := cur->>s;
    if nw is not null then
      if nw = any(seen) then raise exception 'A player can only fill one slot'; end if;
      seen := seen || nw;
    end if;
    continue when nw is not distinct from od;
    if od is not null and player_locked(od, l.season, p_week) then
      select name into pname from players where id = od;
      raise exception '%''s game has started, so he stays in his slot', pname;
    end if;
    if nw is not null then
      select p.pos, p.name into ppos, pname from players p where p.id = nw;
      if not exists(select 1 from contracts where league_id = p_league and user_id = auth.uid() and player_id = nw) then
        raise exception '% is not on your roster', coalesce(pname, 'That player');
      end if;
      if not slot_ok(s, ppos) then raise exception '% (%) cannot play %', pname, ppos, s; end if;
      if player_locked(nw, l.season, p_week) and not exists(select 1 from jsonb_each_text(cur) e where e.value = nw) then
        raise exception '%''s game has started', pname;
      end if;
    end if;
  end loop;
  delete from lineups where league_id = p_league and user_id = auth.uid() and season = l.season and week = p_week;
  insert into lineups(league_id, user_id, season, week, slot, player_id)
  select p_league, auth.uid(), l.season, p_week, s2, nullif(p_slots->>s2, '') from unnest(lineup_slots()) s2;
end $$;

-- freeze auto lineups once a week kicks off, so nobody's lineup shifts mid-week
create or replace function materialize_lineups(p_season int, p_week int) returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  if not exists(select 1 from nfl_games where season = p_season and week = p_week and kickoff <= now()) then return; end if;
  for r in select m.league_id, u.uid from matchups m cross join lateral (values (m.home), (m.away)) u(uid)
           where m.season = p_season and m.week = p_week
             and not exists(select 1 from lineups x where x.league_id = m.league_id and x.user_id = u.uid and x.season = p_season and x.week = p_week) loop
    insert into lineups(league_id, user_id, season, week, slot, player_id)
    select r.league_id, r.uid, p_season, p_week, a.slot, a.player_id from auto_lineup(r.league_id, r.uid, p_season, p_week) a
    on conflict do nothing;
  end loop;
end $$;

create or replace function team_week_points(p_league uuid, p_user uuid, p_season int, p_week int) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(sum(s.pts), 0) from get_lineup(p_league, p_user, p_season, p_week) g
    join player_week_stats s on s.player_id = g.player_id and s.season = p_season and s.week = p_week;
$$;

create or replace function update_scores(p_season int, p_week int) returns void
language sql security definer set search_path = public as $$
  update matchups m set home_pts = team_week_points(m.league_id, m.home, m.season, m.week),
                        away_pts = team_week_points(m.league_id, m.away, m.season, m.week)
  where m.season = p_season and m.week = p_week;
$$;

create or replace function league_standings(p_league uuid)
returns table(user_id uuid, w int, l int, t int, pf numeric, pa numeric) language sql stable security definer set search_path = public as $$
  with lg as (select * from leagues where id = p_league),
  g as (select m.home u, m.home_pts f, m.away_pts a from matchups m, lg where m.league_id = p_league and m.season = lg.season and m.kind = 'reg' and week_final(m.season, m.week)
        union all
        select m.away, m.away_pts, m.home_pts from matchups m, lg where m.league_id = p_league and m.season = lg.season and m.kind = 'reg' and week_final(m.season, m.week))
  select mem.user_id,
    count(*) filter (where g.f > g.a)::int, count(*) filter (where g.f < g.a)::int, count(*) filter (where g.f = g.a)::int,
    coalesce(sum(g.f),0), coalesce(sum(g.a),0)
  from league_members mem left join g on g.u = mem.user_id
  where mem.league_id = p_league
  group by mem.user_id
  order by 2 desc, 4 desc, 5 desc;
$$;

-- top four make the playoffs after a week-14 regular season: semis week 15, final week 16
create or replace function check_playoffs(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; seeds uuid[]; m1 matchups; m2 matchups; w1 uuid; w2 uuid; l1 uuid; l2 uuid; f matchups;
begin
  select * into l from leagues where id = p_league;
  if l.phase <> 'season' or l.champion is not null then return; end if;
  if not week_final(l.season, l.reg_end) then return; end if;
  select array_agg(s.user_id) into seeds from league_standings(p_league) s;
  if l.reg_end >= 16 then
    update leagues set champion = seeds[1] where id = p_league; return;
  end if;
  if not exists(select 1 from matchups where league_id = p_league and season = l.season and kind = 'semi') then
    insert into matchups(league_id, season, week, home, away, kind) values
      (p_league, l.season, l.reg_end + 1, seeds[1], seeds[4], 'semi'),
      (p_league, l.season, l.reg_end + 1, seeds[2], seeds[3], 'semi');
    return;
  end if;
  if not week_final(l.season, l.reg_end + 1) then return; end if;
  if not exists(select 1 from matchups where league_id = p_league and season = l.season and kind = 'final') then
    select * into m1 from matchups where league_id = p_league and season = l.season and kind = 'semi' and home = seeds[1];
    select * into m2 from matchups where league_id = p_league and season = l.season and kind = 'semi' and home = seeds[2];
    w1 := case when m1.away_pts > m1.home_pts then m1.away else m1.home end;  l1 := case when w1 = m1.home then m1.away else m1.home end;
    w2 := case when m2.away_pts > m2.home_pts then m2.away else m2.home end;  l2 := case when w2 = m2.home then m2.away else m2.home end;
    insert into matchups(league_id, season, week, home, away, kind) values
      (p_league, l.season, l.reg_end + 2, w1, w2, 'final'), (p_league, l.season, l.reg_end + 2, l1, l2, 'third');
    return;
  end if;
  if not week_final(l.season, l.reg_end + 2) then return; end if;
  select * into f from matchups where league_id = p_league and season = l.season and kind = 'final';
  update leagues set champion = case when f.away_pts > f.home_pts then f.away else f.home end where id = p_league;
end $$;

-- ---------- ESPN feed (unofficial public JSON, pulled from inside the database) ----------
create or replace function espn_season() returns int language sql stable as $$
  select (extract(year from now()) - case when extract(month from now()) < 3 then 1 else 0 end)::int;
$$;
create or replace function espn_get(p_kind text, p_ref text, p_url text) returns void
language plpgsql security definer set search_path = public, net as $$
declare rid bigint;
begin
  rid := net.http_get(url := p_url, timeout_milliseconds := 15000);
  insert into espn_requests(id, kind, ref) values (rid, p_kind, p_ref) on conflict do nothing;
end $$;

create or replace function espn_take_board(js jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare e jsonb; wk int; yr int; st int; h jsonb; a jsonb;
begin
  yr := (js->'season'->>'year')::int; st := (js->'season'->>'type')::int; wk := (js->'week'->>'number')::int;
  if st is distinct from 2 or wk is null then return; end if;
  for e in select * from jsonb_array_elements(js->'events') loop
    select c into h from jsonb_array_elements(e->'competitions'->0->'competitors') c where c->>'homeAway' = 'home';
    select c into a from jsonb_array_elements(e->'competitions'->0->'competitors') c where c->>'homeAway' = 'away';
    insert into nfl_games(event_id, season, week, home, away, kickoff, state, completed, home_score, away_score)
    values (e->>'id', yr, wk, espn_team(h->'team'->>'abbreviation'), espn_team(a->'team'->>'abbreviation'), (e->>'date')::timestamptz,
            e->'status'->'type'->>'state', (e->'status'->'type'->>'completed')::boolean,
            nullif(h->>'score','')::int, nullif(a->>'score','')::int)
    on conflict (event_id) do update set kickoff = excluded.kickoff, state = excluded.state, completed = excluded.completed,
      home_score = excluded.home_score, away_score = excluded.away_score, week = excluded.week, season = excluded.season,
      home = excluded.home, away = excluded.away;
  end loop;
end $$;

create or replace function espn_take_summary(p_event text, js jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare g nfl_games; r record; pid text; done boolean;
begin
  select * into g from nfl_games where event_id = p_event;
  if g.event_id is null then return; end if;
  for r in
    with cat as (
      select t->'team'->>'abbreviation' tm, c->>'name' cn, c->'keys' ks, a
      from jsonb_array_elements(js->'boxscore'->'players') t, jsonb_array_elements(t->'statistics') c, jsonb_array_elements(c->'athletes') a
      where c->>'name' in ('passing','rushing','receiving','fumbles','kickReturns','puntReturns')),
    kv as (
      select tm, a->'athlete'->>'id' eid, a->'athlete'->>'displayName' nm, cn, ks->>(i::int - 1) k,
             nullif(regexp_replace(v, '[^0-9.-]', '', 'g'), '')::numeric val
      from cat, jsonb_array_elements_text(a->'stats') with ordinality x(v, i)
      where ks->>(i::int - 1) in ('passingYards','passingTouchdowns','interceptions','rushingYards','rushingTouchdowns',
                                  'receptions','receivingYards','receivingTouchdowns','fumblesLost','kickReturnTouchdowns','puntReturnTouchdowns'))
    select eid, max(nm) nm, max(tm) tm, bool_or(cn in ('passing','rushing','receiving')) skill,
      jsonb_strip_nulls(jsonb_build_object(
        'pass_yds', sum(val) filter (where cn='passing' and k='passingYards'),
        'pass_td',  sum(val) filter (where cn='passing' and k='passingTouchdowns'),
        'int',      sum(val) filter (where cn='passing' and k='interceptions'),
        'rush_yds', sum(val) filter (where k='rushingYards'),
        'rush_td',  sum(val) filter (where k='rushingTouchdowns'),
        'rec',      sum(val) filter (where k='receptions'),
        'rec_yds',  sum(val) filter (where k='receivingYards'),
        'rec_td',   sum(val) filter (where k='receivingTouchdowns'),
        'fum_lost', sum(val) filter (where k='fumblesLost'),
        'ret_td',   sum(val) filter (where k in ('kickReturnTouchdowns','puntReturnTouchdowns')))) stats
    from kv group by eid
  loop
    continue when not r.skill;
    select id into pid from players where espn_id = r.eid;
    if pid is null then
      select min(id) into pid from players where norm_name(name) = norm_name(r.nm) and nfl_team = espn_team(r.tm) and espn_id is null
        having count(*) = 1;
      if pid is null then
        select min(id) into pid from players where norm_name(name) = norm_name(r.nm) and espn_id is null having count(*) = 1;
      end if;
      if pid is not null then update players set espn_id = r.eid where id = pid;
      else insert into espn_unmatched(espn_id, name, team) values (r.eid, r.nm, r.tm) on conflict do nothing; end if;
    end if;
    continue when pid is null;
    insert into player_week_stats(season, week, player_id, pts, stats, event_id)
    values (g.season, g.week, pid, fpts(r.stats, (select pos from players where id = pid)), r.stats, p_event)
    on conflict (season, week, player_id) do update set pts = excluded.pts, stats = excluded.stats, event_id = excluded.event_id;
  end loop;
  done := coalesce((js->'header'->'competitions'->0->'status'->'type'->>'completed')::boolean, false);
  update nfl_games set pulled_at = now(), finalized = (finalized or done) where event_id = p_event;
end $$;

create or replace function espn_tick() returns void
language plpgsql security definer set search_path = public, net as $$
declare r record; yr int := espn_season(); w int; touched int[] := '{}'; js jsonb; g record; i int;
begin
  -- 1) read finished responses
  for r in select q.id, q.kind, q.ref, h.status_code, h.content from espn_requests q join net._http_response h on h.id = q.id loop
    begin
      if r.status_code = 200 then
        js := r.content::jsonb;
        if r.kind = 'board' then perform espn_take_board(js);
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

  -- 2) ask for fresh data: this week's scoreboard, the full schedule when missing, box scores for live/just-finished games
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

  -- 3) lineups, scores, playoffs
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
