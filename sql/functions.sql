-- profile row on sign-up
create or replace function handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into profiles(id, display_name) values (new.id, coalesce(new.raw_user_meta_data->>'name', split_part(new.email,'@',1)))
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

-- create a league; creator becomes commissioner and first member
create or replace function create_league(p_name text, p_team text, p_teams int, p_cap int, p_roster int)
returns leagues language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  insert into leagues(name, commissioner, team_count, cap, roster_size)
  values (p_name, auth.uid(), greatest(4,least(16,p_teams)), greatest(100,p_cap), greatest(10,least(40,p_roster)))
  returning * into l;
  insert into league_members(league_id, user_id, team_name) values (l.id, auth.uid(), coalesce(nullif(p_team,''),'My Team'));
  return l;
end $$;

-- join with code
create or replace function join_league(p_code text, p_team text)
returns leagues language plpgsql security definer set search_path = public as $$
declare l leagues; n int;
begin
  if auth.uid() is null then raise exception 'sign in first'; end if;
  select * into l from leagues where join_code = upper(trim(p_code));
  if l.id is null then raise exception 'No league with that code'; end if;
  if l.phase <> 'setup' then raise exception 'This league has already started'; end if;
  if exists(select 1 from league_members where league_id=l.id and user_id=auth.uid()) then return l; end if;
  select count(*) into n from league_members where league_id = l.id;
  if n >= l.team_count then raise exception 'This league is full'; end if;
  insert into league_members(league_id, user_id, team_name) values (l.id, auth.uid(), coalesce(nullif(p_team,''),'My Team'));
  return l;
end $$;

-- commissioner starts the snake draft; random draft slots; picks created
create or replace function start_draft(p_league uuid)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues; members uuid[]; total int; r int; i int; idx int; uid uuid;
begin
  select * into l from leagues where id = p_league;
  if l.commissioner <> auth.uid() then raise exception 'Only the commissioner can start the draft'; end if;
  if l.phase <> 'setup' then raise exception 'Draft already started'; end if;
  select array_agg(user_id order by random()) into members from league_members where league_id = p_league;
  if array_length(members,1) is distinct from l.team_count then raise exception 'Need % owners to start (have %)', l.team_count, coalesce(array_length(members,1),0); end if;
  for i in 1..array_length(members,1) loop
    update league_members set slot = i where league_id = p_league and user_id = members[i];
  end loop;
  total := l.team_count * l.roster_size;
  for i in 1..total loop
    r := ((i-1) / l.team_count) + 1;
    idx := ((i-1) % l.team_count) + 1;
    if r % 2 = 0 then idx := l.team_count - idx + 1; end if;
    insert into draft_picks(league_id, pick_no, round, user_id) values (p_league, i, r, members[idx]);
  end loop;
  update leagues set phase = 'draft' where id = p_league;
end $$;

