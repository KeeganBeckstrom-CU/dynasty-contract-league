-- one-time setup for Keegan's mock league: a few trades and opening lineups (run after the draft finishes)
do $$
declare
  lid uuid := 'cdbbb9d5-c33a-4b21-8452-6fe86f9cf6cb';
  me_uid uuid; wk int; yr int; m record; t uuid; a uuid; b uuid; pa text; pb text; pa2 text; pb2 text;
  slots jsonb; used text[]; pid text; s text;
  bad text[] := array['Out','Injured Reserve','Doubtful','Suspended'];
begin
  select commissioner, season into me_uid, yr from leagues where id = lid;
  perform _set_actor(me_uid);
  wk := (league_snapshot(lid)->'league'->>'week')::int;

  -- helper picks: a team's Nth most expensive player at a position
  -- trade 1 (done): Keegan's WR2 for Gridiron Goons' RB2, close in salary
  a := me_uid; select user_id into b from league_members where league_id = lid and team_name = 'Gridiron Goons';
  select player_id into pa from contracts c join players p on p.id = c.player_id where c.league_id = lid and c.user_id = a and p.pos = 'WR' order by c.salary desc offset 1 limit 1;
  select c.player_id into pb from contracts c join players p on p.id = c.player_id where c.league_id = lid and c.user_id = b and p.pos = 'RB'
    order by abs(c.salary - (select salary from contracts where league_id = lid and player_id = pa)) limit 1;
  perform _set_actor(a); t := propose_trade(lid, b, array[pa], array[pb], 'Need RB depth. You need a WR. Let''s talk.', '{}', '{}', 0, 0);
  perform _set_actor(b); perform respond_trade(t, true);

  -- trade 2 (done): 2-for-2 between Cap Casualties and Taxi Squad Titans
  select user_id into a from league_members where league_id = lid and team_name = 'Cap Casualties';
  select user_id into b from league_members where league_id = lid and team_name = 'Taxi Squad Titans';
  select c.player_id into pa from contracts c join players p on p.id = c.player_id where c.league_id = lid and c.user_id = a and p.pos = 'QB' order by c.salary desc limit 1;
  select c.player_id into pa2 from contracts c join players p on p.id = c.player_id where c.league_id = lid and c.user_id = a and p.pos = 'TE' order by c.salary desc limit 1;
  select c.player_id into pb from contracts c join players p on p.id = c.player_id where c.league_id = lid and c.user_id = b and p.pos = 'WR'
    order by abs((select sum(salary) * 0.6 from contracts where league_id = lid and player_id in (pa, pa2)) - c.salary) limit 1;
  select c.player_id into pb2 from contracts c join players p on p.id = c.player_id where c.league_id = lid and c.user_id = b and p.pos = 'RB' and c.player_id <> pb
    order by abs((select sum(salary) from contracts where league_id = lid and player_id in (pa, pa2)) - (select salary from contracts where league_id = lid and player_id = pb) - c.salary) limit 1;
  perform _set_actor(a); t := propose_trade(lid, b, array[pa, pa2], array[pb, pb2], 'My QB and TE for a WR and RB. Balanced money.', '{}', '{}', 0, 0);
  perform _set_actor(b); perform respond_trade(t, true);

  -- trade 3 (done): Red Zone Rejects send a star plus cap help to Fourth & Long
  select user_id into a from league_members where league_id = lid and team_name = 'Red Zone Rejects';
  select user_id into b from league_members where league_id = lid and team_name = 'Fourth & Long';
  select c.player_id into pa from contracts c where c.league_id = lid and c.user_id = a order by c.salary desc limit 1;
  select c.player_id into pb from contracts c where c.league_id = lid and c.user_id = b order by abs(c.salary - (select salary from contracts where league_id = lid and player_id = pa)), c.salary desc limit 1;
  perform _set_actor(a); t := propose_trade(lid, b, array[pa], array[pb], 'Star swap. Throwing in $1M of cap.', '{}', '{}', 10, 0);
  perform _set_actor(b); perform respond_trade(t, true);

  -- trade 4 (left open): Dead Money Dynasty offers Keegan a deal to accept or decline
  select user_id into a from league_members where league_id = lid and team_name = 'Dead Money Dynasty';
  select x.player_id, y.player_id into pa, pb from contracts x join players px on px.id = x.player_id, contracts y join players py on py.id = y.player_id
   where x.league_id = lid and x.user_id = a and px.pos = 'TE' and y.league_id = lid and y.user_id = me_uid and py.pos = 'RB' and x.salary >= 40 and y.salary >= 40
   order by abs(x.salary - y.salary) limit 1;
  perform _set_actor(a); perform propose_trade(lid, me_uid, array[pa], array[pb], 'Your RB for my TE. I''ll eat the salary difference.', '{}', '{}',
    greatest(0, (select salary from contracts where league_id = lid and player_id = pa) - (select salary from contracts where league_id = lid and player_id = pb)), 0);

  -- opening lineups for every team: best healthy players by points per game
  for m in select user_id from league_members where league_id = lid loop
    slots := '{}'; used := '{}';
    foreach s in array array['QB','RB1','RB2','WR1','WR2','TE','FLEX1','FLEX2','SF'] loop
      select c.player_id into pid from contracts c join players p on p.id = c.player_id
       where c.league_id = lid and c.user_id = m.user_id and not (c.player_id = any(used)) and coalesce(p.injury, '') <> all(bad)
         and case s when 'QB' then p.pos = 'QB' when 'RB1' then p.pos = 'RB' when 'RB2' then p.pos = 'RB' when 'WR1' then p.pos = 'WR' when 'WR2' then p.pos = 'WR'
                    when 'TE' then p.pos = 'TE' when 'SF' then true else p.pos in ('RB','WR','TE') end
         and (not exists (select 1 from nfl_games where season = yr and week = wk)
              or exists (select 1 from nfl_games g where g.season = yr and g.week = wk and p.nfl_team in (g.home, g.away)))
       order by coalesce(p.ppg, p.ppg_prev, 0) desc limit 1;
      if pid is not null then slots := slots || jsonb_build_object(s, pid); used := used || pid; end if;
    end loop;
    perform _set_actor(m.user_id);
    begin perform set_lineup(lid, wk, slots); exception when others then raise notice 'lineup skipped: %', sqlerrm; end;
  end loop;
  perform _set_actor(null);
end $$;
select m.team_name, count(c.*) players, round(sum(c.salary) / 10.0, 1) as cap_used_m from league_members m left join contracts c on c.league_id = m.league_id and c.user_id = m.user_id
 where m.league_id = 'cdbbb9d5-c33a-4b21-8452-6fe86f9cf6cb' group by 1 order by 1;
