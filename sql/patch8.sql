-- patch8: mock leagues. The commissioner of a mock league can act as any team in it.
-- Bot teams are placeholder identities with no email inbox and no password: nobody can sign in as them.
alter table leagues add column if not exists is_mock boolean not null default false;

-- switch who auth.uid() returns for the rest of this transaction (Supabase reads the JWT claims; the local test db reads test.uid)
create or replace function _set_actor(p_uid uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_uid::text, ''), true);
  perform set_config('request.jwt.claims', case when p_uid is null then '' else jsonb_build_object('sub', p_uid, 'role', 'authenticated')::text end, true);
  perform set_config('test.uid', coalesce(p_uid::text, ''), true);
end $$;
revoke all on function _set_actor(uuid) from public, anon, authenticated;

-- your own negotiations, as a function so it can run as another team
create or replace function my_talks(p_league uuid) returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(to_jsonb(n)), '[]') from negotiations n join leagues l on l.id = n.league_id
  where n.league_id = p_league and n.user_id = auth.uid() and n.season = l.season and n.phase = l.phase and is_member(p_league);
$$;
grant execute on function my_talks(uuid) to authenticated;

-- run one league action as another team in your mock league
create or replace function mock_call(p_league uuid, p_as uuid, p_fn text, p_args jsonb default '{}')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  real_uid uuid := auth.uid(); f oid; names text[]; types oid[]; rets boolean; rvoid boolean;
  parts text[] := '{}'; i int; k text; t text; v jsonb; res jsonb;
