-- No auto lineups: a team's lineup is only what its owner saved. Empty slots score 0.
create or replace function get_lineup(p_league uuid, p_user uuid, p_season int, p_week int)
returns table(slot text, player_id text) language sql stable security definer set search_path = public as $$
  select s.slot, lu.player_id from unnest(lineup_slots()) with ordinality s(slot, o)
    left join lineups lu on lu.league_id = p_league and lu.user_id = p_user and lu.season = p_season and lu.week = p_week and lu.slot = s.slot
  order by s.o;
$$;

-- nothing gets filled in for anyone anymore
create or replace function materialize_lineups(p_season int, p_week int) returns void
language sql security definer set search_path = public as $$ select null::void; $$;

-- alerts: empty spots (from the day before the first kickoff) and starters who are out or on bye
create or replace function lineup_alerts() returns void
language plpgsql security definer set search_path = public as $$
declare r record; yr int := espn_season(); w int := nfl_current_week(espn_season()); first_ko timestamptz;
begin
  select min(kickoff) into first_ko from nfl_games where season = yr and week = w;
  if first_ko is not null and first_ko - now() < interval '24 hours' then
    for r in select m.league_id, u.uid, (select count(*) from get_lineup(m.league_id, u.uid, m.season, m.week) g where g.player_id is null) empty
             from matchups m join leagues l on l.id = m.league_id cross join lateral (values (m.home), (m.away)) u(uid)
             where m.season = yr and m.week = w and l.phase = 'season' loop
      if r.empty > 0 then
        perform notify(r.uid, 'Set your lineup', r.empty || ' empty ' || case when r.empty = 1 then 'spot' else 'spots' end || ' in your week ' || w || ' lineup. Empty spots score 0.',
          '#/l/' || r.league_id || '/lineup', 'empty:' || r.league_id || ':' || r.uid || ':' || yr || ':' || w);
      end if;
    end loop;
  end if;
  for r in
    select m.league_id, u.uid, p.id pid, p.name pname,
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
revoke all on function get_lineup(uuid,uuid,int,int), materialize_lineups(int,int), lineup_alerts() from public, anon, authenticated;
