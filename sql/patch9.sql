-- patch9: Sleeper-style features
-- league chat (replies, reactions, polls, pins, transaction posts), direct messages, trade block + interest,
-- exploding trades, player nicknames, team avatars, co-owners, IR + taxi squad, league dues,
-- trending players, rostered/started %, weekly awards, power rankings

-- ================= schema =================
create table if not exists chat_messages(
  id bigserial primary key, league_id uuid not null references leagues(id) on delete cascade,
  user_id uuid references auth.users(id) on delete set null,  -- null = posted by the league (transactions)
  kind text not null default 'text' check (kind in ('text','system','poll')),
  body text not null default '', data jsonb not null default '{}', reply_to bigint references chat_messages(id) on delete set null,
  pinned boolean not null default false, deleted boolean not null default false, created_at timestamptz not null default now());
create index if not exists chat_messages_lg on chat_messages(league_id, id desc);
create table if not exists chat_reactions(message_id bigint not null references chat_messages(id) on delete cascade, user_id uuid not null references auth.users(id) on delete cascade,
  emoji text not null, primary key (message_id, user_id, emoji));
create table if not exists poll_votes(message_id bigint not null references chat_messages(id) on delete cascade, user_id uuid not null references auth.users(id) on delete cascade,
  opt int not null, primary key (message_id, user_id));
create table if not exists chat_reads(league_id uuid not null references leagues(id) on delete cascade, user_id uuid not null references auth.users(id) on delete cascade,
  last_id bigint not null default 0, primary key (league_id, user_id));
create table if not exists direct_messages(id bigserial primary key, from_user uuid not null references auth.users(id) on delete cascade,
  to_user uuid not null references auth.users(id) on delete cascade, body text not null, created_at timestamptz not null default now(), read_at timestamptz);
create index if not exists dm_pair on direct_messages(least(from_user, to_user), greatest(from_user, to_user), id desc);
create index if not exists dm_to on direct_messages(to_user, read_at);
create table if not exists trade_block(league_id uuid not null references leagues(id) on delete cascade, player_id text not null references players(id),
  user_id uuid not null references auth.users(id) on delete cascade, note text, created_at timestamptz not null default now(), primary key (league_id, player_id));
create table if not exists trade_interest(league_id uuid not null references leagues(id) on delete cascade, player_id text not null references players(id),
  user_id uuid not null references auth.users(id) on delete cascade, created_at timestamptz not null default now(), primary key (league_id, player_id, user_id));
create table if not exists player_nicknames(league_id uuid not null references leagues(id) on delete cascade, player_id text not null references players(id),
  user_id uuid not null references auth.users(id) on delete cascade, nickname text not null, primary key (league_id, player_id, user_id));