begin
  if not exists (select 1 from leagues where id = p_league and is_mock and commissioner = real_uid) then
    raise exception 'Only the commissioner of a mock league can act as other teams'; end if;
  if not exists (select 1 from league_members where league_id = p_league and user_id = p_as) then
    raise exception 'That team is not in this league'; end if;
  if p_fn not in ('league_snapshot','week_view','league_feed','league_history','player_card','my_talks',
                  'make_offer','take_counter','draft_pick_player','draft_expire','set_queue','set_autodraft','set_lineup',
                  'release_player','use_tag','rename_team','propose_trade','respond_trade','cancel_trade','rookie_pick') then
    raise exception 'That action can''t be done as another team'; end if;
  -- everything must stay inside this league
  if p_args ? 'p_league' and (p_args->>'p_league')::uuid <> p_league then raise exception 'Wrong league'; end if;
  if p_args ? 'p_trade' and not exists (select 1 from trades where id = (p_args->>'p_trade')::uuid and league_id = p_league) then raise exception 'Wrong league'; end if;
  if p_args ? 'p_user' and not exists (select 1 from league_members where league_id = p_league and user_id = (p_args->>'p_user')::uuid) then raise exception 'Wrong league'; end if;

  select p.oid, p.proargnames, p.proargtypes::oid[], p.proretset, p.prorettype = 'void'::regtype
    into f, names, types, rets, rvoid
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = p_fn limit 1;
  if f is null then raise exception 'Unknown action'; end if;
  for i in 1 .. coalesce(array_length(types, 1), 0) loop
    k := names[i]; continue when not (p_args ? k);
    v := p_args -> k; t := format_type(types[i - 1 + array_lower(types, 1)], null);
    if jsonb_typeof(v) = 'null' then parts := parts || format('%I => null::%s', k, t);
    elsif t in ('jsonb', 'json') then parts := parts || format('%I => %L::%s', k, v::text, t);
    elsif t like '%[]' then parts := parts || format('%I => %L::%s', k, coalesce((select array_agg(x) from jsonb_array_elements_text(v) x), '{}'::text[])::text, t);
    else parts := parts || format('%I => %L::%s', k, v #>> '{}', t); end if;
  end loop;

  perform _set_actor(p_as);
  if rvoid then execute format('select %I(%s)', p_fn, array_to_string(parts, ', ')); res := null;
  elsif rets then execute format('select coalesce(jsonb_agg(to_jsonb(r)), ''[]'') from %I(%s) r', p_fn, array_to_string(parts, ', ')) into res;
  else execute format('select to_jsonb(%I(%s))', p_fn, array_to_string(parts, ', ')) into res; end if;
  perform _set_actor(real_uid);
  return res;
end $$;
revoke all on function mock_call(uuid, uuid, text, jsonb) from public, anon;
grant execute on function mock_call(uuid, uuid, text, jsonb) to authenticated;

-- make a mock league full of bot teams; optionally start the draft with everyone on auto-draft
create or replace function create_mock_league(p_name text, p_teams int default 12, p_autodraft boolean default false, p_my_team text default 'Mock Squad')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  real_uid uuid := auth.uid(); l leagues; bot uuid; i int;
  names text[] := array['Gridiron Goons','Cap Casualties','Taxi Squad Titans','Fourth & Long','Dead Money Dynasty','Red Zone Rejects',
    'Salary Dump Truck','Waiver Wire Warriors','Franchise Tag Team','Hail Mary Hustlers','Blitz Brigade','Two-Minute Drill',
    'Pick Six Posse','Audible Assassins','Goal Line Gang','Play Action Pirates','End Zone Enforcers','Fumble Factory','Sack Lunch','The Long Snappers'];
begin
  if real_uid is null then raise exception 'Sign in first'; end if;
  if p_teams < 4 or p_teams > 20 then raise exception 'Pick 4 to 20 teams'; end if;
  if (select count(*) from leagues where commissioner = real_uid and is_mock) >= 5 then raise exception 'You already have 5 mock leagues. Delete one first.'; end if;
  l := create_league(coalesce(nullif(trim(p_name), ''), 'Mock League'), p_my_team, p_teams, case when p_autodraft then 30 else 0 end, 1);
  update leagues set is_mock = true where id = l.id;
  for i in 1 .. p_teams - 1 loop
    bot := gen_random_uuid();
    if exists (select 1 from information_schema.columns where table_schema = 'auth' and table_name = 'users' and column_name = 'aud') then
      -- full row on Supabase: empty strings, not nulls, in the token columns keep the auth service happy
      execute $i$insert into auth.users (instance_id, id, aud, role, email, encrypted_password, raw_app_meta_data, raw_user_meta_data,
          created_at, updated_at, confirmation_token, recovery_token, email_change_token_new, email_change)
        values ('00000000-0000-0000-0000-000000000000', $1, 'authenticated', 'authenticated', $2, '', '{"provider":"mock","providers":[]}', $3,
          now(), now(), '', '', '', '')$i$
        using bot, 'bot-' || bot || '@mock.invalid', jsonb_build_object('name', 'Bot ' || i, 'mock', true);
    else
      insert into auth.users (id, email, raw_user_meta_data) values (bot, 'bot-' || bot || '@mock.invalid', jsonb_build_object('name', 'Bot ' || i, 'mock', true));
    end if;
    perform _set_actor(bot);
    perform join_league(l.join_code, names[1 + ((i - 1) % array_length(names, 1))]);
  end loop;
  perform _set_actor(real_uid);
  if p_autodraft then
    perform start_draft(l.id);
    update league_members set autodraft = true where league_id = l.id;
  end if;
  return (select to_jsonb(x) from leagues x where id = l.id);
end $$;
revoke all on function create_mock_league(text, int, boolean, text) from public, anon;
grant execute on function create_mock_league(text, int, boolean, text) to authenticated;

-- delete a mock league and its bot identities
create or replace function delete_mock_league(p_league uuid) returns void language plpgsql security definer set search_path = public as $$
declare bots uuid[];
begin
  if not exists (select 1 from leagues where id = p_league and is_mock and commissioner = auth.uid()) then raise exception 'Only the commissioner can delete a mock league'; end if;
  select array_agg(user_id) into bots from league_members m join auth.users u on u.id = m.user_id
   where m.league_id = p_league and u.email like 'bot-%@mock.invalid';
  delete from leagues where id = p_league;
  delete from auth.users where id = any(coalesce(bots, '{}')) and email like 'bot-%@mock.invalid';
end $$;
revoke all on function delete_mock_league(uuid) from public, anon;
grant execute on function delete_mock_league(uuid) to authenticated;
