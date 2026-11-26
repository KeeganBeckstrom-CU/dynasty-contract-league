-- ===== v2 negotiation room, enforced on the server =====
create or replace function sign_contract(l leagues, p_user uuid, p_player text, p_salary int, p_years int, p_mode text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_mode = 'extend' then
    update contracts set next_salary = p_salary, next_years = p_years, next_tag = false
    where league_id = l.id and player_id = p_player and user_id = p_user;
  else
    insert into contracts(league_id,user_id,player_id,salary,years_left,acquired,signed_season)
    values (l.id, p_user, p_player, p_salary, p_years, case when l.phase='fa' then 'fa' else 'signed' end, l.season);
  end if;
  update negotiations set counter_amt = null, counter_yrs = null
  where league_id = l.id and user_id = p_user and player_id = p_player and season = l.season and phase = l.phase;
end $$;

-- which kind of deal this is, with all the eligibility checks
create or replace function talk_mode(l leagues, p_player text) returns text
language plpgsql stable security definer set search_path = public as $$
declare c contracts;
begin
  if not exists(select 1 from players where id = p_player) then raise exception 'Unknown player'; end if;
  if l.phase not in ('season','fa') then raise exception 'Contract talks open after the draft'; end if;
  select * into c from contracts where league_id = l.id and player_id = p_player;
  if c.player_id is null then return 'fa'; end if;
  if c.user_id <> auth.uid() then raise exception 'He is under contract with another team'; end if;
  if l.phase <> 'fa' then raise exception 'You can extend your own players during free agency'; end if;
  if c.years_left > 1 then raise exception 'He still has % years left on his deal', c.years_left; end if;
  if c.next_years is not null then raise exception 'He is already signed for next season'; end if;
  return 'extend';
end $$;

create or replace function check_room(l leagues, p_player text, p_salary int, p_mode text) returns void
language plpgsql stable security definer set search_path = public as $$
declare cur int := 0;
begin
  if p_mode = 'extend' then
    select salary into cur from contracts where league_id = l.id and player_id = p_player;
  elsif team_roster_count(l.id, auth.uid()) >= l.roster_size then
    raise exception 'Your roster is full (% players). Release someone first.', l.roster_size;
  end if;
  if team_cap_used(l.id, auth.uid()) - cur + p_salary > l.cap then
    raise exception 'That is more than your cap space (% left)', l.cap - team_cap_used(l.id, auth.uid()) + cur;
  end if;
end $$;

create or replace function make_offer(p_league uuid, p_player text, p_salary int, p_years int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l leagues; n negotiations; mode text; lim int; A int; F int; c int; first boolean;
  gap numeric; tname text; tpct numeric; nc int; res jsonb; prev int;
begin
  select * into l from leagues where id = p_league;
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  mode := talk_mode(l, p_player);
  if p_years < 1 or p_years > 5 then raise exception 'Contract length must be 1 to 5 years'; end if;
  if p_salary < l.min_salary or p_salary > l.max_salary then raise exception 'Salary must be between $% and $%', l.min_salary, l.max_salary; end if;
  perform check_room(l, p_player, p_salary, mode);

  insert into negotiations(league_id,user_id,player_id,season,phase) values (p_league, auth.uid(), p_player, l.season, l.phase)
  on conflict do nothing;
  select * into n from negotiations where league_id=p_league and user_id=auth.uid() and player_id=p_player and season=l.season and phase=l.phase for update;
  if n.walked then raise exception 'He walked away from you. He will talk again %', case when l.phase='season' then 'in free agency' else 'next season' end; end if;
  lim := case when l.phase = 'season' then 5 else 3 end;
  if n.used >= lim then raise exception 'You are out of offers for him until the next reset'; end if;

  n.used := n.used + 1;
  A := ask_price(l, p_player, p_years, n.mark);
  F := floor_price(l, p_player, p_years, n.mark);
  first := jsonb_array_length(n.hist) = 0;
  c := case when n.counter_amt is not null
       then round(n.counter_amt::numeric * A / nullif(ask_price(l, p_player, n.counter_yrs, n.mark),0))::int end;

  if p_salary >= A then
    res := jsonb_build_object('k','ok','line', case when first then 'signFirst' else 'sign' end);
  elsif c is not null and p_salary >= c then
    res := jsonb_build_object('k','ok','line','sign');
  elsif p_salary < F then
    gap := (F - p_salary)::numeric / A;
    if gap <= .10 then tname := 'Lowball'; tpct := .05;
    elsif gap <= .25 then tname := 'Disrespectful'; tpct := .10;
    else tname := 'Insulting'; tpct := .20; end if;
    n.low := n.low + 1;
    n.mark := n.mark * (1 + tpct);
    if n.low >= 2 then
      n.walked := true; n.counter_amt := null; n.counter_yrs := null;
      res := jsonb_build_object('k','walk','tier',tname,'pct',tpct);
    else
      n.counter_amt := case when c is not null then least(l.max_salary, round(c * (1 + tpct))::int)
                            else ask_price(l, p_player, p_years, n.mark) end;
      n.counter_yrs := p_years;
      res := jsonb_build_object('k','low','tier',tname,'pct',tpct,'c',n.counter_amt);
    end if;
  else
    prev := coalesce(c, A);
    nc := greatest(F, round(p_salary + (prev - p_salary) * .5)::int);
    if nc - p_salary <= greatest(2, A * .02) then
      res := jsonb_build_object('k','ok','line','close');
    else
      n.counter_amt := nc; n.counter_yrs := p_years;
      res := jsonb_build_object('k','counter','c',nc);
    end if;
  end if;

  res := res || jsonb_build_object('a',p_salary,'y',p_years,'t',now());
  update negotiations set used=n.used, low=n.low, walked=n.walked, mark=n.mark, counter_amt=n.counter_amt,
    counter_yrs=n.counter_yrs, hist = hist || jsonb_build_array(res)
  where league_id=p_league and user_id=auth.uid() and player_id=p_player and season=l.season and phase=l.phase;
  if res->>'k' = 'ok' then perform sign_contract(l, auth.uid(), p_player, p_salary, p_years, mode); end if;
  return res || jsonb_build_object('left', lim - n.used);
end $$;

create or replace function take_counter(p_league uuid, p_player text, p_years int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l leagues; n negotiations; mode text; c int; res jsonb;
begin
  select * into l from leagues where id = p_league;
  if not is_member(p_league) then raise exception 'You are not in this league'; end if;
  mode := talk_mode(l, p_player);
  select * into n from negotiations where league_id=p_league and user_id=auth.uid() and player_id=p_player and season=l.season and phase=l.phase for update;
  if n.counter_amt is null or n.walked then raise exception 'There is no counter on the table'; end if;
  if p_years < 1 or p_years > 5 then raise exception 'Contract length must be 1 to 5 years'; end if;
  c := round(n.counter_amt::numeric * ask_price(l, p_player, p_years, n.mark) / nullif(ask_price(l, p_player, n.counter_yrs, n.mark),0))::int;
  perform check_room(l, p_player, c, mode);
  res := jsonb_build_object('k','ok','line','sign','take',true,'a',c,'y',p_years,'t',now());
  update negotiations set hist = hist || jsonb_build_array(res)
  where league_id=p_league and user_id=auth.uid() and player_id=p_player and season=l.season and phase=l.phase;
  perform sign_contract(l, auth.uid(), p_player, c, p_years, mode);
  return res;
end $$;

-- franchise tag: one per team per offseason, on your own expiring player, one year at the position's tag price
create or replace function use_tag(p_league uuid, p_player text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l leagues; c contracts; m league_members; amt int; v_pos text;
begin
  select * into l from leagues where id = p_league;
  select * into m from league_members where league_id = p_league and user_id = auth.uid();
  if m.user_id is null then raise exception 'You are not in this league'; end if;
  if l.phase <> 'fa' then raise exception 'The franchise tag is used in free agency'; end if;
  if m.tag_season = l.season then raise exception 'You already used your tag this offseason'; end if;
  select * into c from contracts where league_id = p_league and player_id = p_player and user_id = auth.uid();
  if c.player_id is null then raise exception 'You can only tag your own players'; end if;
  if c.years_left > 1 then raise exception 'You can only tag a player in the last year of his deal'; end if;
  if c.next_years is not null then raise exception 'He is already signed for next season'; end if;
  select p.pos into v_pos from players p where p.id = p_player;
  select round(amount * l.cap / 1000.0)::int into amt from tag_prices where tag_prices.pos = v_pos;
  if team_cap_used(p_league, auth.uid()) - c.salary + amt > l.cap then raise exception 'The tag ($%) does not fit under your cap', amt; end if;
  update contracts set next_salary = amt, next_years = 1, next_tag = true where league_id = p_league and player_id = p_player;
  update league_members set tag_season = l.season where league_id = p_league and user_id = auth.uid();
  return jsonb_build_object('k','ok','tag',true,'a',amt,'y',1);
end $$;