create table if not exists coowners(league_id uuid not null references leagues(id) on delete cascade, owner uuid not null references auth.users(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade, primary key (league_id, user_id));
alter table league_members add column if not exists avatar text;
alter table league_members add column if not exists color text;
alter table league_members add column if not exists co_code text;
alter table league_members add column if not exists dues_paid boolean not null default false;
alter table leagues add column if not exists dues int not null default 0;
alter table leagues add column if not exists ir_slots int not null default 2;
alter table leagues add column if not exists taxi_slots int not null default 3;
alter table contracts add column if not exists slot text not null default 'active';
alter table trades add column if not exists expires_at timestamptz;
alter table trades add column if not exists counter_of uuid;
do $$ begin
  alter table contracts add constraint contracts_slot_chk check (slot in ('active','ir','taxi'));
exception when duplicate_object then null; end $$;
-- all reads go through the functions below
alter table chat_messages enable row level security; alter table chat_reactions enable row level security; alter table poll_votes enable row level security;
alter table chat_reads enable row level security; alter table direct_messages enable row level security; alter table trade_block enable row level security;
alter table trade_interest enable row level security; alter table player_nicknames enable row level security; alter table coowners enable row level security;

-- ================= helpers =================
create or replace function _member_name(p_league uuid, p_user uuid) returns text language sql stable security definer set search_path = public as $$
  select coalesce((select team_name from league_members where league_id = p_league and user_id = p_user), 'Someone');
$$;

-- ================= league chat =================
create or replace function chat_post(p_league uuid, p_body text, p_reply_to bigint default null, p_poll jsonb default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare mid bigint; b text := trim(coalesce(p_body, '')); m record; opts jsonb;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  if p_poll is not null then
    opts := (select jsonb_agg(left(trim(x), 60)) from jsonb_array_elements_text(p_poll->'options') x where trim(x) <> '');
    if coalesce(jsonb_array_length(opts), 0) < 2 then raise exception 'A poll needs at least two options'; end if;
    if jsonb_array_length(opts) > 6 then raise exception 'A poll can have up to six options'; end if;
    if b = '' then raise exception 'Ask a question for the poll'; end if;
    insert into chat_messages(league_id, user_id, kind, body, data) values (p_league, auth.uid(), 'poll', left(b, 200), jsonb_build_object('options', opts)) returning id into mid;
  else
    if b = '' then raise exception 'Type a message first'; end if;
    if p_reply_to is not null and not exists (select 1 from chat_messages where id = p_reply_to and league_id = p_league) then p_reply_to := null; end if;
    insert into chat_messages(league_id, user_id, body, reply_to) values (p_league, auth.uid(), left(b, 2000), p_reply_to) returning id into mid;
  end if;
  insert into chat_reads(league_id, user_id, last_id) values (p_league, auth.uid(), mid) on conflict (league_id, user_id) do update set last_id = greatest(chat_reads.last_id, excluded.last_id);
  -- phone alerts for @mentions (by team name or display name)
  for m in select lm.user_id, lm.team_name, pr.display_name from league_members lm join profiles pr on pr.id = lm.user_id
           where lm.league_id = p_league and lm.user_id <> auth.uid()
             and (position(lower('@' || lm.team_name) in lower(b)) > 0 or position(lower('@' || pr.display_name) in lower(b)) > 0 or position('@everyone' in lower(b)) > 0) loop
    perform notify(m.user_id, _member_name(p_league, auth.uid()) || ' mentioned you', left(b, 140), '#/l/' || p_league || '/chat');
  end loop;
  return mid;
end $$;

create or replace function chat_list(p_league uuid, p_before bigint default null, p_after bigint default null, p_limit int default 60)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  return jsonb_build_object(
    'messages', coalesce((select jsonb_agg(x order by x.id) from (
      select c.id, c.user_id, c.kind, case when c.deleted then '' else c.body end as body, c.data, c.reply_to, c.pinned, c.deleted, c.created_at,
        (select jsonb_build_object('user_id', r.user_id, 'body', left(r.body, 140), 'kind', r.kind) from chat_messages r where r.id = c.reply_to) as reply,
        coalesce((select jsonb_object_agg(e.emoji, e.users) from (select emoji, jsonb_agg(user_id) users from chat_reactions where message_id = c.id group by emoji) e), '{}') as reactions,
        case when c.kind = 'poll' then jsonb_build_object(
          'counts', coalesce((select jsonb_object_agg(v.opt, v.n) from (select opt, count(*) n from poll_votes where message_id = c.id group by opt) v), '{}'),
          'mine', (select opt from poll_votes where message_id = c.id and user_id = auth.uid()),
          'voters', (select count(*) from poll_votes where message_id = c.id)) end as poll
      from chat_messages c where c.league_id = p_league
        and (p_before is null or c.id < p_before) and (p_after is null or c.id > p_after)
      order by c.id desc limit least(coalesce(p_limit, 60), 200)) x), '[]'),
    'pinned', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'body', left(body, 160), 'user_id', user_id) order by id desc) from chat_messages where league_id = p_league and pinned and not deleted), '[]'),
    'last_read', coalesce((select last_id from chat_reads where league_id = p_league and user_id = auth.uid()), 0));
end $$;

create or replace function chat_read(p_league uuid, p_last bigint) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_member(p_league) then return; end if;
  insert into chat_reads(league_id, user_id, last_id) values (p_league, auth.uid(), p_last)
  on conflict (league_id, user_id) do update set last_id = greatest(chat_reads.last_id, excluded.last_id);
end $$;

create or replace function chat_react(p_msg bigint, p_emoji text) returns void language plpgsql security definer set search_path = public as $$
declare lg uuid;
begin
  select league_id into lg from chat_messages where id = p_msg;
  if lg is null or not is_member(lg) then raise exception 'Message not found'; end if;
  if p_emoji is null or length(p_emoji) > 16 then raise exception 'Pick a reaction'; end if;
  delete from chat_reactions where message_id = p_msg and user_id = auth.uid() and emoji = p_emoji;
  if not found then insert into chat_reactions(message_id, user_id, emoji) values (p_msg, auth.uid(), p_emoji); end if;
end $$;

