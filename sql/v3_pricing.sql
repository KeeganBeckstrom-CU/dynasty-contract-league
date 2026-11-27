-- ===== v3 pricing: the 10-model contract formula, in the database =====
-- Same math as models.js (calibrated for a 12-team, $1,000 league). Inputs per player:
-- ppg/gp = this season, ppg2/g2 = last season, rnk = position rank, prnk = position PPG rank.
alter table players add column if not exists rank_pos int;
alter table players add column if not exists ppg_rank int;

create or replace function js_round(x double precision) returns int language sql immutable as $$ select floor(x + 0.5)::int $$;
create or replace function pclamp(x double precision) returns int language sql immutable as $$ select greatest(1, least(250, js_round(x))) $$;

create or replace function price_base(pos text, age int, ppg double precision, gp double precision, games double precision,
  ppg2 double precision, g2 double precision, rnk int, prnk int, yrs int) returns int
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
  m1 int; m2 int; m3 int; m4 int; m5 int; m6 int; m7 int; m8 int; m9 int; m10 int;
  blend double precision; fo double precision; nseas int; tr double precision; young boolean; vet boolean; cliff int; k int;
  vp double precision;
begin
  age := coalesce(age, 26); ppg := coalesce(ppg,0); gp := coalesce(gp,0); games := coalesce(games, gp);
  ppg2 := coalesce(ppg2,0); g2 := coalesce(g2,0); rnk := coalesce(rnk, 999); prnk := coalesce(prnk, 999);
  -- sample size: a season counts fully at 8 games
  fb1 := case when ppg2 > 0 and g2 >= 4 then ppg2 else repl end;
  qp2 := case when ppg2 > 0 then least(1, g2/8) * ppg2 + (1 - least(1, g2/8)) * repl else ppg2 end;
  qp := least(1, gp/8) * ppg + (1 - least(1, gp/8)) * fb1;
  if qp <= 0 and qp2 <= 0 then return 1; end if;  -- no production at all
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
  m1 := pclamp(250 * posw * power(.92, lrank - 1) * am);                -- rank ladder
  m2 := pclamp(vp);                                                    -- points over replacement
  m3 := pclamp(vp * am);                                               -- production x age
  m4 := pclamp(12 * 1000 * 108.6/100 * greatest(0, qp - repl) / 525);  -- share of the cap
  m5 := pclamp(greatest(0, wp - repl) * 26.3);                         -- two-year weighted
  m6 := pclamp(vp * av);                                               -- durability
  m7 := pclamp(dyn);                                                   -- dynasty now + later
  m8 := pclamp(tagv * ts);                                             -- franchise-tag scale
  m9 := pclamp(vp * am * lm);                                          -- length leverage
  m10 := pclamp((.35*greatest(0, wp - repl)*26.3*am + .2*vp*av + .2*tagv*ts + .25*dyn) * lm);  -- the agent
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
  return pclamp(blend * fo * tr);
end $$;

-- deterministic "flexibility" per player (how far below his ask he will still sign), same as the Negotiation Room
create or replace function name_hash(t text) returns int language plpgsql immutable as $$
declare h bigint := 7; i int;
begin
  for i in 1..length(t) loop h := (h * 31 + ascii(substr(t, i, 1))) % 100003; end loop;
  return h;
end $$;

-- position ranks from this season's numbers, then new prices for everyone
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
revoke all on function reprice_players() from public, anon, authenticated;
