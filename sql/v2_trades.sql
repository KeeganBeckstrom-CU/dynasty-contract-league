-- ===== v2 trades, phases, read helpers, permissions =====
create or replace function trade_check(p_league uuid, a uuid, b uuid, a_gives text[], b_gives text[]) returns void
language plpgsql stable security definer set search_path = public as $$
declare l leagues; a_out int; a_in int; b_out int; b_in int; nm text;
begin
  select * into l from leagues where id = p_league;
  if l.phase not in ('season','fa') then raise exception 'Trades open after the draft'; end if;
  select name into nm from players p where p.id = any(a_gives)
    and not exists(select 1 from contracts c where c.league_id = p_league and c.user_id = a and c.player_id = p.id) limit 1;
  if nm is not null then raise exception '% is no longer on that roster', nm; end if;
  select name into nm from players p where p.id = any(b_gives)
    and not exists(select 1 from contracts c where c.league_id = p_league and c.user_id = b and c.player_id = p.id) limit 1;
  if nm is not null then raise exception '% is no longer on that roster', nm; end if;
  select coalesce(sum(salary),0) into a_out from contracts where league_id = p_league and player_id = any(a_gives);
  select coalesce(sum(salary),0) into b_out from contracts where league_id = p_league and player_id = any(b_gives);
  if team_cap_used(p_league, a) - a_out + b_out > l.cap then raise exception 'The trade puts % over the cap', (select team_name from league_members where league_id=p_league and user_id=a); end if;
  if team_cap_used(p_league, b) - b_out + a_out > l.cap then raise exception 'The trade puts % over the cap', (select team_name from league_members where league_id=p_league and user_id=b); end if;
  if team_roster_count(p_league, a) - coalesce(array_length(a_gives,1),0) + coalesce(array_length(b_gives,1),0) > l.roster_size
    or team_roster_count(p_league, b) - coalesce(array_length(b_gives,1),0) + coalesce(array_length(a_gives,1),0) > l.roster_size then
    raise exception 'The trade leaves a roster over % players', l.roster_size;
  end if;
end $$;