create or replace function chat_vote(p_msg bigint, p_opt int) returns void language plpgsql security definer set search_path = public as $$
declare c chat_messages;
begin
  select * into c from chat_messages where id = p_msg;
  if c.id is null or c.kind <> 'poll' or not is_member(c.league_id) then raise exception 'Poll not found'; end if;
  if p_opt < 0 or p_opt >= jsonb_array_length(c.data->'options') then raise exception 'Pick one of the options'; end if;
  insert into poll_votes(message_id, user_id, opt) values (p_msg, auth.uid(), p_opt) on conflict (message_id, user_id) do update set opt = excluded.opt;
end $$;

create or replace function chat_pin(p_msg bigint, p_on boolean) returns void language plpgsql security definer set search_path = public as $$
declare c chat_messages;
begin
  select * into c from chat_messages where id = p_msg;
  if c.id is null or not is_member(c.league_id) then raise exception 'Message not found'; end if;
  if c.user_id is distinct from auth.uid() and not exists (select 1 from leagues where id = c.league_id and commissioner = auth.uid()) then
    raise exception 'Only the commissioner or the author can pin this'; end if;
  update chat_messages set pinned = p_on where id = p_msg;
end $$;

create or replace function chat_delete(p_msg bigint) returns void language plpgsql security definer set search_path = public as $$
declare c chat_messages;
begin
  select * into c from chat_messages where id = p_msg;
  if c.id is null or not is_member(c.league_id) then raise exception 'Message not found'; end if;
  if c.user_id is distinct from auth.uid() and not exists (select 1 from leagues where id = c.league_id and commissioner = auth.uid()) then
    raise exception 'You can only delete your own messages'; end if;
  update chat_messages set deleted = true, pinned = false where id = p_msg;
end $$;

-- every transaction shows up in the chat, like a sports ticker
create or replace function trg_event_to_chat() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.kind in ('sign','extend','tag','release','trade','rookie_draft','commish','phase','champion','join','claim','block')
     and not (new.kind = 'sign' and coalesce(new.data->>'how', '') in ('draft', 'auto')) then
    insert into chat_messages(league_id, user_id, kind, body, data, created_at)
    values (new.league_id, null, 'system', '', to_jsonb(new), new.at);
  end if;
  return new;
end $$;
drop trigger if exists event_to_chat on league_events;
create trigger event_to_chat after insert on league_events for each row execute function trg_event_to_chat();

-- ================= direct messages =================
create or replace function _shares_league(a uuid, b uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from league_members x join league_members y on y.league_id = x.league_id where x.user_id = a and y.user_id = b);
$$;
create or replace function dm_send(p_to uuid, p_body text) returns bigint language plpgsql security definer set search_path = public as $$
declare mid bigint; b text := trim(coalesce(p_body, ''));
begin
  if b = '' then raise exception 'Type a message first'; end if;
  if p_to = auth.uid() or not _shares_league(auth.uid(), p_to) then raise exception 'You can message people in your leagues'; end if;
  insert into direct_messages(from_user, to_user, body) values (auth.uid(), p_to, left(b, 2000)) returning id into mid;
  perform notify(p_to, (select display_name from profiles where id = auth.uid()) || ' sent you a message', left(b, 140), '#/dm/' || auth.uid());
  return mid;
end $$;
create or replace function dm_threads() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(t order by t.last_at desc), '[]') from (
    select other, (select display_name from profiles where id = other) as name, max(created_at) as last_at,
      (array_agg(body order by id desc))[1] as last_body, count(*) filter (where to_user = auth.uid() and read_at is null) as unread
    from (select d.*, case when d.from_user = auth.uid() then d.to_user else d.from_user end as other from direct_messages d
          where d.from_user = auth.uid() or d.to_user = auth.uid()) z group by other) t;
$$;
create or replace function dm_list(p_with uuid, p_before bigint default null) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update direct_messages set read_at = now() where to_user = auth.uid() and from_user = p_with and read_at is null;
  return coalesce((select jsonb_agg(x order by x.id) from (select id, from_user, to_user, body, created_at, read_at from direct_messages
    where ((from_user = auth.uid() and to_user = p_with) or (from_user = p_with and to_user = auth.uid())) and (p_before is null or id < p_before)
    order by id desc limit 100) x), '[]');
end $$;
-- people you can message: everyone who shares a league with you
create or replace function dm_people() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(distinct jsonb_build_object('user_id', p.id, 'name', p.display_name)), '[]')
  from league_members x join league_members y on y.league_id = x.league_id join profiles p on p.id = y.user_id
  where x.user_id = auth.uid() and y.user_id <> auth.uid() and p.id in (select id from auth.users where email not like 'bot-%@mock.invalid');
$$;

