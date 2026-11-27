-- ===== NFL-style money: amounts are in $100K units ($255M cap = 2550) =====
create or replace function money_txt(u numeric) returns text language sql immutable as $$
  select '$' || trim(trailing '.' from trim(trailing '0' from to_char(u / 10.0, 'FM999990.0'))) || 'M';
$$;
alter table leagues alter column cap set default 2550;
alter table leagues alter column min_salary set default 8;
alter table leagues alter column max_salary set default 638;
update leagues set cap = 2550, min_salary = 8, max_salary = 638 where cap = 1000;

drop function if exists price_base(text,int,double precision,double precision,double precision,double precision,double precision,int,int,int);
create or replace function price_base(pos text, age int, ppg double precision, gp double precision, games double precision,
  ppg2 double precision, g2 double precision, rnk int, prnk int, yrs int) returns numeric
language plpgsql immutable as $$
declare
  repl double precision := case pos when 'QB' then 13.6 when 'TE' then 10.3 else 10.2 end;
  tagv double precision := case pos when 'QB' then 141 when 'RB' then 166 when 'WR' then 175 else 108 end;
  posw double precision := case pos when 'QB' then .85 when 'TE' then .75 else 1 end;
  s int := case pos when 'QB' then 24 when 'RB' then 22 when 'WR' then 23 else 24 end;
  e int := case pos when 'QB' then 33 when 'RB' then 26 when 'WR' then 28 else 29 end;
  d double precision := case pos when 'QB' then .06 when 'RB' then .12 else .08 end;
  qp double precision; qp2 double precision; fb1 double precision; f double precision;
  am double precision; wp double precision; av double precision; ts double precision; lm double precision;
  lrank int; prime double precision; dyn double precision; v double precision; w double precision;
  m1 double precision; m2 double precision; m3 double precision; m4 double precision; m5 double precision; m6 double precision; m7 double precision; m8 double precision; m9 double precision; m10 double precision;
  blend double precision; fo double precision; nseas int; tr double precision; young boolean; vet boolean; cliff int; k int;
  vp double precision;
begin
  age := coalesce(age, 26); ppg := coalesce(ppg,0); gp := coalesce(gp,0); games := coalesce(games, gp);
  ppg2 := coalesce(ppg2,0); g2 := coalesce(g2,0); rnk := coalesce(rnk, 999); prnk := coalesce(prnk, 999);
  -- sample size: a season counts fully at 8 games
  fb1 := case when ppg2 > 0 and g2 >= 4 then ppg2 else repl end;
  qp2 := case when ppg2 > 0 then least(1, g2/8) * ppg2 + (1 - least(1, g2/8)) * repl else ppg2 end;
  qp := least(1, gp/8) * ppg + (1 - least(1, gp/8)) * fb1;
  if qp <= 0 and qp2 <= 0 then return 0.1; end if;  -- no production at all
  am := case when age < s then least(1.12, 1.05 + .03*(s-age)) when age <= e then 1.05 else greatest(.4, 1.05 - d*(age-e)) end;
  -- two-year weighted ppg (75/25 on a breakout)
  w := (case when qp > 0 then .6 else 0 end) + (case when qp2 > 0 then .4 else 0 end);
  v := ((case when qp > 0 then qp*.6 else 0 end) + (case when qp2 > 0 then qp2*.4 else 0 end)) / w;
  if qp2 > 0 and qp >= 1.3 * v then
    w := (case when qp > 0 then .75 else 0 end) + .25;
    wp := ((case when qp > 0 then qp*.75 else 0 end) + qp2*.25) / w;
  else wp := v; end if;
  -- availability over the seasons he played
  av := .6 + .4 * ((case when qp > 0 then least(1, games/17) else 0 end) + (case when qp2 > 0 then least(1, g2/17) else 0 end))
              / ((case when qp > 0 then 1 else 0 end) + (case when qp2 > 0 then 1 else 0 end));
  ts := case when rnk <= 1 then 1 when rnk > 36 then 0 else 1 - (rnk-1)*(.82/35) end;
  young := age <= s + 1; vet := age > e;
  lm := (case when young then array[.9,.97,1.05,1.12,1.2] when vet then array[1.15,1.05,.97,.92,.88] else array[1.05,1,1,1.03,1.06] end)[least(5, greatest(1, yrs))];
  lrank := case when games >= 8 and prnk > 0 then prnk else rnk end;
  prime := greatest(0, e - age + 1);
  vp := greatest(0, qp - repl) * 26.3;
  dyn := .5*vp + .5*vp*least(1.4, greatest(.2, least(prime, yrs)/3.0));
  m1 := greatest(0, least(250, 250 * posw * power(.92, lrank - 1) * am));  -- rank ladder
  m2 := greatest(0, least(250, vp));  -- points over replacement
  m3 := greatest(0, least(250, vp * am));  -- production x age
  m4 := greatest(0, least(250, 12 * 1000 * 108.6/100 * greatest(0, qp - repl) / 525));  -- share of the cap
  m5 := greatest(0, least(250, greatest(0, wp - repl) * 26.3));  -- two-year weighted
  m6 := greatest(0, least(250, vp * av));  -- durability
  m7 := greatest(0, least(250, dyn));  -- dynasty now + later
  m8 := greatest(0, least(250, tagv * ts));  -- franchise-tag scale
  m9 := greatest(0, least(250, vp * am * lm));  -- length leverage
  m10 := greatest(0, least(250, (.35*greatest(0, wp - repl)*26.3*am + .2*vp*av + .2*tagv*ts + .25*dyn) * lm));  -- the agent
  blend := (m1*5 + m2*10 + m3*15 + m4*10 + m5*15 + m6*10 + m7*10 + m8*5 + m9*5 + m10*15) / 100.0;
  -- fall-off past the cliff age, and track record
  cliff := case pos when 'QB' then 32 when 'RB' then 26 when 'WR' then 28 else 29 end;
  if age <= cliff then fo := 1;
  else
    k := age - cliff;
    fo := case pos
      when 'QB' then (array[.96,.92,.86,.78,.70,.60])[least(6,k)]
      when 'RB' then (array[.92,.82,.70,.58,.45])[least(5,k)]
      when 'WR' then (array[.94,.87,.78,.68,.58])[least(5,k)]
      else (array[.93,.85,.75,.65,.55])[least(5,k)] end;
  end if;
  nseas := (case when ppg > 0 and gp >= 8 then 1 else 0 end) + (case when ppg2 > 0 and g2 >= 8 then 1 else 0 end);
  tr := (array[.75,.85,1])[nseas + 1];
  return round(greatest(0.1, least(250, blend * fo * tr))::numeric, 3);
