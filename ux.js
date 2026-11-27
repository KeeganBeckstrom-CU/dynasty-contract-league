/* ===================== quality of life =====================
   Player profiles (tap any player), My Team (any team's roster), a to-do card,
   a watchlist, quick filters and sorting. Loaded last; boot() runs at the bottom. */

/* ---------- small helpers ---------- */
const teamInfo = t => TEAMS[t] || ['#2a3340', '#3a4656', t || 'Free agent'];
const expLabel = p => p.experience === 0 ? 'Rookie' : p.experience != null ? `Year ${p.experience + 1}` : '';
function avatar(p, size = 44) {
  const [c1, c2] = teamInfo(p.nfl_team);
  return `<span class="av" style="width:${size}px;height:${size}px;background:linear-gradient(135deg,${c1} 0 62%,${c2} 62%)">
    <b style="font-size:${Math.round(size * .38)}px">${p.jersey != null ? p.jersey : p.pos || ''}</b>${TEAMS[p.nfl_team] ? `<img alt="" src="logos/${p.nfl_team}.png" loading="lazy">` : ''}</span>`;
}
function statLine(st) {
  if (!st) return '';
  const out = [];
  if (st.pass_yds != null || st.pass_td) out.push(`${st.pass_yds || 0} pass yds${st.pass_td ? ', ' + st.pass_td + ' TD' : ''}${st.int ? ', ' + st.int + ' INT' : ''}`);
  if (st.rush_yds || st.rush_td) out.push(`${st.rush_yds || 0} rush yds${st.rush_td ? ', ' + st.rush_td + ' TD' : ''}`);
  if (st.rec != null || st.rec_yds) out.push(`${st.rec || 0} rec, ${st.rec_yds || 0} yds${st.rec_td ? ', ' + st.rec_td + ' TD' : ''}`);
  if (st.fum_lost) out.push(`${st.fum_lost} fum`);
  if (st.ret_td) out.push(`${st.ret_td} return TD`);
  return out.join(' · ');
}
const hasSched = () => !!(S.wv && (S.wv.games || []).length);
const ownerOf = pid => { const c = owner(pid); return c ? c.user_id : null; };

/* ---------- watchlist (kept on this device, per league) ---------- */
const wKey = () => 'dcl-watch-' + S.lid;
function watchSet() { try { return new Set(JSON.parse(localStorage.getItem(wKey()) || '[]')); } catch (e) { return new Set(); } }
function toggleWatch(pid) { const s = watchSet(); s.has(pid) ? s.delete(pid) : s.add(pid); try { localStorage.setItem(wKey(), JSON.stringify([...s])); } catch (e) {} return s.has(pid); }

/* nflverse bio: height, weight, college, draft */
function bioLine(b) {
  if (!b) return '';
  const parts = [];
  if (b.height) parts.push(`${Math.floor(b.height / 12)}′${b.height % 12}″`);
  if (b.weight) parts.push(b.weight + ' lbs');
  if (b.college) parts.push(esc(b.college));
  parts.push(b.draft_year && b.draft_round ? `${b.draft_year} R${b.draft_round} #${b.draft_pick}${b.draft_team ? ' ' + esc(b.draft_team) : ''}` : b.rookie_season ? 'Undrafted ' + b.rookie_season : '');
  const pfr = b.pfr_id ? `<a href="https://www.pro-football-reference.com/players/${encodeURIComponent(b.pfr_id[0])}/${encodeURIComponent(b.pfr_id)}.htm" target="_blank" rel="noopener">Career stats</a>` : '';
  return `<div class="tiny mute" style="margin-top:4px">${parts.filter(Boolean).join(' · ')}${pfr ? ' · ' + pfr : ''}</div>`;
}

/* ---------- player profile sheet ---------- */
S.cards = new Map();
function openCard(pid) {
  const p = S.P.get(pid); if (!p) return;
  closeCard();
  const el = document.createElement('div'); el.className = 'sheetwrap'; el.id = 'pcard'; el.dataset.pid = pid;
  el.innerHTML = `<div class="sheet" role="dialog" aria-label="${esc(p.name)}">${cardHTML(pid)}</div>`;
  document.body.appendChild(el); document.body.classList.add('noscroll');
  requestAnimationFrame(() => el.classList.add('open'));
  if (!S.cards.has(pid)) rpc('player_card', { p_league: S.lid, p_player: pid }).then(d => { S.cards.set(pid, d); refreshCard(); }).catch(e => { S.cards.set(pid, { error: e.message }); refreshCard(); });
}
function refreshCard() { const el = document.getElementById('pcard'); if (!el) return; const sh = el.querySelector('.sheet'); const top = sh.scrollTop; sh.innerHTML = cardHTML(el.dataset.pid); sh.scrollTop = top; }
function closeCard() {
  const el = document.getElementById('pcard'); if (!el) return;
  el.remove(); document.body.classList.remove('noscroll');
}
document.addEventListener('keydown', e => { if (e.key === 'Escape') closeCard(); });