-- ================= trade block, interest, exploding offers =================
create or replace function set_trade_block(p_league uuid, p_player text, p_on boolean, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from contracts where league_id = p_league and player_id = p_player and user_id = auth.uid()) then raise exception 'He is not on your team'; end if;
  if p_on then
    insert into trade_block(league_id, player_id, user_id, note) values (p_league, p_player, auth.uid(), left(p_note, 140))
    on conflict (league_id, player_id) do update set user_id = excluded.user_id, note = excluded.note, created_at = now();
    insert into league_events(league_id, kind, actor, player_id, data) values (p_league, 'block', auth.uid(), p_player, jsonb_build_object('note', left(p_note, 140)));
  else delete from trade_block where league_id = p_league and player_id = p_player; end if;
end $$;
create or replace function show_interest(p_league uuid, p_player text) returns void language plpgsql security definer set search_path = public as $$
declare own uuid;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select user_id into own from contracts where league_id = p_league and player_id = p_player;
  if own is null or own = auth.uid() then raise exception 'Pick a player on another team'; end if;
  insert into trade_interest(league_id, player_id, user_id) values (p_league, p_player, auth.uid()) on conflict do nothing;
  if found then perform notify(own, 'Trade interest', _member_name(p_league, auth.uid()) || ' is interested in ' || (select name from players where id = p_player), '#/l/' || p_league || '/trades'); end if;
end $$;
-- the proposer can make an offer explode after a number of hours
create or replace function set_trade_expiry(p_trade uuid, p_hours int) returns void language plpgsql security definer set search_path = public as $$
begin
  update trades set expires_at = case when p_hours > 0 then now() + make_interval(hours => least(p_hours, 168)) end
  where id = p_trade and proposer = auth.uid() and status = 'pending';
  if not found then raise exception 'Only the proposer can set that on a pending trade'; end if;