-- helper: money used by a team
create or replace function team_cap_used(p_league uuid, p_user uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce((select sum(salary) from contracts where league_id=p_league and user_id=p_user),0)
       + coalesce((select sum(salary) from dead_money where league_id=p_league and user_id=p_user),0);
$$;

-- helper: players a team currently owns (contracts + drafted but unsigned)
create or replace function team_roster_count(p_league uuid, p_user uuid) returns int
language sql stable security definer set search_path = public as $$
  select (select count(*) from contracts where league_id=p_league and user_id=p_user)
       + (select count(*) from draft_picks d where d.league_id=p_league and d.user_id=p_user and d.player_id is not null
            and not exists(select 1 from contracts c where c.league_id=p_league and c.player_id=d.player_id));
$$;

-- draft pick with a contract offered on the spot
create or replace function draft_pick_player(p_league uuid, p_player text, p_salary int, p_years int)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues; pk draft_picks; taken boolean; n int;
begin
  select * into l from leagues where id = p_league;
  if l.phase <> 'draft' then raise exception 'Not in the draft'; end if;
  select * into pk from draft_picks where league_id=p_league and player_id is null order by pick_no limit 1;
  if pk.pick_no is null then raise exception 'Draft is over'; end if;
  if pk.user_id <> auth.uid() then raise exception 'It is not your pick'; end if;
  select exists(select 1 from draft_picks where league_id=p_league and player_id=p_player) into taken;
  if taken then raise exception 'Player already drafted'; end if;
  if p_salary < l.min_salary or p_salary > l.max_salary then raise exception 'Salary must be between % and %', l.min_salary, l.max_salary; end if;
  if p_years < 1 or p_years > 5 then raise exception 'Contract length must be 1 to 5 years'; end if;
  if team_cap_used(p_league, auth.uid()) + p_salary > l.cap then raise exception 'Not enough cap space'; end if;
  if team_roster_count(p_league, auth.uid()) >= l.roster_size then raise exception 'Roster is full'; end if;
  update draft_picks set player_id = p_player where league_id=p_league and pick_no = pk.pick_no;
  insert into contracts(league_id,user_id,player_id,salary,years_left,acquired,signed_season)
  values (p_league, auth.uid(), p_player, p_salary, p_years, 'draft', l.season);
  -- draft over?
  if not exists(select 1 from draft_picks where league_id=p_league and player_id is null) then
    update leagues set phase = 'season' where id = p_league;
  end if;
end $$;

-- sign a free agent (player no team owns) with a contract; offers are counted per owner, player, phase
create or replace function sign_free_agent(p_league uuid, p_player text, p_salary int, p_years int)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues; v_used int;
begin
  select * into l from leagues where id = p_league;
  if not is_member(p_league) then raise exception 'Not in this league'; end if;
  if l.phase not in ('season','fa') then raise exception 'Signings open in the season or free agency'; end if;
  if exists(select 1 from contracts where league_id=p_league and player_id=p_player) or
     exists(select 1 from draft_picks where league_id=p_league and player_id=p_player) then
    raise exception 'Player is already on a team';
  end if;
  if p_salary < l.min_salary or p_salary > l.max_salary then raise exception 'Salary must be between % and %', l.min_salary, l.max_salary; end if;
  if p_years < 1 or p_years > 5 then raise exception 'Contract length must be 1 to 5 years'; end if;
  if team_cap_used(p_league, auth.uid()) + p_salary > l.cap then raise exception 'Not enough cap space'; end if;
  if team_roster_count(p_league, auth.uid()) >= l.roster_size then raise exception 'Roster is full'; end if;
  insert into offers(league_id,user_id,player_id,season,phase,used) values (p_league,auth.uid(),p_player,l.season,l.phase,0)
    on conflict do nothing;
  select o.used into v_used from offers o where league_id=p_league and user_id=auth.uid() and player_id=p_player and season=l.season and phase=l.phase;
  if v_used >= (case when l.phase='season' then 5 else 3 end) then raise exception 'No offers left for this player'; end if;
  update offers set used = used + 1 where league_id=p_league and user_id=auth.uid() and player_id=p_player and season=l.season and phase=l.phase;
  insert into contracts(league_id,user_id,player_id,salary,years_left,acquired,signed_season)
  values (p_league, auth.uid(), p_player, p_salary, p_years, case when l.phase='fa' then 'fa' else 'signed' end, l.season);
end $$;

-- release: remaining salary becomes dead money for the same years
create or replace function release_player(p_league uuid, p_player text)
returns void language plpgsql security definer set search_path = public as $$
declare c contracts; nm text;
begin
  select * into c from contracts where league_id=p_league and player_id=p_player and user_id=auth.uid();
  if c.player_id is null then raise exception 'You do not have this player under contract'; end if;
  select name into nm from players where id = p_player;
  insert into dead_money(league_id,user_id,player_name,salary,years_left) values (p_league, auth.uid(), nm, c.salary, c.years_left);
  delete from contracts where league_id=p_league and player_id=p_player;
end $$;

-- commissioner moves phase: season -> fa -> season (contracts age; expired removed; dead money ages)
create or replace function advance_phase(p_league uuid)
returns void language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  select * into l from leagues where id = p_league;
  if l.commissioner <> auth.uid() then raise exception 'Only the commissioner can advance the league'; end if;
  if l.phase = 'season' then
    update leagues set phase = 'fa' where id = p_league;
  elsif l.phase = 'fa' then
    update contracts set years_left = years_left - 1 where league_id = p_league;
    delete from contracts where league_id = p_league and years_left <= 0;
    update dead_money set years_left = years_left - 1 where league_id = p_league;
    delete from dead_money where league_id = p_league and years_left <= 0;
    update leagues set phase = 'season', season = season + 1 where id = p_league;
  else
    raise exception 'Cannot advance from %', l.phase;
  end if;
end $$;

-- read-side helper: everything a league screen needs in one call
create or replace function league_snapshot(p_league uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'league', (select row_to_json(l) from leagues l where l.id = p_league),
    'members', coalesce((select jsonb_agg(jsonb_build_object('user_id',m.user_id,'team',m.team_name,'slot',m.slot,'name',p.display_name,'cap_used',team_cap_used(p_league,m.user_id),'roster',team_roster_count(p_league,m.user_id)) order by m.slot nulls last) from league_members m join profiles p on p.id=m.user_id where m.league_id=p_league),'[]'),
    'contracts', coalesce((select jsonb_agg(row_to_json(c)) from contracts c where c.league_id=p_league),'[]'),
    'dead', coalesce((select jsonb_agg(row_to_json(d)) from dead_money d where d.league_id=p_league),'[]'),
    'picks', coalesce((select jsonb_agg(row_to_json(k) order by k.pick_no) from draft_picks k where k.league_id=p_league),'[]')
  );
$$;

-- grants: signed-in users may call these
revoke all on function create_league(text,text,int,int,int) from public, anon;
revoke all on function join_league(text,text) from public, anon;
revoke all on function start_draft(uuid) from public, anon;
revoke all on function draft_pick_player(uuid,text,int,int) from public, anon;
revoke all on function sign_free_agent(uuid,text,int,int) from public, anon;
revoke all on function release_player(uuid,text) from public, anon;
revoke all on function advance_phase(uuid) from public, anon;
revoke all on function league_snapshot(uuid) from public, anon;
grant execute on function create_league(text,text,int,int,int), join_league(text,text), start_draft(uuid), draft_pick_player(uuid,text,int,int), sign_free_agent(uuid,text,int,int), release_player(uuid,text), advance_phase(uuid), league_snapshot(uuid) to authenticated;
