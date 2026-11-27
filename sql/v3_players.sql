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