end $$;

-- deterministic "flexibility" per player (how far below his ask he will still sign), same as the Negotiation Room

create or replace function reprice_players() returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  with r as (
    select id,
      case when coalesce(games,0) > 0 then rank() over (partition by pos order by coalesce(ppg,0) * coalesce(games,0) desc) else 999 end rk,
      case when coalesce(games,0) > 0 then rank() over (partition by pos order by (coalesce(games,0) > 0) desc, coalesce(ppg,0) desc) else 999 end prk
    from players)
  update players p set rank_pos = r.rk, ppg_rank = r.prk from r where r.id = p.id;

  insert into player_asks(player_id, b1, b2, b3, b4, b5, flex)
  select id, b[1], b[2], b[3], b[4], b[5],
    round(least(.95, greatest(.85, .86 + .06 * b[3] / 250.0 + ((name_hash(name) % 100) / 100.0 - .5) * .04))::numeric, 4)
  from (select p.id, p.name, array(select price_base(p.pos, p.age, p.ppg, p.games, p.games, p.ppg_prev, p.games_prev, p.rank_pos, p.ppg_rank, y)
                                   from generate_series(1,5) y order by y) b
        from players p) x
  on conflict (player_id) do update set b1 = excluded.b1, b2 = excluded.b2, b3 = excluded.b3, b4 = excluded.b4, b5 = excluded.b5, flex = excluded.flex;
  get diagnostics n = row_count;
  -- franchise tag price: average 1-year price of the top 5 at each position
  insert into tag_prices(pos, amount)
  select pos, round(avg(b1))::int from (select p.pos, a.b1, row_number() over (partition by p.pos order by a.b1 desc) rn
    from player_asks a join players p on p.id = a.player_id) t where rn <= 5 group by pos
  on conflict (pos) do update set amount = excluded.amount;
  return n;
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
  if p_salary < l.min_salary or p_salary > l.max_salary then raise exception 'Salary must be between % and %', money_txt(l.min_salary), money_txt(l.max_salary); end if;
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
  if p_salary < need then raise exception 'He will not sign for less than % over % years', money_txt(need), p_years; end if;
  if p_salary > l.max_salary then raise exception 'The max salary is %', money_txt(l.max_salary); end if;
  left_after := l.roster_size - team_roster_count(p_league, p_user) - 1;
  if team_cap_used(p_league, p_user) + p_salary + l.min_salary * left_after > l.cap then
    raise exception 'That leaves too little cap to fill your roster. Keep % per open spot.', money_txt(l.min_salary);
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

