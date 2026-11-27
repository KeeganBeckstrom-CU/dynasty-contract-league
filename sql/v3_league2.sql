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
  code := upper(substr(md5(random()::text || clock_timestamp()::text || p_user::text), 1, 8));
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

drop function if exists league_feed(uuid, bigint);
create or replace function league_feed(p_league uuid, p_before bigint default null, p_all boolean default false)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  return coalesce((select jsonb_agg(to_jsonb(e) order by e.id desc) from
    (select * from league_events where league_id = p_league and (p_before is null or id < p_before)
       and (p_all or not (kind = 'sign' and data->>'how' = 'draft')) order by id desc limit 60) e), '[]');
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
  advance_phase(uuid), league_snapshot(uuid), week_view(uuid,int), league_feed(uuid,bigint,boolean), league_history(uuid),
  start_rookie_draft(uuid), rookie_pick(uuid,text),
  commish_undo_pick(uuid), commish_cancel_trade(uuid), commish_reverse_trade(uuid), commish_edit_contract(uuid,text,int,int),
  commish_drop_player(uuid,text), commish_claim_code(uuid,uuid), claim_team(text,text), commish_transfer(uuid,uuid), commish_remove_team(uuid,uuid)
to authenticated;
grant execute on function is_member(uuid) to authenticated;