function cardHTML(pid) {
  const p = S.P.get(pid) || {}; const l = L(); const d = S.cards.get(pid); const c = owner(pid); const mineP = c && c.user_id === me();
  const [c1, c2, tn] = teamInfo(p.nfl_team); const watching = watchSet().has(pid);
  const ownChip = c ? `<span class="chip ${mineP ? 'on' : ''}">${mineP ? 'Your player' : esc(mem(c.user_id).team)}</span>` : '<span class="chip">Free agent</span>';
  const log = (d && d.log) || []; const cur = log.filter(g => g.season === l.season); const prev = log.filter(g => g.season === l.season - 1);
  // weekly points chart for this season
  const lastWk = Math.max(l.week || 1, ...cur.map(g => g.week), 1);
  const byWk = new Map(cur.map(g => [g.week, g])); const maxPts = Math.max(10, ...cur.map(g => +g.pts || 0));
  const avg = cur.length ? cur.reduce((t, g) => t + (+g.pts || 0), 0) / cur.length : 0;
  const bars = Array.from({ length: lastWk }, (_, i) => { const g = byWk.get(i + 1);
    return `<div class="bar" title="Week ${i + 1}: ${g ? f1(g.pts) : 'no game'}"><i style="height:${g ? Math.max(4, (+g.pts || 0) / maxPts * 100) : 0}%;${g && +g.pts >= avg ? 'background:var(--volt)' : ''}"></i><span>${g ? '' : '·'}</span></div>`; }).join('');
  const logRows = arr => arr.map(g => `<tr><td class="num">${g.week}</td><td>${g.opp ? (g.at ? '@' : 'vs') + ' ' + esc(g.opp) : '<span class="dim">–</span>'}${g.res ? `<div class="tiny mute">${g.res}</div>` : ''}</td><td class="small">${esc(statLine(g.stats)) || '<span class="dim">–</span>'}</td><td class="r num" style="font-size:17px">${f1(g.pts)}</td></tr>`).join('');
  // contract or asks
  let money = '';
  if (c) {
    const v = surplus(c);
    money = `<div class="tiles"><div class="tile"><b>${fm(c.salary)}</b><span>Salary</span></div><div class="tile"><b>${plural(c.years_left, 'yr')}</b><span>Left</span></div>
      ${c.next_years ? `<div class="tile"><b>${fm(c.next_salary)} × ${c.next_years}</b><span>Next deal</span></div>` : ''}<div class="tile"><b>${valTag(v) || '–'}</b><span>Value</span></div></div>
      <p class="tiny dim">Value is his ask today for the years left, minus what he's paid.</p>`;
  } else if (askOf(pid, 1) != null) {
    money = `<div class="lens">${[1,2,3,4,5].map(y => `<div class="ask"><span>${y} yr</span><b>${fm(askOf(pid, y, (S.talks.get(pid) || {}).mark || 1))}</b></div>`).join('')}</div>`;
  }
  // actions that fit the moment
  const acts = [];
  const exp = mineP && l.phase === 'fa' && c.years_left === 1 && c.next_years == null;
  if (mineP) {
    if (l.phase === 'season') acts.push(`<button class="btn" data-go="lineup">Set lineup</button>`);
    if (exp) acts.push(`<button class="btn cy" data-extend="${pid}">Extend</button>`);
    if (l.phase !== 'draft') acts.push(`<button class="btn bad" data-release="${pid}">Release</button>`);
  } else if (c) {
    if (l.phase === 'season' || l.phase === 'fa') acts.push(`<button class="btn cy" data-tradefor="${pid}">Propose a trade</button>`);
  } else if (l.phase === 'season' || l.phase === 'fa') acts.push(`<button class="btn go" data-offer="${pid}">Make an offer</button>`);
  else if (l.phase === 'draft') acts.push(`<button class="btn go" data-draftsel="${pid}">Draft him</button>`);
  const story = [...((d && d.events) || []).map(e => ({ at: e.at, html: eventLine(e) })),
    ...((d && d.traded) || []).map(t => ({ at: t.at, html: `Traded: <b>${esc(mem(t.from).team)}</b> ⇄ <b>${esc(mem(t.to).team)}</b>` }))]
    .filter(x => x.html).sort((a, b) => new Date(b.at) - new Date(a.at));
  return `<div class="grab" data-closecard></div>
    <div class="phead" style="--c1:${c1};--c2:${c2}">
      <button class="btn ghost sm x" data-closecard aria-label="Close">✕</button>
      <div class="row" style="flex-wrap:nowrap;gap:14px">${avatar(p, 64)}<div class="grow" style="min-width:0">
        <h2 class="ell">${esc(p.name)}</h2>
        <div class="small mute">${posTag(p.pos)} ${esc(tn)}${p.age ? ' · ' + p.age + ' yrs' : ''}${expLabel(p) ? ' · ' + expLabel(p) : ''}</div>
        ${bioLine(d && d.bio)}
        <div class="row" style="gap:6px;margin-top:6px">${ownChip}${p.injury ? `<span class="chip" style="color:var(--red);border-color:var(--red)">${esc(p.injury)}</span>` : ''}${p.status === 'RES' ? '<span class="chip">IR</span>' : ''}
          <button class="chip watch ${watching ? 'on' : ''}" data-watch="${pid}">${watching ? '★ Watching' : '☆ Watch'}</button></div></div></div></div>
    <div class="pbody stack">
      <div class="tiles"><div class="tile"><b>${p.games ? f1(p.ppg) : '–'}</b><span>PPG ${l.season}</span></div>
        <div class="tile"><b>${d && d.pos_rank ? p.pos + d.pos_rank : '–'}</b><span>Rank</span></div>
        <div class="tile"><b>${p.games || 0}</b><span>Games</span></div>
        <div class="tile"><b>${p.ppg_prev ? f1(p.ppg_prev) : '–'}${d && d.pos_rank_prev ? `<small class="mute"> ${p.pos}${d.pos_rank_prev}</small>` : ''}</b><span>${l.season - 1}</span></div></div>
      ${acts.length ? `<div class="row acts">${acts.join('')}</div>` : ''}
      ${money ? `<section class="sec"><h3>${c ? 'Contract' : 'His ask'}</h3>${money}</section>` : ''}
      <section class="sec"><div class="between"><h3>${l.season} by week</h3>${cur.length ? `<span class="small mute">avg ${f1(avg)}</span>` : ''}</div>
        ${!d ? '<div class="spin" style="margin:12px auto"></div>' : d.error ? `<p class="small" style="color:var(--red)">${esc(d.error)}</p>` : cur.length ? `<div class="bars">${bars}</div>` : '<p class="small mute">No games yet this season.</p>'}</section>
      ${cur.length ? `<section class="sec"><h3>Game log</h3><div class="tw"><table class="t glog"><thead><tr><th>Wk</th><th>Opp</th><th>Line</th><th class="r">Pts</th></tr></thead><tbody>${logRows(cur)}</tbody></table></div></section>` : ''}
      ${prev.length ? `<details class="sec"><summary><h3 style="display:inline">${l.season - 1} game log</h3> <span class="small mute">${prev.length} games</span></summary><div class="tw"><table class="t glog"><tbody>${logRows(prev)}</tbody></table></div></details>` : ''}
      ${story.length ? `<section class="sec"><h3>In this league</h3>${story.map(x => `<div class="small" style="padding:6px 0;border-bottom:1px solid var(--row)">${x.html}<div class="tiny dim">${new Date(x.at).toLocaleDateString([], { month: 'short', day: 'numeric', year: 'numeric' })}</div></div>`).join('')}</section>` : ''}
      ${d && d.starts ? `<p class="tiny dim">Started ${plural(d.starts, 'week')} for his team this season.</p>` : ''}
    </div>`;
}

