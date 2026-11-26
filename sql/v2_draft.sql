-- ===== v2 draft: snake order, pick clock, auto-draft =====
create or replace function make_schedule(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; arr uuid[]; n int; w int; r int; k int; rot uuid[]; a uuid; b uuid;
begin
  select * into l from leagues where id = p_league;
  select array_agg(user_id order by slot, user_id) into arr from league_members where league_id = p_league;
  n := array_length(arr,1);
  delete from matchups where league_id = p_league and season = l.season;
  for w in l.start_week..l.reg_end loop
    r := (w - l.start_week) % (n - 1);
    -- circle method: first team fixed, the rest rotate r places
    rot := array[arr[1]];
    for k in 0..n-2 loop rot := rot || arr[2 + ((k + r) % (n - 1))]; end loop;
    for k in 1..n/2 loop
      a := rot[k]; b := rot[n + 1 - k];
      if (r + k) % 2 = 0 then
        insert into matchups(league_id, season, week, home, away, kind) values (p_league, l.season, w, a, b, 'reg');
      else
        insert into matchups(league_id, season, week, home, away, kind) values (p_league, l.season, w, b, a, 'reg');
      end if;
    end loop;
  end loop;
end $$;

create or replace function finish_draft(p_league uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues; wk int;
begin
  select * into l from leagues where id = p_league;
  -- a league drafted mid-season starts with the next week that has not kicked off
  wk := coalesce((select min(week) from (select week, min(kickoff) k from nfl_games where season = l.season group by week) x where x.k > now()), l.start_week);
  update leagues set phase = 'season', pick_deadline = null,
    start_week = greatest(start_week, wk),
    reg_end = greatest(reg_end, least(17, greatest(start_week, wk) + 1))
  where id = p_league;
  perform make_schedule(p_league);
end $$;

create or replace function start_draft(p_league uuid)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues; members uuid[]; total int; r int; i int; idx int;
begin
  select * into l from leagues where id = p_league;
  if l.commissioner is distinct from auth.uid() then raise exception 'Only the commissioner can start the draft'; end if;
  if l.phase <> 'setup' then raise exception 'The draft already started'; end if;
  select array_agg(user_id order by random()) into members from league_members where league_id = p_league;
  if coalesce(array_length(members,1),0) <> l.team_count then
    raise exception 'Need % owners to start (have %)', l.team_count, coalesce(array_length(members,1),0);
  end if;
  for i in 1..l.team_count loop
    update league_members set slot = i where league_id = p_league and user_id = members[i];
  end loop;
  delete from draft_picks where league_id = p_league;
  total := l.team_count * l.roster_size;
  for i in 1..total loop
    r := ((i-1) / l.team_count) + 1;
    idx := ((i-1) % l.team_count) + 1;
    if r % 2 = 0 then idx := l.team_count - idx + 1; end if;
    insert into draft_picks(league_id, pick_no, round, user_id) values (p_league, i, r, members[idx]);
  end loop;
  update leagues set phase = 'draft',
    pick_deadline = case when pick_seconds > 0 then now() + make_interval(secs => pick_seconds) end
  where id = p_league;
  perform run_autodraft(p_league);
end $$;

-- the actual pick; p_user is checked against the clock by the callers
create or replace function do_pick(p_league uuid, p_user uuid, p_player text, p_salary int, p_years int)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues; pk draft_picks; need int; left_after int;
begin
  select * into l from leagues where id = p_league for update;
  if l.phase <> 'draft' then raise exception 'The draft is not running'; end if;
  select * into pk from draft_picks where league_id = p_league and player_id is null order by pick_no limit 1;
  if pk.pick_no is null then raise exception 'The draft is over'; end if;
  if pk.user_id <> p_user then raise exception 'It is not your pick'; end if;
  if not exists(select 1 from player_asks where player_id = p_player) then raise exception 'Unknown player'; end if;
  if exists(select 1 from contracts where league_id = p_league and player_id = p_player) then raise exception 'He is already on a team'; end if;
  if p_years < 1 or p_years > 5 then raise exception 'Contract length must be 1 to 5 years'; end if;
  need := ask_price(l, p_player, p_years);
  if p_salary < need then raise exception 'He will not sign for less than $% over % years', need, p_years; end if;
  if p_salary > l.max_salary then raise exception 'The max salary is $%', l.max_salary; end if;
  left_after := l.roster_size - team_roster_count(p_league, p_user) - 1;
  if team_cap_used(p_league, p_user) + p_salary + l.min_salary * left_after > l.cap then
    raise exception 'That leaves too little cap to fill your roster. Keep $% per open spot.', l.min_salary;
  end if;
  update draft_picks set player_id = p_player where league_id = p_league and pick_no = pk.pick_no;
  insert into contracts(league_id, user_id, player_id, salary, years_left, acquired, signed_season)
  values (p_league, p_user, p_player, p_salary, p_years, 'draft', l.season);
  if not exists(select 1 from draft_picks where league_id = p_league and player_id is null) then
    perform finish_draft(p_league);
  else
    update leagues set pick_deadline = case when pick_seconds > 0 then now() + make_interval(secs => pick_seconds) end
    where id = p_league;
  end if;
end $$;

-- best affordable player, filling a sensible roster shape first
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

create or replace function autopick_now(p_league uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare l leagues; pk draft_picks; pid text;
begin
  select * into l from leagues where id = p_league;
  select * into pk from draft_picks where league_id = p_league and player_id is null order by pick_no limit 1;
  if pk.pick_no is null then return false; end if;
  pid := autopick_player(p_league, pk.user_id);
  if pid is null then raise exception 'No affordable player left for the auto-pick'; end if;
  perform do_pick(p_league, pk.user_id, pid, ask_price(l, pid, 3), 3);
  return true;
end $$;

-- keep picking while the team on the clock has auto-draft on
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

create or replace function draft_pick_player(p_league uuid, p_player text, p_salary int, p_years int)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform do_pick(p_league, auth.uid(), p_player, p_salary, p_years);
  perform run_autodraft(p_league);
end $$;

-- anyone in the league can nudge the clock; it only picks once time is up
create or replace function draft_expire(p_league uuid) returns boolean
language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  if auth.uid() is not null and not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league;
  if l.phase <> 'draft' or l.pick_deadline is null or l.pick_deadline > now() then return false; end if;
  perform autopick_now(p_league);
  perform run_autodraft(p_league);
  return true;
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
