create index if not exists contracts_owner on contracts(league_id, user_id);
create index if not exists picks_open on draft_picks(league_id, pick_no) where player_id is null;
create or replace function autopick_player(p_league uuid, p_user uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare lg leagues; budget int; cushion int; pid text;
begin
  select * into lg from leagues where id = p_league;
  budget := lg.cap - team_cap_used(p_league, p_user) - lg.min_salary * (lg.roster_size - team_roster_count(p_league, p_user) - 1);
  cushion := round(lg.cap * .04);
  with have as (select p.pos, count(*) n from contracts c join players p on p.id = c.player_id
                where c.league_id = p_league and c.user_id = p_user group by p.pos),
  target(pos, n) as (values ('QB',3),('RB',8),('WR',9),('TE',3)),
  pool as (select a.player_id, p.pos, a.b3, p.ppg,
             least(lg.max_salary, greatest(lg.min_salary, round(a.b3 * lg.cap / 1000.0)::int)) ask
           from player_asks a join players p on p.id = a.player_id
           where not exists(select 1 from contracts c where c.league_id = p_league and c.player_id = a.player_id))
  select pool.player_id into pid from pool
  where pool.ask <= budget
  order by (pool.ask <= budget - cushion) desc,
           (coalesce((select h.n from have h where h.pos = pool.pos),0) < (select t.n from target t where t.pos = pool.pos)) desc,
           pool.b3 desc, pool.ppg desc nulls last
  limit 1;
  return pid;
end $$;

create or replace function run_autodraft(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare i int := 0; on_clock uuid; ph text;
begin
  loop
    select phase into ph from leagues where id = p_league;
    exit when ph <> 'draft' or i >= 40;  -- the minute job picks up anything left
    select d.user_id into on_clock from draft_picks d where d.league_id = p_league and d.player_id is null order by pick_no limit 1;
    exit when on_clock is null;
    exit when not exists(select 1 from league_members where league_id = p_league and user_id = on_clock and autodraft);
    perform autopick_now(p_league);
    i := i + 1;
  end loop;
end $$;

create or replace function draft_sweep() returns void
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in select id from leagues where phase = 'draft' and pick_deadline is not null and pick_deadline <= now() loop
    begin perform draft_expire(r.id); exception when others then null; end;
  end loop;
  for r in select id from leagues where phase = 'draft' loop
    begin perform run_autodraft(r.id); exception when others then null; end;
  end loop;
end $$;
revoke all on function autopick_player(uuid,uuid), run_autodraft(uuid), draft_sweep() from public, anon, authenticated;