end $$;
create or replace function mark_counter(p_trade uuid, p_of uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  update trades set counter_of = p_of where id = p_trade and proposer = auth.uid();
end $$;
create or replace function expire_trades() returns void language sql security definer set search_path = public as $$
  update trades set status = 'expired' where status = 'pending' and expires_at is not null and expires_at < now();
$$;
alter table trades drop constraint if exists trades_status_check;
alter table trades add constraint trades_status_check check (status in ('pending','accepted','rejected','cancelled','expired'));

-- ================= nicknames, team look =================
create or replace function set_nickname(p_league uuid, p_player text, p_nick text) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  if trim(coalesce(p_nick, '')) = '' then delete from player_nicknames where league_id = p_league and player_id = p_player and user_id = auth.uid();
  else insert into player_nicknames(league_id, player_id, user_id, nickname) values (p_league, p_player, auth.uid(), left(trim(p_nick), 30))
       on conflict (league_id, player_id, user_id) do update set nickname = excluded.nickname; end if;
end $$;
create or replace function set_team_look(p_league uuid, p_avatar text, p_color text) returns void language plpgsql security definer set search_path = public as $$
begin
  if p_color is not null and p_color !~ '^#[0-9a-fA-F]{6}$' then raise exception 'Pick a color'; end if;
  update league_members set avatar = left(nullif(trim(p_avatar), ''), 8), color = p_color where league_id = p_league and user_id = auth.uid();
  if not found then raise exception 'You are not in this league'; end if;
end $$;

-- ================= co-owners =================
create or replace function coowner_code(p_league uuid) returns text language plpgsql security definer set search_path = public as $$
declare c text;
begin
  c := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
  update league_members set co_code = c where league_id = p_league and user_id = auth.uid();
  if not found then raise exception 'You are not in this league'; end if;
  return c;
end $$;
create or replace function join_as_coowner(p_code text) returns jsonb language plpgsql security definer set search_path = public as $$
declare m league_members;
begin
  select * into m from league_members where co_code = upper(trim(p_code)) limit 1;
  if m.league_id is null then raise exception 'That co-owner code does not match a team'; end if;
  if m.user_id = auth.uid() then raise exception 'That is your own team'; end if;
  insert into coowners(league_id, owner, user_id) values (m.league_id, m.user_id, auth.uid())
  on conflict (league_id, user_id) do update set owner = excluded.owner;
  update league_members set co_code = null where league_id = m.league_id and user_id = m.user_id;
  return jsonb_build_object('league_id', m.league_id, 'team', m.team_name);
end $$;
create or replace function remove_coowner(p_league uuid, p_user uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  delete from coowners where league_id = p_league and user_id = p_user
    and (owner = auth.uid() or p_user = auth.uid() or exists (select 1 from leagues where id = p_league and commissioner = auth.uid()));
end $$;
-- your leagues: the ones you own a team in, plus teams you co-own
create or replace function my_leagues() returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(x), '[]') from (
    select l.id, l.name, l.season, l.phase, l.join_code, l.team_count, l.champion, l.is_mock, m.team_name as team, null::uuid as co_of
    from league_members m join leagues l on l.id = m.league_id where m.user_id = auth.uid()
    union all
    select l.id, l.name, l.season, l.phase, l.join_code, l.team_count, l.champion, l.is_mock, m.team_name, c.owner
    from coowners c join leagues l on l.id = c.league_id join league_members m on m.league_id = c.league_id and m.user_id = c.owner
    where c.user_id = auth.uid() and not exists (select 1 from league_members z where z.league_id = c.league_id and z.user_id = auth.uid())) x;
$$;

-- act as a team: the commissioner of a mock league (any team) or a co-owner (that team)
create or replace function mock_call(p_league uuid, p_as uuid, p_fn text, p_args jsonb default '{}')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  real_uid uuid := auth.uid(); f oid; names text[]; types oid[]; rets boolean; rvoid boolean;
  parts text[] := '{}'; i int; k text; t text; v jsonb; res jsonb;
begin
  if not exists (select 1 from leagues where id = p_league and is_mock and commissioner = real_uid)
     and not exists (select 1 from coowners where league_id = p_league and owner = p_as and user_id = real_uid) then
    raise exception 'You can only act for teams you manage'; end if;
  if not exists (select 1 from league_members where league_id = p_league and user_id = p_as) then raise exception 'That team is not in this league'; end if;
  if p_fn not in ('league_snapshot','week_view','league_feed','league_history','player_card','my_talks','league_extras','chat_list','chat_post','chat_read','chat_react',
                  'chat_vote','chat_pin','chat_delete','set_trade_block','show_interest','set_trade_expiry','mark_counter','set_nickname','set_team_look','set_slot',
                  'week_awards','power_rankings','own_start','trending','coowner_code',
                  'make_offer','take_counter','draft_pick_player','draft_expire','set_queue','set_autodraft','set_lineup',
                  'release_player','use_tag','rename_team','propose_trade','respond_trade','cancel_trade','rookie_pick') then
    raise exception 'That action can''t be done for another team'; end if;
  if p_args ? 'p_league' and (p_args->>'p_league')::uuid <> p_league then raise exception 'Wrong league'; end if;
  if p_args ? 'p_trade' and not exists (select 1 from trades where id = (p_args->>'p_trade')::uuid and league_id = p_league) then raise exception 'Wrong league'; end if;
  if p_args ? 'p_msg' and not exists (select 1 from chat_messages where id = (p_args->>'p_msg')::bigint and league_id = p_league) then raise exception 'Wrong league'; end if;
  if p_args ? 'p_user' and not exists (select 1 from league_members where league_id = p_league and user_id = (p_args->>'p_user')::uuid) then raise exception 'Wrong league'; end if;
  select p.oid, p.proargnames, p.proargtypes::oid[], p.proretset, p.prorettype = 'void'::regtype into f, names, types, rets, rvoid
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

-- ================= IR and taxi squad =================
create or replace function team_roster_count(p_league uuid, p_user uuid) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from contracts where league_id = p_league and user_id = p_user and slot = 'active';
$$;
create or replace function team_roster_next(p_league uuid, p_user uuid) returns int
language sql stable security definer set search_path = public as $$
  select count(*)::int from contracts where league_id = p_league and user_id = p_user and slot = 'active' and (next_years is not null or years_left > 1);
$$;
create or replace function set_slot(p_league uuid, p_player text, p_slot text) returns void language plpgsql security definer set search_path = public as $$
declare l leagues; c contracts; p players; n int;
begin
  select * into l from leagues where id = p_league;
  select * into c from contracts where league_id = p_league and player_id = p_player and user_id = auth.uid();
  if c.player_id is null then raise exception 'He is not on your team'; end if;
  select * into p from players where id = p_player;
  if p_slot not in ('active','ir','taxi') then raise exception 'Pick active, IR or taxi'; end if;
  if p_slot = c.slot then return; end if;
  if p_slot = 'ir' then
    if coalesce(p.injury, '') not in ('Injured Reserve', 'Out', 'Physically Unable to Perform', 'Suspended') and coalesce(p.status, '') <> 'RES' then
      raise exception '% has to be out or on injured reserve to use an IR spot', p.name; end if;
    select count(*) into n from contracts where league_id = p_league and user_id = auth.uid() and slot = 'ir';
    if n >= l.ir_slots then raise exception 'Your IR spots are full (%)', l.ir_slots; end if;
  elsif p_slot = 'taxi' then
    if coalesce(p.experience, 99) > 1 then raise exception 'Only rookies and second-year players can go on the taxi squad'; end if;
    select count(*) into n from contracts where league_id = p_league and user_id = auth.uid() and slot = 'taxi';
    if n >= l.taxi_slots then raise exception 'Your taxi squad is full (%)', l.taxi_slots; end if;
  else
    if team_roster_count(p_league, auth.uid()) >= roster_limit(l) then raise exception 'Your roster is full (%). Release someone or use IR first.', roster_limit(l); end if;
  end if;
  -- he can't stay in a lineup slot for weeks that haven't locked
  if p_slot <> 'active' then
    delete from lineups lu where lu.league_id = p_league and lu.user_id = auth.uid() and lu.player_id = p_player and lu.season = l.season
      and lu.week >= nfl_current_week(l.season)
      and not exists (select 1 from nfl_games g where g.season = l.season and g.week = lu.week and p.nfl_team in (g.home, g.away) and g.kickoff <= now());
  end if;
  update contracts set slot = p_slot where league_id = p_league and player_id = p_player;
  insert into league_events(league_id, kind, actor, player_id, data) values (p_league, 'slot', auth.uid(), p_player, jsonb_build_object('slot', p_slot));
end $$;
create or replace function trg_lineup_active() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.player_id is not null and exists (select 1 from contracts where league_id = new.league_id and player_id = new.player_id and slot <> 'active') then
    raise exception '% is on IR or the taxi squad. Activate him first.', (select name from players where id = new.player_id); end if;
  return new;
end $$;
drop trigger if exists lineup_active on lineups;
create trigger lineup_active before insert or update on lineups for each row execute function trg_lineup_active();
create or replace function trg_contract_owner_slot() returns trigger language plpgsql as $$
begin
  if new.user_id is distinct from old.user_id then new.slot := 'active'; end if;
  return new;
end $$;
drop trigger if exists contract_owner_slot on contracts;
create trigger contract_owner_slot before update on contracts for each row execute function trg_contract_owner_slot();

-- ================= dues =================
create or replace function set_dues(p_league uuid, p_amount int) returns void language plpgsql security definer set search_path = public as $$
begin
  update leagues set dues = greatest(0, least(coalesce(p_amount, 0), 100000)) where id = p_league and commissioner = auth.uid();
  if not found then raise exception 'Only the commissioner can set dues'; end if;
end $$;
create or replace function mark_dues(p_league uuid, p_user uuid, p_paid boolean) returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from leagues where id = p_league and commissioner = auth.uid()) then raise exception 'Only the commissioner can mark dues'; end if;
  update league_members set dues_paid = p_paid where league_id = p_league and user_id = p_user;