/* ---------- My Team: any team's roster ---------- */
S.rsort = S.rsort || 'pos';
function rosterTab() {
  const l = L(); const uid = S.rteam && members().some(m => m.user_id === S.rteam) ? S.rteam : me(); const mineT = uid === me();
  const fa = isFA(); const used = capView(uid); const dead = deadOf(uid);
  const deadNow = dead.filter(d => !fa || d.years_left > 1).reduce((t, d) => t + d.salary, 0);
  const m = members().find(x => x.user_id === uid) || {};
  const rows = contracts().filter(c => c.user_id === uid).map(c => ({ c, p: S.P.get(c.player_id) || { name: '?' }, v: surplus(c) }));
  const sal = c => c.next_years ? c.next_salary : c.salary;
  const sorts = { pos: (a, b) => 'QBRBWRTE'.indexOf(a.p.pos) - 'QBRBWRTE'.indexOf(b.p.pos) || (b.p.ppg || 0) - (a.p.ppg || 0), sal: (a, b) => sal(b.c) - sal(a.c), val: (a, b) => (b.v || 0) - (a.v || 0), ppg: (a, b) => (b.p.ppg || b.p.ppg_prev || 0) - (a.p.ppg || a.p.ppg_prev || 0), age: (a, b) => (a.p.age || 99) - (b.p.age || 99) };
  rows.sort(sorts[S.rsort] || sorts.pos);
  const tm = m.tag_used;
  const row = ({ c, p, v }) => { const exp = c.years_left === 1 && c.next_years == null; const leaving = fa && exp; const g = gameOf(p.nfl_team);
    return `<div class="rrow ${leaving ? 'fade' : ''}" data-card="${p.id}" role="button" tabindex="0">${avatar(p, 42)}
      <div class="grow" style="min-width:0"><div class="nm ell">${esc(p.name)} ${injTag(p)}${rookieTag(p)}${typeof slotOf === 'function' && slotOf(p.id) !== 'active' ? ` <span class="pos" style="color:var(--gold);background:color-mix(in srgb,var(--gold) 14%,transparent)">${slotOf(p.id) === 'ir' ? 'IR' : 'TAXI'}</span>` : ''}</div>
        <div class="sub ell">${posTag(p.pos)} ${esc(teamLabel(p))} · ${p.games ? f1(p.ppg) + ' ppg' : p.ppg_prev ? f1(p.ppg_prev) + ' ppg ’' + String(l.season - 1).slice(2) : 'no stats'}${p.age ? ' · ' + p.age : ''}${l.phase === 'season' && hasSched() && !g ? ' · <b style="color:var(--gold)">BYE</b>' : ''}</div>
        ${mineT && leaving ? `<div class="row" style="gap:6px;margin-top:6px"><span class="tiny" style="color:var(--gold)">Expiring</span><button class="btn cy sm" data-extend="${p.id}">Extend</button>${tm ? '' : `<button class="btn sm" data-tag="${p.id}">Tag</button>`}</div>` : ''}</div>
      <div class="money-r"><b class="num">${fm(sal(c))}</b><span class="tiny mute">× ${plural(c.next_years || c.years_left, 'yr')}${c.next_years ? ' (new)' : ''}</span>${valTag(v)}</div></div>`; };
  let body;
  if (S.rsort === 'pos') {
    const names = { QB: 'Quarterbacks', RB: 'Running backs', WR: 'Wide receivers', TE: 'Tight ends' };
    body = ['QB','RB','WR','TE'].map(k => { const rs = rows.filter(r => r.p.pos === k); return rs.length ? `<div class="grp"><div class="between grph"><span class="up">${names[k]}</span><span class="tiny mute">${rs.length} · ${fm(rs.reduce((t, r) => t + sal(r.c), 0))}</span></div>${rs.map(row).join('')}</div>` : ''; }).join('');
  } else body = rows.map(row).join('');
  const picks = ((S.snap && S.snap.rookie_picks) || []).filter(r => r.owner === uid && !r.player_id && !r.skipped);
  const teamOpts = members().map(x => `<option value="${x.user_id}" ${x.user_id === uid ? 'selected' : ''}>${x.user_id === me() ? 'My team · ' : ''}${esc(x.team)}</option>`).join('');
  return `<div class="stack">
    ${mineT && fa ? todoCard() : ''}
    <div class="row" style="flex-wrap:nowrap"><select id="rteam" class="grow" aria-label="Choose a team">${teamOpts}</select>
      ${!mineT && (l.phase === 'season' || l.phase === 'fa') ? `<button class="btn cy" data-tradewith="${uid}">Trade</button>` : ''}</div>
    <section class="hero stack" style="gap:12px"><div class="between"><span class="up eyebrow ell">${esc(m.team || '')}${m.name ? ' · ' + esc(m.name) : ''}${fa ? ' · next season' : ''}</span></div>
      <div class="tiles">
        <div class="tile"><b>${fm(l.cap - used)}</b><span>Cap space</span></div>
        <div class="tile"><b>${fm(used - deadNow)}</b><span>Salaries</span></div>
        <div class="tile"><b style="color:${deadNow > 0 ? 'var(--red)' : deadNow < 0 ? 'var(--good)' : 'inherit'}">${deadNow < 0 ? '+' + fm(-deadNow) : fm(deadNow)}</b><span>${deadNow < 0 ? 'Credit' : 'Dead'}</span></div>
        <div class="tile"><b>${rosterView(uid)}/${rosterMax()}</b><span>Roster</span></div></div>
      <div class="capbar"><i class="u" style="width:${Math.max(0, used - Math.max(0, deadNow)) / l.cap * 100}%"></i><i class="d" style="width:${Math.max(0, deadNow) / l.cap * 100}%"></i></div>
      <div class="row" style="gap:6px">${['QB','RB','WR','TE'].map(k => `<span class="chip">${k} ${rows.filter(r => r.p.pos === k).length}</span>`).join('')}<span class="chip">Value ${valTag(rows.reduce((t, r) => t + (r.v || 0), 0))}</span></div></section>
    ${mineT && fa ? `<div class="banner small">Free agency: faded players are expiring and leave when the season starts. Extend them or use your tag${tm ? ' (used)' : ''}. Get down to ${l.roster_size} before the season. ${m.free_cut_used ? 'Free cut used.' : 'You have one free cut (no dead money).'}</div>` : ''}
    <div class="seg" role="tablist" aria-label="Sort">${[['pos','Position'],['sal','Salary'],['val','Value'],['ppg','PPG'],['age','Age']].map(([k, v]) => `<button data-rsort="${k}" class="${S.rsort === k ? 'on' : ''}">${v}</button>`).join('')}</div>
    <section class="card rlist">${body || '<p class="empty">No players yet.</p>'}</section>
    <p class="tiny dim">Tap a player for his profile, game log and contract. Value = what he'd ask today minus what he's paid; green is a bargain.</p>
    ${picks.length ? `<section class="card sec"><h3>Rookie picks</h3><div class="row">${picks.map(r => `<span class="chip on">${pickLabel(r)}</span>`).join('')}</div></section>` : ''}
    ${dead.length ? `<section class="card sec"><h3>Dead money and cap moves</h3>${dead.map(d => `<div class="between small" style="padding:6px 0;border-bottom:1px solid var(--row)"><span class="ell">${esc(d.player_name)}</span><span class="row" style="flex-wrap:nowrap;gap:12px"><span class="num" style="font-size:16px;color:${d.salary < 0 ? 'var(--good)' : 'var(--red)'}">${d.salary < 0 ? '+' + fm(-d.salary) : fm(d.salary)}</span><span class="mute">${plural(d.years_left, 'yr')} left</span></span></div>`).join('')}</section>` : ''}
  </div>`;
}

