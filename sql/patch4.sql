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
  pool as (select a.player_id, p.pos, a.b3, p.ppg, coalesce(p.injury, '') inj,
             least(lg.max_salary, greatest(lg.min_salary, round(a.b3 * lg.cap / 1000.0)::int)) ask
           from player_asks a join players p on p.id = a.player_id
           where p.nfl_team <> 'FA'
             and not exists(select 1 from contracts c where c.league_id = p_league and c.player_id = a.player_id))
  select pool.player_id into pid from pool
  where pool.ask <= budget
  order by (pool.ask <= budget - cushion) desc,
           (coalesce((select h.n from have h where h.pos = pool.pos),0) < (select t.n from target t where t.pos = pool.pos)) desc,
           (pool.inj in ('Out','Doubtful','Injured Reserve','Suspended')) asc,
           pool.b3 desc, pool.ppg desc nulls last
  limit 1;
  return pid;
end $$;

-- ---------- rookie draft picks ----------
drop function if exists league_feed(uuid, bigint);
create or replace function league_feed(p_league uuid, p_before bigint default null, p_all boolean default false)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  return coalesce((select jsonb_agg(to_jsonb(e) order by e.id desc) from
    (select * from league_events where league_id = p_league and (p_before is null or id < p_before)
       and (p_all or not (kind = 'sign' and data->>'how' = 'draft')) order by id desc limit 60) e), '[]');
end $$;

revoke all on function autopick_player(uuid,uuid) from public, anon, authenticated;
revoke all on function league_feed(uuid,bigint,boolean) from public, anon;
grant execute on function league_feed(uuid,bigint,boolean) to authenticated;