end $$;
create or replace function league_settings_extra(p_league uuid, p_ir int, p_taxi int) returns void language plpgsql security definer set search_path = public as $$
begin
  update leagues set ir_slots = greatest(0, least(p_ir, 5)), taxi_slots = greatest(0, least(p_taxi, 6)) where id = p_league and commissioner = auth.uid();
  if not found then raise exception 'Only the commissioner can change that'; end if;
end $$;

-- ================= everything the new screens need in one read =================
create or replace function league_extras(p_league uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l leagues; isc boolean;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league; isc := l.commissioner = auth.uid();
  return jsonb_build_object(
    'slots', coalesce((select jsonb_object_agg(player_id, slot) from contracts where league_id = p_league and slot <> 'active'), '{}'),
    'teams', coalesce((select jsonb_object_agg(user_id, jsonb_build_object('avatar', avatar, 'color', color, 'dues_paid', dues_paid,
        'co', (select coalesce(jsonb_agg(jsonb_build_object('user_id', c.user_id, 'name', p.display_name)), '[]') from coowners c join profiles p on p.id = c.user_id where c.league_id = p_league and c.owner = m.user_id),
        'co_code', case when m.user_id = auth.uid() then m.co_code end)) from league_members m where league_id = p_league), '{}'),
    'block', coalesce((select jsonb_agg(jsonb_build_object('player_id', player_id, 'user_id', user_id, 'note', note, 'at', created_at) order by created_at desc) from trade_block where league_id = p_league), '[]'),
    'interest', coalesce((select jsonb_object_agg(player_id, n) from (select player_id, count(*) n from trade_interest t where t.league_id = p_league
        and exists (select 1 from contracts c where c.league_id = p_league and c.player_id = t.player_id and c.user_id = auth.uid()) group by player_id) z), '{}'),
    'my_interest', coalesce((select jsonb_agg(player_id) from trade_interest where league_id = p_league and user_id = auth.uid()), '[]'),
    'nicknames', coalesce((select jsonb_object_agg(player_id, nickname) from player_nicknames where league_id = p_league and user_id = auth.uid()), '{}'),
    'dues', l.dues, 'ir_slots', l.ir_slots, 'taxi_slots', l.taxi_slots,
    'trade_meta', coalesce((select jsonb_object_agg(id, jsonb_build_object('expires_at', expires_at, 'counter_of', counter_of)) from trades where league_id = p_league and (expires_at is not null or counter_of is not null)), '{}'),
    'unread', (select count(*) from chat_messages c where c.league_id = p_league and c.id > coalesce((select last_id from chat_reads where league_id = p_league and user_id = auth.uid()), 0)
        and c.user_id is distinct from auth.uid()),
    'dm_unread', (select count(*) from direct_messages where to_user = auth.uid() and read_at is null),
    'last_msg', (select max(id) from chat_messages where league_id = p_league));
end $$;

-- ================= rostered % and started % across every real league in the app =================
create or replace function own_start(p_season int, p_week int) returns jsonb language sql stable security definer set search_path = public as $$
  with lg as (select id from leagues where not is_mock and phase in ('season','fa','draft')), n as (select greatest(count(*), 1) n from lg)
  select coalesce(jsonb_object_agg(pid, jsonb_build_array(own, st)), '{}') from (
    select c.player_id pid, round(100.0 * count(distinct c.league_id) / (select n from n)) own,
      round(100.0 * (select count(distinct lu.league_id) from lineups lu where lu.player_id = c.player_id and lu.season = p_season and lu.week = p_week and lu.league_id in (select id from lg)) / (select n from n)) st
    from contracts c where c.league_id in (select id from lg) group by c.player_id) z;
$$;

-- ================= trending: signings and releases in the last 3 days, across every real league =================
create or replace function trending(p_hours int default 72) returns jsonb language sql stable security definer set search_path = public as $$
  with ev as (select e.player_id, e.kind from league_events e join leagues l on l.id = e.league_id
              where not l.is_mock and e.at > now() - make_interval(hours => least(p_hours, 336)) and e.player_id is not null)
  select jsonb_build_object(
    'up', coalesce((select jsonb_agg(jsonb_build_object('player_id', player_id, 'n', n) order by n desc) from (select player_id, count(*) n from ev where kind in ('sign','draft','rookie') group by 1 order by 2 desc limit 15) a), '[]'),
    'down', coalesce((select jsonb_agg(jsonb_build_object('player_id', player_id, 'n', n) order by n desc) from (select player_id, count(*) n from ev where kind in ('release','walk') group by 1 order by 2 desc limit 15) b), '[]'),
    'talks', coalesce((select jsonb_agg(jsonb_build_object('player_id', player_id, 'n', n) order by n desc) from (
        select n.player_id, count(*) n from negotiations n join leagues l on l.id = n.league_id where not l.is_mock and n.season = l.season and n.phase = l.phase
        group by 1 order by 2 desc limit 15) c), '[]'));
$$;

-- ================= weekly awards =================
create or replace function week_awards(p_league uuid, p_week int) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l leagues;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league;
  return (with g as (
      select week, home as u, home_pts as pf, away as o, away_pts as pa from matchups where league_id = p_league and season = l.season and week = p_week
      union all select week, away, away_pts, home, home_pts from matchups where league_id = p_league and season = l.season and week = p_week),
    starts as (select lu.user_id, lu.player_id, coalesce(s.pts, 0) pts from lineups lu left join player_week_stats s on s.player_id = lu.player_id and s.season = l.season and s.week = p_week
               where lu.league_id = p_league and lu.season = l.season and lu.week = p_week and lu.player_id is not null),
    bench as (select c.user_id, c.player_id, s.pts from contracts c join player_week_stats s on s.player_id = c.player_id and s.season = l.season and s.week = p_week
              where c.league_id = p_league and not exists (select 1 from lineups lu where lu.league_id = p_league and lu.season = l.season and lu.week = p_week and lu.player_id = c.player_id)),
    benchsum as (select user_id, sum(pts) pts from bench group by 1)
    select jsonb_build_object('week', p_week,
      'high', (select jsonb_build_object('user_id', u, 'pts', pf) from g order by pf desc limit 1),
      'low', (select jsonb_build_object('user_id', u, 'pts', pf) from g where pf > 0 order by pf asc limit 1),
      'blowout', (select jsonb_build_object('user_id', u, 'other', o, 'margin', pf - pa) from g order by pf - pa desc limit 1),
      'closest', (select jsonb_build_object('user_id', u, 'other', o, 'margin', pf - pa) from g where pf >= pa and pf > 0 order by pf - pa asc limit 1),
      'unlucky', (select jsonb_build_object('user_id', u, 'pts', pf) from g where pf < pa order by pf desc limit 1),
      'best_start', (select jsonb_build_object('user_id', user_id, 'player_id', player_id, 'pts', pts) from starts order by pts desc limit 1),
      'bench_king', (select jsonb_build_object('user_id', user_id, 'player_id', player_id, 'pts', pts) from bench order by pts desc limit 1),
      'left_on_bench', (select jsonb_build_object('user_id', user_id, 'pts', pts) from benchsum order by pts desc limit 1)));
end $$;

-- ================= power rankings: all-play record + points + roster value =================
create or replace function power_rankings(p_league uuid) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l leagues;
begin
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  select * into l from leagues where id = p_league;
  return coalesce((with g as (
      select week, home as u, home_pts as pf, away_pts as pa from matchups where league_id = p_league and season = l.season and (home_pts > 0 or away_pts > 0)
      union all select week, away, away_pts, home_pts from matchups where league_id = p_league and season = l.season and (home_pts > 0 or away_pts > 0)),
    ap as (select a.u, count(*) filter (where a.pf > b.pf) w, count(*) filter (where a.pf < b.pf) lo from g a join g b on a.week = b.week and a.u <> b.u group by a.u),
    rec as (select u, count(*) filter (where pf > pa) w, count(*) filter (where pf < pa) lo, sum(pf) pf, avg(pf) avg_pf from g group by u),
    val as (select c.user_id u, sum(coalesce(a.b3 * l.cap / 1000.0, 0) - c.salary)::int v from contracts c left join player_asks a on a.player_id = c.player_id where c.league_id = p_league group by 1),
    t as (select m.user_id u, coalesce(rec.w, 0) w, coalesce(rec.lo, 0) lo, coalesce(rec.pf, 0) pf, coalesce(ap.w, 0) apw, coalesce(ap.lo, 0) apl, coalesce(val.v, 0) v
          from league_members m left join rec on rec.u = m.user_id left join ap on ap.u = m.user_id left join val on val.u = m.user_id where m.league_id = p_league),
    s as (select *, 0.5 * (case when apw + apl > 0 then apw::numeric / (apw + apl) else 0.5 end)
                 + 0.3 * percent_rank() over (order by pf) + 0.2 * percent_rank() over (order by v) as score from t)
    select jsonb_agg(jsonb_build_object('user_id', u, 'w', w, 'l', lo, 'pf', round(pf, 1), 'all_w', apw, 'all_l', apl, 'value', v, 'score', round(score * 100)) order by score desc) from s), '[]');
end $$;

-- ================= cron: explode old trade offers every minute =================
create or replace function espn_tick_trades() returns void language sql security definer set search_path = public as $$ select expire_trades(); $$;

-- ================= grants =================
do $$ declare f text; begin
  foreach f in array array['chat_post(uuid,text,bigint,jsonb)','chat_list(uuid,bigint,bigint,int)','chat_read(uuid,bigint)','chat_react(bigint,text)','chat_vote(bigint,int)',
    'chat_pin(bigint,boolean)','chat_delete(bigint)','dm_send(uuid,text)','dm_threads()','dm_list(uuid,bigint)','dm_people()','set_trade_block(uuid,text,boolean,text)',
    'show_interest(uuid,text)','set_trade_expiry(uuid,int)','mark_counter(uuid,uuid)','set_nickname(uuid,text,text)','set_team_look(uuid,text,text)','coowner_code(uuid)',
    'join_as_coowner(text)','remove_coowner(uuid,uuid)','my_leagues()','mock_call(uuid,uuid,text,jsonb)','set_slot(uuid,text,text)','set_dues(uuid,int)','mark_dues(uuid,uuid,boolean)',
    'league_settings_extra(uuid,int,int)','league_extras(uuid)','own_start(int,int)','trending(int)','week_awards(uuid,int)','power_rankings(uuid)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
  foreach f in array array['_member_name(uuid,uuid)','_shares_league(uuid,uuid)','trg_event_to_chat()','expire_trades()','espn_tick_trades()','trg_lineup_active()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