/* ---------- to-do card: what needs your attention ---------- */
function todoItems() {
  const l = L(); if (!l) return []; const out = [];
  const go = (tab, text, tone = '') => out.push({ tab, text, tone });
  if (l.phase === 'draft') { const on = (S.snap.picks || []).find(k => !k.player_id); if (on && on.user_id === me()) go('draft', 'You’re on the clock in the draft.', 'hot'); }
  if (l.rookie_status === 'draft') { const on = (S.snap.rookie_picks || []).filter(r => r.season === l.season + 1 && r.pick_no && !r.player_id && !r.skipped).sort((a, b) => a.pick_no - b.pick_no)[0]; if (on && on.owner === me()) go('draft', 'You’re on the clock in the rookie draft.', 'hot'); }
  if (l.phase === 'season' && S.wv && S.week === l.week) {
    const lu = (S.wv.lineups || {})[me()];
    if (lu) {
      if (!S.wv.saved) go('lineup', `Set your week ${l.week} lineup. Nothing is saved yet.`, 'hot');
      else { const empty = lu.filter(x => !x || !x.player_id).length; if (empty) go('lineup', `${plural(empty, 'empty spot')} in your lineup.`, 'hot'); }
      lu.forEach(x => { if (!x || !x.player_id || x.locked) return; const p = S.P.get(x.player_id); if (!p) return;
        if (hasSched() && !gameOf(p.nfl_team)) go('lineup', `${p.name} is on bye. Swap him out.`, 'hot');
        else if (['Out', 'Injured Reserve', 'Doubtful', 'Suspended'].includes(p.injury)) go('lineup', `${p.name} is ${p.injury === 'Injured Reserve' ? 'on IR' : p.injury.toLowerCase()}. Swap him out?`, 'hot');
        else if (p.injury === 'Questionable') go('lineup', `${p.name} is questionable.`); });
    }
  }
  const inbox = (S.snap.trades || []).filter(t => t.status === 'pending' && t.receiver === me()).length;
  if (inbox) go('trades', `${plural(inbox, 'trade offer')} waiting for you.`, 'hot');
  if (l.phase === 'fa') {
    const expiring = mine().filter(c => c.years_left === 1 && c.next_years == null).length;
    if (expiring) go('roster', `${plural(expiring, 'contract')} expiring. Extend, tag or let them walk.`);
    const over = rosterView(me()) - l.roster_size; if (over > 0) go('roster', `Cut ${plural(over, 'player')} before the season starts.`, 'hot');
  }
  if (l.cap - capView(me()) < 0) go('roster', 'You are over the cap.', 'hot');
  return out;
}
function todoCard() {
  const items = todoItems();
  if (!items.length) return `<div class="todo ok small"><span>✓</span> You're all set.</div>`;
  return `<section class="todo card"><div class="between"><h3>To do</h3></div>
    ${items.slice(0, 6).map(i => `<button class="todo-i ${i.tone}" data-go="${i.tab}"><span class="dot"></span><span class="grow">${esc(i.text)}</span><span class="dim" aria-hidden="true">›</span></button>`).join('')}</section>`;
}
const _matchupTab = matchupTab;
matchupTab = function () { return S.wv ? todoCard() + '<div style="height:14px"></div>' + _matchupTab() : _matchupTab(); };