create or replace function propose_trade(p_league uuid, p_to uuid, p_give text[], p_get text[], p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare tid uuid;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  if p_to = auth.uid() or not exists(select 1 from league_members where league_id = p_league and user_id = p_to) then
    raise exception 'Pick another team to trade with';
  end if;
  if coalesce(array_length(p_give,1),0) + coalesce(array_length(p_get,1),0) = 0 then raise exception 'Add at least one player'; end if;
  perform trade_check(p_league, auth.uid(), p_to, coalesce(p_give,'{}'), coalesce(p_get,'{}'));
  insert into trades(league_id, proposer, receiver, give_players, get_players, note)
  values (p_league, auth.uid(), p_to, coalesce(p_give,'{}'), coalesce(p_get,'{}'), left(p_note, 280)) returning id into tid;
  return tid;
end $$;

create or replace function respond_trade(p_trade uuid, p_accept boolean)
returns void language plpgsql security definer set search_path = public as $$
declare t trades; pid text;
begin
  select * into t from trades where id = p_trade for update;
  if t.id is null or t.status <> 'pending' then raise exception 'That trade is no longer open'; end if;
  if t.receiver <> auth.uid() then raise exception 'Only the other team can answer this trade'; end if;
  if not p_accept then update trades set status = 'rejected' where id = p_trade; return; end if;
  perform trade_check(t.league_id, t.proposer, t.receiver, t.give_players, t.get_players);
  update contracts set user_id = t.receiver, acquired = 'trade' where league_id = t.league_id and player_id = any(t.give_players);
  update contracts set user_id = t.proposer, acquired = 'trade' where league_id = t.league_id and player_id = any(t.get_players);
  update trades set status = 'accepted' where id = p_trade;
  foreach pid in array t.give_players || t.get_players loop
    perform cancel_trades_with(t.league_id, pid);
    perform clear_unlocked_lineups(t.league_id, pid);
  end loop;
end $$;

create or replace function cancel_trade(p_trade uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  update trades set status = 'cancelled' where id = p_trade and proposer = auth.uid() and status = 'pending';
  if not found then raise exception 'You can only cancel your own open offers'; end if;
end $$;

-- season -> free agency -> next season (extensions and tags kick in, expired deals come off)
create or replace function advance_phase(p_league uuid)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  select * into l from leagues where id = p_league;
  if l.commissioner is distinct from auth.uid() then raise exception 'Only the commissioner can advance the league'; end if;
  if l.phase = 'season' then
    update leagues set phase = 'fa' where id = p_league;
    update trades set status = 'cancelled' where league_id = p_league and status = 'pending';
  elsif l.phase = 'fa' then
    update contracts set years_left = years_left - 1 where league_id = p_league;
    update contracts set salary = next_salary, years_left = next_years,
      acquired = case when next_tag then 'tag' else 'extension' end, signed_season = l.season + 1
    where league_id = p_league and next_years is not null;
    update contracts set next_salary = null, next_years = null, next_tag = false where league_id = p_league;
    delete from contracts where league_id = p_league and years_left <= 0;
    update dead_money set years_left = years_left - 1 where league_id = p_league;
    delete from dead_money where league_id = p_league and years_left <= 0;
    update trades set status = 'cancelled' where league_id = p_league and status = 'pending';
    update leagues set phase = 'season', season = season + 1, start_week = 1, reg_end = 14, champion = null where id = p_league;
    perform make_schedule(p_league);
  else
    raise exception 'The league moves to the season when the draft ends';
  end if;
end $$;

create or replace function league_snapshot(p_league uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l leagues;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league;
  return jsonb_build_object(
    'now', now(),
    'league', to_jsonb(l) || jsonb_build_object('week', least(greatest(nfl_current_week(l.season), l.start_week), l.reg_end + 2)),
    'members', coalesce((select jsonb_agg(jsonb_build_object('user_id',m.user_id,'team',m.team_name,'slot',m.slot,'name',p.display_name,
        'autodraft',m.autodraft,'tag_used',m.tag_season = l.season,
        'cap_used',team_cap_used(p_league,m.user_id),'roster',team_roster_count(p_league,m.user_id)) order by m.slot nulls last, m.team_name)
      from league_members m join profiles p on p.id = m.user_id where m.league_id = p_league), '[]'),
    'contracts', coalesce((select jsonb_agg(jsonb_build_object('player_id',c.player_id,'user_id',c.user_id,'salary',c.salary,'years_left',c.years_left,
        'acquired',c.acquired,'next_salary',c.next_salary,'next_years',c.next_years,'next_tag',c.next_tag)) from contracts c where c.league_id = p_league), '[]'),
    'dead', coalesce((select jsonb_agg(to_jsonb(d)) from dead_money d where d.league_id = p_league), '[]'),
    'picks', case when l.phase = 'draft' then coalesce((select jsonb_agg(jsonb_build_object('pick_no',k.pick_no,'round',k.round,'user_id',k.user_id,'player_id',k.player_id) order by k.pick_no)
        from draft_picks k where k.league_id = p_league), '[]') else '[]' end,
    'standings', coalesce((select jsonb_agg(to_jsonb(s)) from league_standings(p_league) s), '[]'),
    'trades', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from trades t where t.league_id = p_league
        and (t.proposer = auth.uid() or t.receiver = auth.uid() or t.status = 'accepted') and t.created_at > now() - interval '60 days'), '[]'));
end $$;

create or replace function week_view(p_league uuid, p_week int)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l leagues;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league;
  return jsonb_build_object(
    'week', p_week,
    'final', week_final(l.season, p_week),
    'matchups', coalesce((select jsonb_agg(jsonb_build_object('home',m.home,'away',m.away,'home_pts',team_week_points(p_league,m.home,l.season,p_week),
        'away_pts',team_week_points(p_league,m.away,l.season,p_week),'kind',m.kind)) from matchups m
      where m.league_id = p_league and m.season = l.season and m.week = p_week), '[]'),
    'lineups', coalesce((select jsonb_object_agg(u.uid, (select jsonb_agg(jsonb_build_object('slot',g.slot,'player_id',g.player_id,
        'pts',(select s.pts from player_week_stats s where s.season=l.season and s.week=p_week and s.player_id=g.player_id),
        'stats',(select s.stats from player_week_stats s where s.season=l.season and s.week=p_week and s.player_id=g.player_id),
        'locked',case when g.player_id is null then false else player_locked(g.player_id, l.season, p_week) end))
        from get_lineup(p_league, u.uid, l.season, p_week) g))
      from (select distinct x.uid from matchups m cross join lateral (values (m.home),(m.away)) x(uid)
            where m.league_id = p_league and m.season = l.season and m.week = p_week) u), '{}'),
    'saved', exists(select 1 from lineups where league_id = p_league and user_id = auth.uid() and season = l.season and week = p_week),
    'games', coalesce((select jsonb_agg(to_jsonb(g) order by g.kickoff) from nfl_games g where g.season = l.season and g.week = p_week), '[]'),
    'mystats', coalesce((select jsonb_object_agg(s.player_id, s.pts) from player_week_stats s join contracts c on c.player_id = s.player_id
        and c.league_id = p_league and c.user_id = auth.uid() where s.season = l.season and s.week = p_week), '{}'));
end $$;

-- ---------- permissions: owners call only the front-door functions ----------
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
  start_draft(uuid), draft_pick_player(uuid,text,int,int), draft_expire(uuid), set_autodraft(uuid,uuid,boolean),
  make_offer(uuid,text,int,int), take_counter(uuid,text,int), use_tag(uuid,text), release_player(uuid,text),
  set_lineup(uuid,int,jsonb), propose_trade(uuid,uuid,text[],text[],text), respond_trade(uuid,boolean), cancel_trade(uuid),
  advance_phase(uuid), league_snapshot(uuid), week_view(uuid,int)
to authenticated;
-- RLS policies call is_member as the signed-in user
grant execute on function is_member(uuid) to authenticated;