create or replace function check_room(l leagues, p_player text, p_salary int, p_mode text) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  -- in free agency everything is measured against next season (an extension adds his new salary and his spot back)
  if roster_now(l, auth.uid()) >= roster_limit(l) then
    raise exception '%roster is full (% players). Release someone first.', case when l.phase = 'fa' then 'Your offseason ' else 'Your ' end, roster_limit(l);
  end if;
  if cap_now(l, auth.uid()) + p_salary > l.cap then
    raise exception 'That is more than your %cap space (% left)', case when l.phase = 'fa' then 'next-season ' else '' end, money_txt(l.cap - cap_now(l, auth.uid()));
  end if;
end $$;

-- free agency signings start next season; in-season signings start now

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
  if team_cap_next(p_league, auth.uid()) + amt > l.cap then raise exception 'The tag (%) does not fit under next season''s cap', money_txt(amt); end if;
  update contracts set next_salary = amt, next_years = 1, next_tag = true where league_id = p_league and player_id = p_player;
  update league_members set tag_season = l.season where league_id = p_league and user_id = auth.uid();
  return jsonb_build_object('k','ok','tag',true,'a',amt,'y',1);
end $$;

-- rookie pay by slot: 2.5% of the cap for the first pick down to the league minimum
create or replace function rookie_salary(p_pick int, p_total int, p_cap int, p_min int) returns int language sql immutable as $$
  select greatest(p_min, round(p_cap * (25 - 24.0 * (p_pick - 1) / greatest(1, p_total - 1)) / 1000.0))::int;
$$;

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
  sal := rookie_salary(pk.pick_no, total, l.cap, l.min_salary); yrs := case when pk.round = 1 then 4 else 3 end;
  if team_roster_next(p_league, p_user) >= roster_limit(l) then raise exception 'Your offseason roster is full (% players). Release someone to make room.', roster_limit(l); end if;
  if team_cap_next(p_league, p_user) + sal > l.cap then raise exception 'His % rookie deal does not fit under next season''s cap', money_txt(sal); end if;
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

create or replace function commish_edit_contract(p_league uuid, p_player text, p_salary int, p_years int) returns void
language plpgsql security definer set search_path = public as $$
declare l leagues := must_commish(p_league); c contracts;
begin
  select * into c from contracts where league_id = p_league and player_id = p_player;
  if c.player_id is null then raise exception 'Nobody has that player'; end if;
  if p_salary < 0 or p_salary > l.max_salary or p_years < 1 or p_years > 5 then raise exception 'Salary up to % and 1–5 years', money_txt(l.max_salary); end if;
  update contracts set salary = p_salary, years_left = p_years where league_id = p_league and player_id = p_player;
  perform log_event(p_league, 'commish', auth.uid(), p_player, jsonb_build_object('action', 'edit', 'from', c.salary || ' x ' || c.years_left, 'to', p_salary || ' x ' || p_years), c.user_id);
end $$;

create or replace function create_league(p_name text, p_team text, p_teams int, p_pick_seconds int, p_start_week int)
returns leagues language plpgsql security definer set search_path = public as $$
declare l leagues;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if coalesce(trim(p_name),'') = '' then raise exception 'Give the league a name'; end if;
  if p_teams not in (4,6,8,10,12,14,16) then raise exception 'Team count must be an even number from 4 to 16'; end if;
  insert into leagues(name, commissioner, team_count, cap, roster_size, pick_seconds, start_week, reg_end, min_salary, max_salary)
  values (trim(p_name), auth.uid(), p_teams, 2550, 28, greatest(0, coalesce(p_pick_seconds,120)),
          greatest(1, least(17, coalesce(p_start_week,1))),
          case when coalesce(p_start_week,1) <= 11 then 14 else 17 end, 8, 638)
  returning * into l;
  insert into league_members(league_id, user_id, team_name) values (l.id, auth.uid(), coalesce(nullif(trim(p_team),''),'My Team'));
  return l;
end $$;

revoke all on function money_txt(numeric), price_base(text,int,double precision,double precision,double precision,double precision,double precision,int,int,int), reprice_players(), make_offer(uuid,text,int,int), do_pick(uuid,uuid,text,int,int), check_room(leagues,text,int,text), use_tag(uuid,text), rookie_salary(int,int,int,int), do_rookie_pick(uuid,uuid,text), commish_edit_contract(uuid,text,int,int), create_league(text,text,int,int,int) from public, anon, authenticated;
grant execute on function make_offer(uuid,text,int,int), use_tag(uuid,text), commish_edit_contract(uuid,text,int,int), create_league(text,text,int,int,int) to authenticated;