/* ---------- players: quick position chips, watchlist, sorting ---------- */
S.psort = S.psort || 'ask';
filterBar = function (showWho) {
  const ws = watchSet().size;
  return `<div class="stack" style="gap:8px"><input id="q" type="search" placeholder="Search players" value="${esc(S.q)}" autocomplete="off" enterkeyhint="search">
    <div class="row qpos" style="gap:6px;flex-wrap:nowrap">${['All','QB','RB','WR','TE'].map(p => `<button class="chip ${S.pos === p ? 'on' : ''}" data-posq="${p}">${p}</button>`).join('')}
      <span class="grow"></span><select id="psort" aria-label="Sort" style="width:auto;min-height:32px;padding:4px 8px">${[['ask','Price'],['ppg','PPG'],['prev','Last yr'],['age','Youngest']].map(([k, v]) => `<option value="${k}" ${S.psort === k ? 'selected' : ''}>${v}</option>`).join('')}</select></div>
    ${showWho ? `<div class="seg"><button data-who="fa" class="${S.who === 'fa' ? 'on' : ''}">Free agents</button><button data-who="all" class="${S.who === 'all' ? 'on' : ''}">Everyone</button><button data-who="watch" class="${S.who === 'watch' ? 'on' : ''}">★ Watch${ws ? ' ' + ws : ''}</button></div>` : ''}</div>`;
};
filtered = function (freeOnly) {
  const own = new Map(contracts().map(c => [c.player_id, c.user_id])); const w = S.who === 'watch' ? watchSet() : null;
  const by = { ask: (x, y) => (y.a || 0) - (x.a || 0) || (y.p.ppg || 0) - (x.p.ppg || 0), ppg: (x, y) => (y.p.ppg || 0) - (x.p.ppg || 0), prev: (x, y) => (y.p.ppg_prev || 0) - (x.p.ppg_prev || 0), age: (x, y) => (x.p.age || 99) - (y.p.age || 99) || (y.a || 0) - (x.a || 0) };
  return [...S.P.values()].filter(p => (w ? w.has(p.id) : (!freeOnly || !own.has(p.id))) && (S.pos === 'All' || p.pos === S.pos) && (!S.q || p.name.toLowerCase().includes(S.q.toLowerCase())))
    .map(p => ({ p, a: askOf(p.id, 3, (S.talks.get(p.id) || {}).mark || 1), own: own.has(p.id) ? mem(own.get(p.id)).team : null }))
    .sort(by[S.psort] || by.ask);
};
// player rows: show this season's PPG under the name, and a profile button
playerRows = function (list, sel, queue) {
  const q = new Set(queue || []); const w = watchSet();
  return list.slice(0, 200).map(({ p, a, own }) => `<div class="row" style="flex-wrap:nowrap;gap:2px">${queue ? `<button class="btn ghost sm" data-q="${p.id}" title="${q.has(p.id) ? 'Remove from queue' : 'Add to queue'}" style="padding:0 6px;color:${q.has(p.id) ? 'var(--gold)' : 'var(--dim)'}">${q.has(p.id) ? '★' : '☆'}</button>` : ''}
    <button class="pl ${sel === p.id ? 'sel' : ''}" data-sel="${p.id}">${logo(p.nfl_team)}
    <span class="grow" style="min-width:0"><span class="nm ell">${w.has(p.id) && !queue ? '<span style="color:var(--gold)">★</span> ' : ''}${esc(p.name)} ${injTag(p)}${rookieTag(p)}</span><span class="sub ell">${posTag(p.pos)} ${esc(teamLabel(p))} · ${p.games ? f1(p.ppg) + ' ppg' : p.ppg_prev ? f1(p.ppg_prev) + ' last yr' : '–'}${p.age ? ' · ' + p.age : ''}${own ? ' · <span style="color:var(--cyan)">' + esc(own) + '</span>' : ''}</span></span>
    <span class="pr">${a == null ? '' : fm(a)}</span></button>
    <button class="btn ghost info" data-card="${p.id}" aria-label="Profile for ${esc(p.name)}">${ICON('<circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8h.01"/>')}</button></div>`).join('') || `<p class="empty">${S.who === 'watch' ? 'No one on your watchlist. Tap ☆ Watch on any player profile.' : 'No players match.'}</p>`;
};

/* ---------- tabs and wiring ---------- */
const _tabsFor = tabsFor;
const ICON = (d) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${d}</svg>`;
const TAB_ICONS = {
  matchup: ICON('<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M12 5v14M7 10v4M16 10h2v4h-2"/>'),
  lineup: ICON('<path d="M9 6h11M9 12h11M9 18h11"/><circle cx="4.5" cy="6" r="1.2"/><circle cx="4.5" cy="12" r="1.2"/><circle cx="4.5" cy="18" r="1.2"/>'),
  draft: ICON('<circle cx="12" cy="13" r="8"/><path d="M12 9v4l2.5 2.5M9.5 2.5h5"/>'),
  roster: ICON('<path d="M8 3l-5 3 2 4 2-1v12h10V9l2 1 2-4-5-3c0 2-1.8 3-4 3S8 5 8 3z"/>'),
  players: ICON('<circle cx="11" cy="11" r="6.5"/><path d="M20 20l-4.2-4.2"/>'),
  trades: ICON('<path d="M4 8h14l-3.5-3.5M20 16H6l3.5 3.5"/>'),
  league: ICON('<path d="M7 4h10v5a5 5 0 0 1-10 0V4zM7 6H4v1a3 3 0 0 0 3 3M17 6h3v1a3 3 0 0 1-3 3M12 14v4M8 20h8"/>'),
};
tabsFor = l => _tabsFor(l).map(t => [t[0], t[0] === 'roster' ? 'My Team' : t[1], TAB_ICONS[t[0]] || t[2]]);

document.addEventListener('click', async e => {
  const t = e.target; let el;
  if ((el = t.closest('[data-closecard]')) || t.id === 'pcard') { e.stopImmediatePropagation(); closeCard(); return; }
  if ((el = t.closest('[data-watch]'))) { e.stopImmediatePropagation(); const on = toggleWatch(el.dataset.watch); refreshCard(); toast(on ? 'Added to your watchlist.' : 'Removed from your watchlist.'); if (S.tab === 'players') render(); return; }
  // actions inside the profile close it first, then the normal handlers run
  if (t.closest('#pcard') && t.closest('[data-release],[data-extend],[data-tradefor]')) { closeCard(); return; }
  if ((el = t.closest('[data-go]'))) { e.stopImmediatePropagation(); closeCard(); S.tab = el.dataset.go; S.pickSlot = null; setHash(); render(); if ((S.tab === 'lineup' || S.tab === 'matchup') && !S.wv) { await loadWeek().catch(() => {}); render(); } window.scrollTo(0, 0); return; }
  if ((el = t.closest('[data-offer]'))) { e.stopImmediatePropagation(); const pid = el.dataset.offer; closeCard(); S.sel = pid; S.amt = null; S.yrs = 3; S.who = 'all'; S.q = ''; S.pos = 'All'; S.tab = 'players'; setHash(); render(); const panel = document.querySelector('.gside > .stack'); if (panel && innerWidth < 900) panel.scrollIntoView({ behavior: 'smooth' }); return; }
  if ((el = t.closest('[data-draftsel]'))) { e.stopImmediatePropagation(); closeCard(); S.sel = el.dataset.draftsel; S.amt = null; S.yrs = 3; S.tab = 'draft'; setHash(); render(); return; }
  if ((el = t.closest('[data-tradewith]'))) { e.stopImmediatePropagation(); S.trade = { to: el.dataset.tradewith, give: [], get: [], note: '' }; S.tab = 'trades'; setHash(); render(); window.scrollTo(0, 0); return; }
  if ((el = t.closest('[data-rsort]'))) { e.stopImmediatePropagation(); S.rsort = el.dataset.rsort; render(); return; }
  if ((el = t.closest('[data-posq]'))) { e.stopImmediatePropagation(); S.pos = el.dataset.posq; render(); return; }
  // tapping a player opens his profile, unless the tap was on a button inside the row
  if ((el = t.closest('[data-card]'))) { const inner = t.closest('button,a,select,input'); if (inner && inner !== el && el.contains(inner)) return; e.stopImmediatePropagation(); openCard(el.dataset.card); return; }
}, true);
document.addEventListener('keydown', e => { if ((e.key === 'Enter' || e.key === ' ') && e.target.matches && e.target.matches('.rrow[data-card]')) { e.preventDefault(); openCard(e.target.dataset.card); } });
document.addEventListener('change', e => {
  if (e.target.id === 'rteam') { e.stopImmediatePropagation(); S.rteam = e.target.value; render(); window.scrollTo(0, 0); }
  if (e.target.id === 'psort') { e.stopImmediatePropagation(); S.psort = e.target.value; render(); }
}, true);
// the profile follows live data: re-draw it after every app render
const _render = render;
render = function (...a) { _render(...a); if (document.getElementById('pcard')) refreshCard(); };

/* ===================== mock leagues: act as any team =====================
   In a mock league the commissioner picks a team in the bar under the top bar,
   and every action runs as that team on the server (mock_call). */
const ASME = new Set(['create_league','join_league','claim_team','vapid_public','save_push_sub','delete_push_sub','create_mock_league','delete_mock_league',
  'advance_phase','start_draft','league_settings','start_rookie_draft','player_card','mock_call']);
const isMock = () => { const l = L(); return !!(l && l.is_mock && l.commissioner === realMe()); };
window.rpcHook = (fn, args) => {
  const acting = S.actAs && S.actLid === S.lid && S.actAs !== realMe();
  if (!acting || ASME.has(fn) || fn.startsWith('commish_') || !isMock()) return rpcRaw(fn, args);
  if (args && args.p_league && args.p_league !== S.lid) return rpcRaw(fn, args);
  return rpcRaw('mock_call', { p_league: S.lid, p_as: S.actAs, p_fn: fn, p_args: args || {} });
};
async function actAs(uid, quiet) {
  if (!uid || uid === me()) return;
  S.actAs = uid === realMe() ? null : uid; S.actLid = S.lid;
  S.rteam = null; S.sel = null; S.trade = null; S.ed = null; S.pickSlot = null; S.amt = null; S.cards = new Map();
  try { await Promise.all([loadTalks(), loadWeek()]); } catch (e) {}
  render(); if (!quiet) toast('Now managing ' + mem(uid).team + '.');
}
function onClock() {
  const l = L(); if (!l) return null;
  if (l.phase === 'draft') { const k = (S.snap.picks || []).find(x => !x.player_id); return k ? k.user_id : null; }
  if (l.rookie_status === 'draft') { const r = (S.snap.rookie_picks || []).filter(x => x.season === l.season + 1 && x.pick_no && !x.player_id && !x.skipped).sort((a, b) => a.pick_no - b.pick_no)[0]; return r ? r.owner : null; }
  return null;
}
S.follow = true;
function mockBar() {
  const l = L(); const ms = members(); const cur = me(); const idx = ms.findIndex(m => m.user_id === cur);
  const clock = onClock();
  return `<div class="mockbar"><span class="mockchip chip">Mock</span>
    <button class="btn ghost sm" data-actstep="-1" aria-label="Previous team">‹</button>
    <select id="actas" aria-label="Team you are managing">${ms.map(m => `<option value="${m.user_id}" ${m.user_id === cur ? 'selected' : ''}>${m.user_id === realMe() ? '★ ' : ''}${esc(m.team)}${m.user_id === clock ? ' · on the clock' : ''}</option>`).join('')}</select>
    <button class="btn ghost sm" data-actstep="1" aria-label="Next team">›</button>
    <button class="btn ghost sm" data-mockdel title="Delete this mock league" aria-label="Delete this mock league">🗑</button>
    ${clock ? `<label class="small follow" style="flex-basis:100%"><input type="checkbox" id="follow" ${S.follow ? 'checked' : ''}> Follow the draft clock</label>` : ''}
</div>`;
}
// keep the right team when following the draft clock
const _loadSnap = loadSnap;
loadSnap = async function (...a) {
  const r = await _loadSnap(...a);
  if (isMock() && S.follow) { const c = onClock(); if (c && c !== me()) { S.actAs = c === realMe() ? null : c; S.actLid = S.lid; S.sel = null; S.amt = null; } }
  return r;
};
document.addEventListener('change', async e => {
  if (e.target.id === 'actas') { e.stopImmediatePropagation(); S.follow = false; await actAs(e.target.value); }
  if (e.target.id === 'follow') { e.stopImmediatePropagation(); S.follow = e.target.checked; if (S.follow) { const c = onClock(); if (c) await actAs(c, true); } render(); }
}, true);
document.addEventListener('click', async e => {
  const st = e.target.closest('[data-actstep]');
  if (st) { e.stopImmediatePropagation(); const ms = members(); const i = ms.findIndex(m => m.user_id === me()); S.follow = false; await actAs(ms[(i + Number(st.dataset.actstep) + ms.length) % ms.length].user_id); return; }
  if (e.target.closest('[data-mockdel]')) { e.stopImmediatePropagation();
    if (await ask('Delete ' + L().name + '?', 'This mock league and its bot teams are removed for good.', 'Delete', true))
      await act(async () => { await rpcRaw('delete_mock_league', { p_league: S.lid }); S.actAs = null; S.lid = null; location.hash = ''; await loadLeagues(); goHome(); }, 'Mock league deleted.');
    return; }
}, true);
document.addEventListener('submit', async e => {
  if (e.target.id !== 'mockForm') return; e.preventDefault(); e.stopImmediatePropagation();
  const fd = Object.fromEntries(new FormData(e.target));
  await act(async () => { const l = await rpcRaw('create_mock_league', { p_name: fd.name, p_teams: Number(fd.teams), p_autodraft: fd.mode === 'auto', p_my_team: fd.team || 'Mock Squad' }); await loadLeagues(); location.hash = `#/l/${l.id}/${fd.mode === 'auto' ? 'draft' : 'league'}`; },
    fd.mode === 'auto' ? 'Mock league made. Every team is on auto-draft; picks fly in about a minute at a time.' : 'Mock league made. Start the draft from the League tab, and you pick for every team.');
}, true);
function mockForm() {
  return `<section class="card stack"><h2>Make a mock league</h2><p class="small mute">A practice league filled with bot teams. You can manage every team: draft, sign, trade, set lineups. Nothing touches your real leagues.</p>
    <form id="mockForm" class="stack"><input name="name" maxlength="40" placeholder="Mock league name" value="Mock League">
      <div class="grid g2"><label class="small mute stack" style="gap:4px">Teams<select name="teams">${[8,10,12,14,16].map(n => `<option ${n === 12 ? 'selected' : ''}>${n}</option>`).join('')}</select></label>
      <label class="small mute stack" style="gap:4px">Your team<input name="team" maxlength="40" placeholder="Mock Squad"></label></div>
      <div class="seg"><label class="radio"><input type="radio" name="mode" value="manual" checked> I'll draft for everyone</label><label class="radio"><input type="radio" name="mode" value="auto"> Auto-draft now</label></div>
      <button class="btn go">Make mock league</button></form></section>`;
}
const _homeView = homeView;
homeView = function () { const h = _homeView(); return S.leagues ? h.replace('<div class="grid g2">', mockForm() + '<div class="grid g2">') : h; };
const _render2 = render;
render = function (...a) {
  _render2(...a);
  document.querySelectorAll('.mockbar').forEach(x => x.remove());
  if (S.lid && S.snap && isMock()) { const top = document.querySelector('.top'); if (top) { top.insertAdjacentHTML('afterend', mockBar()); document.documentElement.style.setProperty('--toph', top.offsetHeight + 'px'); } }
};

/* ---------- get new versions onto phones without a manual refresh ---------- */
const APP_VERSION = (document.querySelector('meta[name=app-version]') || {}).content || '0';
async function checkVersion() {
  try {
    const v = (await (await fetch('version.json?t=' + Date.now(), { cache: 'no-store' })).json()).v;
    if (!v || String(v) === APP_VERSION) return;
    const busy = document.querySelector('.modal,#pcard') || (document.activeElement && /INPUT|SELECT|TEXTAREA/.test(document.activeElement.tagName));
    if (!busy) location.reload();
    else if (!document.querySelector('.updbar')) document.body.insertAdjacentHTML('beforeend', '<button class="updbar" onclick="location.reload()">New version ready · tap to update</button>');
  } catch (e) {}
}
document.addEventListener('visibilitychange', () => { if (!document.hidden) checkVersion(); });
setInterval(checkVersion, 5 * 60 * 1000); setTimeout(checkVersion, 4000);

// boot() runs at the end of social.js
window.addEventListener('hashchange', () => closeCard());
