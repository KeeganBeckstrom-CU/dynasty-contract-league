/* ===================== v3 features ===================== */
const INJ = { Questionable: ['Q', 'var(--gold)'], Doubtful: ['D', '#ff9d5c'], Out: ['O', 'var(--red)'], 'Injured Reserve': ['IR', 'var(--red)'], Suspended: ['SUS', 'var(--red)'] };
const injTag = p => p && INJ[p.injury] ? `<span class="inj" style="color:${INJ[p.injury][1]};border-color:${INJ[p.injury][1]}" title="${esc(p.injury)}">${INJ[p.injury][0]}</span>` : '';
const rookieTag = p => p && p.experience === 0 ? '<span class="inj" style="color:var(--cyan);border-color:var(--cyan)" title="Rookie">R</span>' : '';
const teamLabel = p => p.nfl_team === 'FA' ? 'Free agent' : p.nfl_team;
const isFA = () => L() && L().phase === 'fa';
const capView = uid => { const m = members().find(x => x.user_id === uid) || {}; return isFA() ? m.cap_next || 0 : m.cap_used || 0; };
const rosterView = uid => { const m = members().find(x => x.user_id === uid) || {}; return isFA() ? m.roster_next || 0 : m.roster || 0; };
const rosterMax = () => L().roster_size + (isFA() ? L().rookie_rounds : 0);
// what a contract is worth today: his current ask for the years left, minus what he is paid
function surplus(c) {
  const sal = c.next_years ? c.next_salary : c.salary; const yrs = Math.min(5, Math.max(1, c.next_years || c.years_left));
  const a = askOf(c.player_id, yrs); return a == null ? null : a - sal;
}
const valTag = v => v == null ? '' : `<span class="num" style="font-size:15px;color:${v > 0 ? 'var(--good)' : v < 0 ? 'var(--red)' : 'var(--mute)'}">${v > 0 ? '+' : v < 0 ? '−' : ''}${fm(Math.abs(v))}</span>`;
const pickLabel = r => `${r.season} R${r.round}${r.pick_no ? ' · #' + r.pick_no : ''}${r.original !== r.owner ? ' (' + esc(mem(r.original).team) + ')' : ''}`;
const myPicks = () => ((S.snap && S.snap.rookie_picks) || []).filter(r => r.owner === me() && !r.player_id && !r.skipped);

function tabsFor(l) {
  const all = [['matchup','Matchup','◉'],['lineup','Lineup','☰'],['draft','Draft','⏱'],['roster','Roster','▤'],['players','Players','⌕'],['trades','Trades','⇄'],['league','League','★']];
  const on = { setup: ['league','players'], draft: ['draft','roster','players','league'], season: ['matchup','lineup','roster','players','trades','league'],
    fa: ['roster','players','trades', ...(l.rookie_status ? ['draft'] : []), 'league'] }[l.phase];
  return all.filter(t => on.includes(t[0]));
}

/* ---------- roster ---------- */
function rosterTab() {
  const l = L(); const uid = me(); const fa = isFA(); const used = capView(uid); const dead = deadOf(uid);
  const deadNow = dead.filter(d => !fa || d.years_left > 1).reduce((t, d) => t + d.salary, 0);
  const rows = mine().map(c => ({ c, p: S.P.get(c.player_id) || {} })).sort((a, b) => 'QBRBWRTE'.indexOf(a.p.pos) - 'QBRBWRTE'.indexOf(b.p.pos) || b.c.salary - a.c.salary);
  const m = members().find(x => x.user_id === uid) || {};
  const tr = rows.map(({ c, p }) => {
    const exp = c.years_left === 1 && c.next_years == null;
    const leaving = fa && exp;
    return `<tr style="${leaving ? 'opacity:.55' : ''}"><td><div class="row" style="flex-wrap:nowrap">${logo(p.nfl_team, 'sm')}<div><b>${esc(p.name)}</b> ${injTag(p)}${rookieTag(p)}<div class="small mute">${posTag(p.pos)} ${esc(teamLabel(p))} · age ${p.age ?? '–'}</div></div></div></td>
      <td class="r num" style="font-size:19px">${fm(c.next_years ? c.next_salary : c.salary)}</td>
      <td class="r">${c.next_years ? `<span style="color:var(--good)">${plural(c.next_years, 'yr')}</span><div class="tiny mute">${c.acquired === 'rookie' ? 'Rookie deal' : c.next_tag ? 'Tagged' : c.acquired === 'fa' && c.salary === 0 ? 'Signed' : 'Extended'} · starts next season</div>` : plural(c.years_left, 'yr')}${leaving ? '<div class="tiny" style="color:var(--gold)">Expiring</div>' : ''}</td>
      <td class="r">${valTag(surplus(c))}</td>
      <td class="r"><div class="row" style="justify-content:flex-end;flex-wrap:nowrap">
        ${fa && exp ? `<button class="btn cy sm" data-extend="${c.player_id}">Extend</button>${m.tag_used ? '' : `<button class="btn sm" data-tag="${c.player_id}">Tag</button>`}` : ''}
        ${l.phase !== 'draft' ? `<button class="btn ghost sm" data-release="${c.player_id}">Release</button>` : ''}</div></td></tr>`; }).join('');
  const counts = ['QB','RB','WR','TE'].map(k => `<span class="chip">${k} ${rows.filter(r => r.p.pos === k).length}</span>`).join('');
  const picks = myPicks();
  return `<div class="stack">
    <section class="hero stack"><div class="between"><span class="up eyebrow">${esc(mem(uid).team)}${fa ? ' · next season' : ''}</span><span class="row">${counts}</span></div>
      <div class="row" style="gap:28px"><div class="stat"><b>${fm(l.cap - used)}</b><span>Cap space</span></div><div class="stat"><b>${fm(used - deadNow)}</b><span>Contracts</span></div>
        <div class="stat"><b style="color:${deadNow > 0 ? 'var(--red)' : deadNow < 0 ? 'var(--good)' : 'inherit'}">${deadNow < 0 ? '+' + fm(-deadNow) : fm(deadNow)}</b><span>${deadNow < 0 ? 'Cap credit' : 'Dead money'}</span></div>
        <div class="stat"><b>${rosterView(uid)}/${rosterMax()}</b><span>Roster</span></div></div>
      <div class="capbar"><i class="u" style="width:${Math.max(0, used - Math.max(0, deadNow)) / l.cap * 100}%"></i><i class="d" style="width:${Math.max(0, deadNow) / l.cap * 100}%"></i></div></section>
    ${fa ? `<div class="banner small">Free agency. Everything here is next season: expiring deals (faded) come off when the season starts. Extend them or use your franchise tag${m.tag_used ? ' (used)' : ''}. Rosters can hold ${rosterMax()} until then, but you must be at ${l.roster_size} or fewer to start the season. ${m.free_cut_used ? 'Free cut used.' : 'You have one free cut (no dead money).'}</div>` : ''}
    <section class="card"><div class="tw"><table class="t"><thead><tr><th>Player</th><th class="r">Salary</th><th class="r">Years</th><th class="r" title="His current ask minus his salary">Value</th><th></th></tr></thead><tbody>${tr || '<tr><td colspan="5" class="empty">No players yet.</td></tr>'}</tbody></table></div>
      <p class="tiny dim" style="margin-top:8px">Value = what he would ask for today minus what you pay him. Green is a bargain.</p></section>
    ${picks.length ? `<section class="card sec"><h3>Your rookie picks</h3><div class="row">${picks.map(r => `<span class="chip on">${pickLabel(r)}</span>`).join('')}</div></section>` : ''}
    ${dead.length ? `<section class="card sec"><h3>Dead money and cap moves</h3><table class="t"><tbody>${dead.map(d => `<tr><td>${esc(d.player_name)}</td><td class="r num" style="color:${d.salary < 0 ? 'var(--good)' : 'var(--red)'}">${d.salary < 0 ? '+' + fm(-d.salary) : fm(d.salary)}</td><td class="r">${plural(d.years_left, 'yr')} left</td></tr>`).join('')}</tbody></table></section>` : ''}
  </div>`;
}

function playerRows(list, sel, queue) {
  const q = new Set(queue || []);
  return list.slice(0, 200).map(({ p, a, own }) => `<div class="row" style="flex-wrap:nowrap;gap:4px">${queue ? `<button class="btn ghost sm" data-q="${p.id}" title="${q.has(p.id) ? 'Remove from queue' : 'Add to queue'}" style="padding:0 8px;color:${q.has(p.id) ? 'var(--gold)' : 'var(--dim)'}">${q.has(p.id) ? '★' : '☆'}</button>` : ''}
    <button class="pl ${sel === p.id ? 'sel' : ''}" data-sel="${p.id}">${logo(p.nfl_team)}
    <span class="grow"><span class="nm">${esc(p.name)} ${injTag(p)}${rookieTag(p)}</span><span class="sub">${posTag(p.pos)} ${esc(teamLabel(p))} · ${p.age ?? '–'} yrs${own ? ' · <span style="color:var(--cyan)">' + esc(own) + '</span>' : ''}</span></span>
    <span class="pr">${a == null ? '' : fm(a)}</span></button></div>`).join('') || '<p class="empty">No players match.</p>';
}

/* ---------- draft: startup draft, rookie draft, queue ---------- */
function queueCard(eligible) {
  const qd = (S.snap.queue || []).filter(id => eligible(id));
  return `<section class="card sec"><div class="between"><h3>Your queue</h3><span class="tiny mute">Auto-pick takes the first one it can</span></div>
    ${qd.map((id, i) => { const p = S.P.get(id) || {}; return `<div class="between small"><span>${i + 1}. ${posTag(p.pos)} ${esc(p.name)}</span><span class="row" style="flex-wrap:nowrap"><button class="btn ghost sm" data-qmove="${id}:-1" ${i ? '' : 'disabled'}>↑</button><button class="btn ghost sm" data-qmove="${id}:1" ${i < qd.length - 1 ? '' : 'disabled'}>↓</button><button class="btn ghost sm" data-q="${id}">✕</button></span></div>`; }).join('') || '<p class="small mute">Tap ☆ next to a player to queue him.</p>'}</section>`;
}
function draftTab() { return L().phase === 'draft' ? baseDraftTab() : rookieDraftTab(); }
function rookieDraftTab() {
  const l = L(); const rp = (S.snap.rookie_picks || []).filter(r => r.season === l.season + 1 && r.pick_no).sort((a, b) => a.pick_no - b.pick_no);
  const total = rp.length; const on = l.rookie_status === 'draft' ? rp.find(r => !r.player_id && !r.skipped) : null; const mineOn = on && on.owner === me();
  const sal = k => Math.max(l.min_salary, Math.round(l.cap * (25 - 24 * (k - 1) / Math.max(1, total - 1)) / 1000));
  const board = rp.map(r => { const p = r.player_id && S.P.get(r.player_id);
    return `<div class="pickc ${r.owner === me() ? 'me' : ''} ${!r.player_id && !r.skipped ? 'next' : ''} ${p ? 'tap' : ''}" ${p ? `data-card="${p.id}"` : ''}><span class="tiny mute">R${r.round} · #${r.pick_no} · ${fm(sal(r.pick_no))} × ${r.round === 1 ? 4 : 3}</span><b style="font-size:13.5px">${p ? esc(p.name) : r.skipped ? '<span class="dim">Skipped</span>' : esc(mem(r.owner).team)}</b>${p ? `<span class="small">${posTag(p.pos)} ${esc(mem(r.owner).team)}</span>` : ''}</div>`; }).join('');
  const pool = [...S.P.values()].filter(p => p.experience === 0 && !owner(p.id) && (S.pos === 'All' || p.pos === S.pos) && (!S.q || p.name.toLowerCase().includes(S.q.toLowerCase())))
    .map(p => ({ p, a: null })).sort((a, b) => (S.A.get(b.p.id) || {}).b3 - (S.A.get(a.p.id) || {}).b3 || (b.p.ppg || 0) - (a.p.ppg || 0));
  const myAuto = (members().find(m => m.user_id === me()) || {}).autodraft;
  const p = S.sel && S.P.get(S.sel);
  const form = mineOn ? (p && p.experience === 0 && !owner(p.id) ? `<section class="card hl stack"><div class="row">${logo(p.nfl_team, 'lg')}<div class="grow"><h2>${esc(p.name)}</h2><span class="small mute">${posTag(p.pos)} ${esc(teamLabel(p))} · age ${p.age ?? '–'}</span></div></div>
      <p>Rookie deal for pick #${on.pick_no}: <b class="num" style="font-size:20px">${fm(sal(on.pick_no))} × ${on.round === 1 ? 4 : 3} years</b>, starting next season.</p>
      <button class="btn go" data-act="rookiePick" ${S.busy ? 'disabled' : ''}>Draft ${esc(p.name)}</button></section>` : '<section class="card hl"><p><b>You’re on the clock.</b> Pick a rookie from the list.</p></section>') : '';
  return `<div class="stack">
    <section class="hero"><div class="between" style="flex-wrap:wrap;gap:14px"><div class="clock"><div><span class="up eyebrow">${l.season + 1} rookie draft${on ? ` · Round ${on.round} · Pick ${on.pick_no} of ${total}` : l.rookie_status === 'done' ? ' · complete' : ''}</span>
      <h2 style="margin-top:4px">${on ? esc(mem(on.owner).team) + (mineOn ? ' (you)' : '') : 'All picks made'}</h2></div>${on && l.pick_deadline ? '<span class="t num" id="clock">--:--</span>' : ''}</div>
      <div class="row"><div class="stat"><b>${fm(l.cap - capView(me()))}</b><span>Next-season cap</span></div><div class="stat"><b>${rosterView(me())}/${rosterMax()}</b><span>Roster</span></div>
      <button class="btn ${myAuto ? 'cy' : ''} sm" data-act="auto">${myAuto ? 'Auto-pick on' : 'Auto-pick off'}</button></div></div></section>
    <div class="board">${board}</div>
    <div class="grid gside"><section class="card sec">${filterBar(false)}<div class="list">${playerRows(pool, S.sel, S.snap.queue || [])}</div>
      <p class="tiny dim">Rookies are first-year NFL players nobody in the league has signed. Slot salaries run from ${fm(l.cap * .025)} at pick 1 down to ${fm(l.min_salary)}. First-rounders get 4 years, everyone else 3. A team with no cap or roster room has its pick skipped.</p></section>
      <div class="stack">${form}${queueCard(id => { const x = S.P.get(id); return x && x.experience === 0 && !owner(id); })}</div></div></div>`;
}
// the clock also runs during the rookie draft
function tickClock() {
  clearInterval(clockTimer);
  const l = L(); if (!l || !l.pick_deadline || !(l.phase === 'draft' || l.rookie_status === 'draft')) return;
  const run = () => {
    const el = $('#clock'); if (!el) return;
    const ms = new Date(l.pick_deadline) - nowS(); const s = Math.max(0, Math.ceil(ms / 1000));
    const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), ss = s % 60;
    el.textContent = h ? `${h}:${String(m).padStart(2, '0')}:${String(ss).padStart(2, '0')}` : `${m}:${String(ss).padStart(2, '0')}`;
    el.classList.toggle('hot', s <= 15);
    if (ms <= 0 && S.expiring !== l.pick_deadline) { S.expiring = l.pick_deadline; rpc('draft_expire', { p_league: S.lid }).then(() => loadSnap()).then(render).catch(() => {}); }
  };
  run(); clockTimer = setInterval(run, 500);
}

/* ---------- trades: players, picks and cap space ---------- */
function tradesTab() {
  const l = L(); const ts = S.snap.trades || []; const T = S.trade; const isC = l.commissioner === me();
  const rpick = id => ((S.snap.rookie_picks || []).find(r => r.id === id));
  const names = (arr, picks, cap) => [
    ...arr.map(id => { const p = S.P.get(id) || {}; const c = owner(id); return `<div class="small tap" data-card="${id}">${posTag(p.pos)} ${esc(p.name)} <span class="mute">${c ? fm(c.next_years ? c.next_salary : c.salary) + ' × ' + (c.next_years || c.years_left) : ''}</span></div>`; }),
    ...(picks || []).map(id => { const r = rpick(id); return `<div class="small">🎟 ${r ? pickLabel(r) : 'Rookie pick'}</div>`; }),
    ...(cap ? [`<div class="small"><span class="pos" style="color:var(--good);background:color-mix(in srgb,var(--good) 14%,transparent)">CAP</span> ${fm(cap)} of cap space</div>`] : [])].join('') || '<div class="small mute">Nothing</div>';
  const card = t => { const out = t.proposer === me(); const involved = out || t.receiver === me();
    return `<div class="card flat stack"><div class="between"><b>${involved ? (out ? 'You → ' + esc(mem(t.receiver).team) : esc(mem(t.proposer).team) + ' → you') : esc(mem(t.proposer).team) + ' ⇄ ' + esc(mem(t.receiver).team)}</b><span class="chip ${t.status === 'accepted' ? 'on' : ''}">${t.status}</span></div>
      <div class="grid g2" style="gap:10px"><div><span class="up mute">${esc(mem(t.proposer).team)} gives</span>${names(t.give_players, t.give_picks, t.give_cap)}</div><div><span class="up mute">${esc(mem(t.receiver).team)} gives</span>${names(t.get_players, t.get_picks, t.get_cap)}</div></div>
      ${t.note ? `<p class="small mute">“${esc(t.note)}”</p>` : ''}
      <div class="row">${t.status === 'pending' ? (out ? `<button class="btn ghost sm" data-cancel="${t.id}">Cancel offer</button>` : t.receiver === me() ? `<button class="btn go sm" data-accept="${t.id}">Accept</button><button class="btn bad sm" data-reject="${t.id}">Decline</button>` : '') : ''}
      ${isC && t.status === 'pending' ? `<button class="btn bad sm" data-veto="${t.id}">Veto</button>` : ''}${isC && t.status === 'accepted' ? `<button class="btn ghost sm" data-reverse="${t.id}">Reverse trade</button>` : ''}</div></div>`; };
  const pending = ts.filter(t => t.status === 'pending'); const done = ts.filter(t => t.status !== 'pending').slice(0, 12);
  let builder = '';
  if (T) {
    T.gp = T.gp || []; T.tp = T.tp || []; T.gc = T.gc || 0; T.tc = T.tc || 0;
    const other = members().filter(m => m.user_id !== me());
    const sal = c => c.next_years ? c.next_salary : c.salary;
    const sideList = (uid, set, key) => contracts().filter(c => c.user_id === uid).map(c => ({ c, p: S.P.get(c.player_id) || {} }))
      .sort((a, b) => sal(b.c) - sal(a.c)).map(({ c, p }) => `<label class="check"><input type="checkbox" data-tpick="${key}" value="${c.player_id}" ${set.includes(c.player_id) ? 'checked' : ''}>
        <span class="grow">${posTag(p.pos)} ${esc(p.name)} ${injTag(p)}</span>${valTag(surplus(c))}<span class="num" style="font-size:16px;min-width:74px;text-align:right">${fm(sal(c))} × ${c.next_years || c.years_left}</span></label>`).join('');
    const pickList = (uid, set, key) => ((S.snap.rookie_picks || []).filter(r => r.owner === uid && !r.player_id && !r.skipped)).map(r => `<label class="check"><input type="checkbox" data-tpick="${key}" value="${r.id}" ${set.includes(r.id) ? 'checked' : ''}><span class="grow">🎟 ${pickLabel(r)}</span></label>`).join('');
    const sum = ids => ids.reduce((t, id) => { const c = owner(id); return t + (c ? (isFA() ? (c.next_years ? c.next_salary : c.years_left > 1 ? c.salary : 0) : c.salary) : 0); }, 0);
    const myAfter = l.cap - capView(me()) + sum(T.give) - sum(T.get) - T.gc + T.tc;
    const thAfter = T.to ? l.cap - capView(T.to) + sum(T.get) - sum(T.give) + T.gc - T.tc : null;
    const any = T.give.length || T.get.length || T.gp.length || T.tp.length || T.gc || T.tc;
    builder = `<section class="card hl stack"><div class="between"><h2>New trade</h2><button class="btn ghost sm" data-act="closeTrade">Close</button></div>
      <label class="f"><span>Trade with</span><select id="tto"><option value="">Pick a team</option>${other.map(m => `<option value="${m.user_id}" ${T.to === m.user_id ? 'selected' : ''}>${esc(m.team)}</option>`).join('')}</select></label>
      ${T.to ? `<div class="grid g2"><div class="sec"><h3>You give</h3><div class="list" style="max-height:340px">${sideList(me(), T.give, 'give')}${pickList(me(), T.gp, 'gp')}</div>
          <label class="f"><span>Cap space you send (millions)</span><div class="money"><input id="tgc" type="number" step="0.1" min="0" value="${toM(T.gc)}"></div></label></div>
        <div class="sec"><h3>You get</h3><div class="list" style="max-height:340px">${sideList(T.to, T.get, 'get')}${pickList(T.to, T.tp, 'tp')}</div>
          <label class="f"><span>Cap space they send (millions)</span><div class="money"><input id="ttc" type="number" step="0.1" min="0" value="${toM(T.tc)}"></div></label></div></div>
      <div class="row" style="gap:22px"><div class="stat"><b style="color:${myAfter < 0 ? 'var(--red)' : 'inherit'}">${fm(myAfter)}</b><span>Your space after</span></div><div class="stat"><b style="color:${thAfter < 0 ? 'var(--red)' : 'inherit'}">${fm(thAfter)}</b><span>Their space after</span></div></div>
      <p class="tiny dim">Cap space moves for ${isFA() ? 'next season' : 'this season'} only: a charge on the team that sends it and a credit for the team that gets it.</p>
      <input id="tnote" maxlength="280" placeholder="Add a note (optional)" value="${esc(T.note || '')}">
      <button class="btn go" data-act="sendTrade" ${any && myAfter >= 0 && thAfter >= 0 && !S.busy ? '' : 'disabled'}>Send offer</button>` : ''}</section>`;
  }
  return `<div class="stack">${builder || '<div class="between"><h2>Trades</h2><button class="btn go" data-act="newTrade">Propose a trade</button></div>'}
    <section class="sec"><h3>Open offers</h3>${pending.map(card).join('') || '<p class="mute small">No open offers.</p>'}</section>
    ${done.length ? `<section class="sec"><h3>Recent</h3>${done.map(card).join('')}</section>` : ''}
    <p class="tiny dim">Contracts move with the player. Both teams must stay under the cap and the roster limit. Rookie picks and cap space can be traded too.</p></div>`;
}

/* ---------- league hub: overview, feed, history, commissioner ---------- */
function leagueTab() {
  const l = L(); const isC = l.commissioner === me();
  const segs = [['home','Overview'],['power','Power'],['awards','Awards'],['bracket','Playoffs'],['feed','Activity'],['history','History'],['lab','Formula Lab'],['neg','Negotiation Room'], ...(isC ? [['commish','Commish']] : [])];
  S.lseg = segs.some(s => s[0] === S.lseg) ? S.lseg : 'home';
  const body = { home: leagueHome, power: () => powerView(), awards: () => awardsView(), bracket: () => bracketView(), feed: feedView, history: historyView, commish: commishView, lab: () => toolFrame('lab/', 'Contract Formula Lab'), neg: () => toolFrame('negotiation/', 'Negotiation Room') }[S.lseg]();
  return `<div class="stack">
    <section class="hero"><div class="between" style="flex-wrap:wrap;gap:16px"><div class="stack" style="gap:6px"><span class="up eyebrow">${PHASE[l.phase]} · ${l.season}${l.rookie_status === 'draft' ? ' · rookie draft' : ''}</span><h1>${esc(l.name)}</h1>
      <span class="small mute">${l.team_count} teams · ${fm(l.cap)} cap · ${l.roster_size}-man rosters · TE premium</span></div>
      <div style="text-align:right"><span class="up mute">Join code</span><div class="code">${esc(l.join_code)}</div><button class="btn sm" data-act="copyInvite">Copy invite</button></div></div></section>
    ${l.champion ? `<div class="banner row"><span style="font-size:26px">🏆</span><div><b>${esc(mem(l.champion).team)}</b> won the ${l.season} title.</div></div>` : ''}
    <div class="seg">${segs.map(([k, v]) => `<button data-lseg="${k}" class="${S.lseg === k ? 'on' : ''}">${v}</button>`).join('')}</div>${body}</div>`;
}
function toolFrame(src, t) {
  return `<section class="card sec" style="padding:0;overflow:hidden"><div class="between" style="padding:10px 14px"><h3 style="margin:0">${t}</h3><a class="btn sm" href="${src}" target="_blank" rel="noopener">Open full screen</a></div><iframe src="${src}" title="${t}" style="display:block;width:100%;height:calc(100vh - 230px);min-height:560px;border:0"></iframe></section>`;
}
function leagueHome() {
  const l = L(); const ms = members(); const st = S.snap.standings || [];
  const stand = st.length && l.phase !== 'setup' && l.phase !== 'draft' ? `<section class="card sec"><h3>Standings</h3><div class="tw"><table class="t"><thead><tr><th>#</th><th>Team</th><th class="r">W-L-T</th><th class="r">PF</th><th class="r">PA</th></tr></thead><tbody>
    ${st.map((s, i) => `<tr class="${s.user_id === me() ? 'me' : ''}"><td class="num">${i + 1}</td><td><b>${esc(mem(s.user_id).team)}</b>${i < 4 && l.reg_end <= 15 ? ' <span class="tiny" style="color:var(--volt)">●</span>' : ''}</td><td class="r num">${s.w}-${s.l}${s.t ? '-' + s.t : ''}</td><td class="r num">${f1(s.pf)}</td><td class="r num">${f1(s.pa)}</td></tr>`).join('')}</tbody></table></div>
    <p class="tiny dim">${l.reg_end <= 15 ? `Regular season weeks ${l.start_week}–${l.reg_end}. Top 4 make the playoffs: semis week ${l.reg_end + 1}, title game week ${l.reg_end + 2}.` : `Regular season weeks ${l.start_week}–${l.reg_end}. Best record wins the title.`}</p></section>` : '';
  const teams = ms.map(m => { const open = S.teamOpen === m.user_id; const cs = contracts().filter(c => c.user_id === m.user_id).map(c => ({ c, p: S.P.get(c.player_id) || {} })).sort((a, b) => b.c.salary - a.c.salary);
    const tv = cs.reduce((t, { c }) => t + (surplus(c) || 0), 0);
    return `<div class="card flat"><button class="between pl" data-team="${m.user_id}" style="padding:4px 0"><span><b>${esc(m.team)}</b> <span class="small mute">${esc(m.name)}${m.user_id === l.commissioner ? ' · commissioner' : ''}</span></span><span class="small mute">${rosterView(m.user_id)}/${rosterMax()} · ${fm(l.cap - capView(m.user_id))} left · value ${valTag(tv)}</span></button>
      ${open ? `<div class="stack" style="gap:4px;margin-top:8px">${cs.map(({ c, p }) => `<div class="between small tap" data-card="${p.id}"><span class="ell">${posTag(p.pos)} ${esc(p.name)} ${injTag(p)}</span><span class="row" style="flex-wrap:nowrap;gap:12px">${valTag(surplus(c))}<span class="num" style="font-size:16px">${fm(c.next_years ? c.next_salary : c.salary)} × ${c.next_years || c.years_left}</span></span></div>`).join('') || '<p class="small mute">No players.</p>'}</div>` : ''}</div>`; }).join('');
  return `<div class="grid g2"><div class="stack">${stand}<section class="sec"><div class="between"><h3>Teams</h3><button class="btn ghost sm" data-act="rename">Rename my team</button></div>${teams}</section></div>
    <div class="stack">${alertsCard()}<section class="card sec"><h3>Rules</h3><ul class="small mute" style="margin:0;padding-left:18px;display:flex;flex-direction:column;gap:6px">
      <li>${fm(l.cap)} hard cap and ${l.roster_size} roster spots (${l.roster_size + l.rookie_rounds} in the offseason).</li>
      <li>Snake draft: you offer each pick a contract on the spot, at or above his ask.</li>
      <li>Free agents: 5 offers per player during the season, 3 in free agency. Lowball him and his price climbs 5–20%. Lowball twice and he walks.</li>
      <li>Free agency: extend players in their last year, use one franchise tag, and get one free cut. Deals signed then start next season.</li>
      <li>Rookie draft each offseason, ${l.rookie_rounds} rounds, worst record first. Slot salaries ${fm(l.cap * .025)} down to ${fm(l.min_salary)}; first-rounders 4 years, others 3.</li>
      <li>Releasing a player leaves ${l.cut_pct}% of his salary as dead money for the rest of his deal.</li>
      <li>Trades can include players, rookie picks and cap space.</li>
      <li>Lineup: QB, 2 RB, 2 WR, TE, 2 FLEX, SUPERFLEX. Set it every week; empty spots score 0. Players lock at kickoff. Prices and injuries refresh every morning.</li></ul></section></div></div>`;
}

/* activity feed */
function eventLine(e) {
  const who = e.actor ? `<b>${esc(mem(e.actor).team)}</b>` : ''; const p = e.player_id && S.P.get(e.player_id); const pn = p ? `<b>${esc(p.name)}</b>` : 'a player';
  const d = e.data || {};
  switch (e.kind) {
    case 'sign': return d.how === 'draft' ? `${who} drafted ${pn}: ${fm(d.salary)} × ${d.years}` : d.how === 'rookie' ? `${who} drafted rookie ${pn}: ${fm(d.salary)} × ${d.years}` : `${who} signed ${pn}: ${fm(d.salary)} × ${d.years}`;
    case 'extend': return `${who} extended ${pn}: ${fm(d.salary)} × ${d.years}`;
    case 'tag': return `${who} put the franchise tag on ${pn} (${fm(d.salary)})`;
    case 'release': return `${who} released ${pn}${d.free ? ' with their free cut' : d.dead ? ` (${fm(d.dead)} dead money × ${d.years})` : ''}`;
    case 'lowball': return `${who} gave ${pn}'s agent a ${String(d.tier || 'low').toLowerCase()} offer. His ask is up ${Math.round((d.pct || 0) * 100)}%.`;
    case 'walk': return `${pn} walked away from ${who}.`;
    case 'trade': { const t = (S.snap.trades || []).find(x => x.id === d.trade);
      const side = (pl, pk, cap) => [...pl.map(id => esc((S.P.get(id) || {}).name || 'a player')), ...pk.map(id => { const r = (S.snap.rookie_picks || []).find(x => x.id === id); return r ? r.season + ' R' + r.round + ' pick' : 'a rookie pick'; }), ...(cap ? [fm(cap) + ' of cap'] : [])].join(', ') || 'nothing';
      return t ? `${who} sent ${side(t.give_players, t.give_picks || [], t.give_cap)} to <b>${esc(mem(e.other).team)}</b> for ${side(t.get_players, t.get_picks || [], t.get_cap)}` : `${who} and <b>${esc(mem(e.other).team)}</b> made a trade`; }
    case 'join': return `${who} joined the league`;
    case 'phase': return d.phase === 'fa' ? `Free agency is open` : d.phase === 'season' ? `The ${d.season} season started` : d.phase === 'draft' ? 'The draft started' : `League moved to ${d.phase}`;
    case 'champion': return `🏆 ${who} won the ${d.season} title`;
    case 'rookie_draft': return d.status === 'draft' ? 'The rookie draft started' : 'The rookie draft is complete';
    case 'rookie_skip': return `${who}'s pick #${d.pick} was skipped (no cap or roster room)`;
    case 'rookie_pick': return '';
    case 'block': return `${who} put ${pn} on the trade block${d.note ? ': “' + esc(d.note) + '”' : ''}`;
    case 'slot': return d.slot === 'ir' ? `${who} moved ${pn} to IR` : d.slot === 'taxi' ? `${who} moved ${pn} to the taxi squad` : `${who} activated ${pn}`;
    case 'claim': return `${who} took over ${esc(d.team || 'a team')}`;
    case 'commish': return `Commissioner: ${{ undo_pick: `undid the last pick (${esc(d.player || '')})`, veto: 'vetoed a trade offer', reverse: 'reversed a trade', edit: `changed ${p ? esc(p.name) : 'a'} contract from ${esc(d.from)} to ${esc(d.to)}`, drop: `removed ${pn} from ${esc(mem(e.other).team)}`, transfer: `handed the commissioner role to ${esc(mem(e.other).team)}` }[d.action] || d.action}`;
    default: return '';
  }
}
function feedView() {
  if (!S.feed) { loadFeed().then(render).catch(e => toast(e.message, true)); return '<div class="spin"></div>'; }
  const draftOnly = S.feedHideDraft !== false;
  const rows = S.feed.filter(e => !(draftOnly && e.kind === 'sign' && (e.data || {}).how === 'draft')).map(e => [e, eventLine(e)]).filter(x => x[1]);
  return `<section class="card sec"><div class="between"><h3>Activity</h3><label class="check" style="padding:0"><input type="checkbox" id="feedDraft" ${draftOnly ? '' : 'checked'}><span class="small">Show draft picks</span></label></div>
    ${rows.map(([e, t]) => `<div class="between" style="padding:9px 0;border-bottom:1px solid var(--row);align-items:flex-start;gap:14px"><span class="small" style="line-height:1.5">${t}</span><span class="tiny dim" style="white-space:nowrap">${ago(e.at)}</span></div>`).join('') || '<p class="mute small">Nothing yet.</p>'}
    ${S.feed.length >= 60 && !S.feedEnd ? '<button class="btn ghost sm" data-act="moreFeed">Load more</button>' : ''}</section>`;
}
function ago(t) { const s = (nowS() - new Date(t)) / 1000; return s < 60 ? 'now' : s < 3600 ? Math.floor(s / 60) + 'm' : s < 86400 ? Math.floor(s / 3600) + 'h' : s < 604800 ? Math.floor(s / 86400) + 'd' : new Date(t).toLocaleDateString([], { month: 'short', day: 'numeric' }); }
async function loadFeed(more) {
  if (!more) S.feedEnd = false;
  const before = more && S.feed && S.feed.length ? S.feed[S.feed.length - 1].id : null;
  const rows = await rpc('league_feed', { p_league: S.lid, p_before: before, p_all: S.feedHideDraft === false });
  S.feed = more ? [...(S.feed || []), ...rows] : rows; if (rows.length < 60) S.feedEnd = true;
}

/* history */
function historyView() {
  if (!S.hist) { rpc('league_history', { p_league: S.lid }).then(h => { S.hist = h; render(); }).catch(e => toast(e.message, true)); return '<div class="spin"></div>'; }
  const H = S.hist; const ms = members(); const name = uid => mem(uid).team;
  const rec = {}; ms.forEach(m => rec[m.user_id] = { w: 0, l: 0, t: 0, pf: 0, pa: 0, titles: 0, po: 0 });
  const h2h = {};
  for (const g of H.games) for (const [a, b, ap, bp] of [[g.home, g.away, g.hp, g.ap], [g.away, g.home, g.ap, g.hp]]) {
    if (!rec[a]) continue; const r = rec[a]; r.pf += +ap; r.pa += +bp;
    if (g.kind === 'reg') { if (+ap > +bp) r.w++; else if (+ap < +bp) r.l++; else r.t++; } else r.po++;
    const k = a + '|' + b; h2h[k] = h2h[k] || [0, 0, 0]; h2h[k][+ap > +bp ? 0 : +ap < +bp ? 1 : 2]++;
  }
  H.seasons.forEach(s => { if (s.champion && rec[s.champion]) rec[s.champion].titles++; });
  const all = ms.map(m => ({ m, r: rec[m.user_id] })).sort((a, b) => b.r.titles - a.r.titles || b.r.w - a.r.w || b.r.pf - a.r.pf);
  const champs = H.seasons.map(s => `<div class="between"><span class="num" style="font-size:20px">${s.season}</span><span>${s.champion ? '🏆 <b>' + esc((s.teams || {})[s.champion] || name(s.champion)) + '</b>' : '<span class="mute">No champion</span>'}</span></div>`).join('');
  const sel = S.h2h || me();
  const h2hRows = ms.filter(m => m.user_id !== sel).map(m => { const v = h2h[sel + '|' + m.user_id] || [0, 0, 0]; return `<tr><td>${esc(m.team)}</td><td class="r num">${v[0]}-${v[1]}${v[2] ? '-' + v[2] : ''}</td></tr>`; }).join('');
  const q = (S.hq || '').toLowerCase();
  const log = H.contracts.filter(c => !q || ((S.P.get(c.player) || {}).name || '').toLowerCase().includes(q) || name(c.user).toLowerCase().includes(q)).slice(0, 150)
    .map(c => { const p = S.P.get(c.player) || {}; const d = c.data || {}; const what = c.kind === 'release' ? `released${d.dead ? ' · ' + fm(d.dead) + ' dead' : ''}` : c.kind === 'tag' ? `tag ${fm(d.salary)}` : c.kind === 'extend' ? `extended ${fm(d.salary)} × ${d.years}` : `${{ draft: 'drafted', rookie: 'rookie', fa: 'signed', signed: 'signed' }[d.how] || 'signed'} ${fm(d.salary)} × ${d.years}`;
      return `<tr><td class="small dim">${new Date(c.at).toLocaleDateString([], { month: 'short', day: 'numeric', year: '2-digit' })}</td><td>${posTag(p.pos || 'FLEX')} ${esc(p.name || c.player)}</td><td class="small">${esc(name(c.user))}</td><td class="r small">${what}</td></tr>`; }).join('');
  return `<div class="grid g2"><div class="stack">
      <section class="card sec"><h3>Champions</h3>${champs || '<p class="small mute">The first champion is crowned at the end of this season.</p>'}</section>
      <section class="card sec"><h3>All-time</h3><div class="tw"><table class="t"><thead><tr><th>Team</th><th class="r">🏆</th><th class="r">W-L-T</th><th class="r">Playoff gms</th><th class="r">PF</th></tr></thead><tbody>
        ${all.map(({ m, r }) => `<tr class="${m.user_id === me() ? 'me' : ''}"><td><b>${esc(m.team)}</b></td><td class="r num">${r.titles || ''}</td><td class="r num">${r.w}-${r.l}${r.t ? '-' + r.t : ''}</td><td class="r num">${r.po}</td><td class="r num">${f1(r.pf)}</td></tr>`).join('')}</tbody></table></div></section>
      <section class="card sec"><div class="between"><h3>Head to head</h3><select id="h2hSel" style="width:auto">${ms.map(m => `<option value="${m.user_id}" ${m.user_id === sel ? 'selected' : ''}>${esc(m.team)}</option>`).join('')}</select></div>
        <table class="t"><tbody>${h2hRows}</tbody></table></section></div>
    <section class="card sec"><div class="between"><h3>Contract log</h3><input id="hq" placeholder="Search player or team" value="${esc(S.hq || '')}" style="max-width:220px"></div>
      <div class="tw" style="max-height:640px;overflow:auto"><table class="t"><tbody>${log || '<tr><td class="mute small">No contracts yet.</td></tr>'}</tbody></table></div></section></div>`;
}

/* commissioner */
function commishView() {
  const l = L(); const ms = members(); const full = ms.length === l.team_count;
  const timerSel = id => `<select id="${id}">${TIMERS.map(([v, t]) => `<option value="${v}" ${v === l.pick_seconds ? 'selected' : ''}>${t}</option>`).join('')}</select>`;
  const draftOn = l.phase === 'draft' || l.rookie_status === 'draft' || l.rookie_status === 'done';
  const ec = S.edit || {};
  const allOwned = contracts().map(c => ({ c, p: S.P.get(c.player_id) || {} })).sort((a, b) => (a.p.name || '').localeCompare(b.p.name || ''));
  return `<div class="grid g2"><div class="stack">
    <section class="card stack"><h3>Season</h3>
      ${l.phase === 'setup' ? `<p class="small mute">${ms.length} of ${l.team_count} teams have joined.</p>
        <div class="grid g2" style="gap:10px"><label class="f"><span>Pick clock</span>${timerSel('setClock')}</label>
        <label class="f"><span>First week</span><select id="setWeek">${Array.from({ length: 17 }, (_, i) => `<option ${i + 1 === l.start_week ? 'selected' : ''}>${i + 1}</option>`).join('')}</select></label></div>
        <button class="btn" data-act="saveSettings">Save settings</button><button class="btn go" data-act="startDraft" ${full && !S.busy ? '' : 'disabled'}>Start the draft</button>` : ''}
      ${l.phase === 'draft' || l.rookie_status === 'draft' ? `<label class="f"><span>Pick clock</span>${timerSel('setClock')}</label><button class="btn" data-act="saveSettings">Update clock</button>` : ''}
      ${l.phase === 'season' ? `<p class="small mute">When the season is over, open free agency. Pending trades are cancelled.</p><button class="btn" data-act="advance">Start free agency</button>` : ''}
      ${l.phase === 'fa' && !l.rookie_status ? `<p class="small mute">Start the ${l.season + 1} rookie draft once the NFL draft is done and rookies show up on NFL rosters (the player list refreshes every morning). ${[...S.P.values()].filter(p => p.experience === 0 && !owner(p.id)).length} unsigned rookies right now.</p><button class="btn cy" data-act="startRookie">Start rookie draft</button>` : ''}
      ${l.phase === 'fa' ? `<p class="small mute">Start the ${l.season + 1} season: contracts lose a year, expiring deals come off, extensions, tags, rookie deals and free-agency signings kick in, and a new schedule is made. Every team must be at ${l.roster_size} players or fewer and under the cap.</p><button class="btn go" data-act="advance" ${l.rookie_status === 'draft' ? 'disabled' : ''}>Start ${l.season + 1} season</button>` : ''}
      ${draftOn ? `<button class="btn bad" data-act="undoPick">Undo the last pick</button>` : ''}
    </section>
    ${l.phase === 'draft' || l.phase === 'setup' || l.rookie_status === 'draft' ? `<section class="card sec"><span class="up mute">Auto-draft (for absent owners)</span>${ms.map(m => `<label class="check"><input type="checkbox" data-autofor="${m.user_id}" ${m.autodraft ? 'checked' : ''}><span class="grow">${esc(m.team)}</span></label>`).join('')}</section>` : ''}
    <section class="card stack"><h3>Teams and owners</h3>
      ${ms.map(m => `<div class="between" style="flex-wrap:wrap;gap:8px"><span><b>${esc(m.team)}</b> <span class="small mute">${esc(m.name)}${m.user_id === l.commissioner ? ' · you' : ''}</span>${m.claim_code ? ` <span class="chip on">Code ${esc(m.claim_code)}</span>` : ''}</span>
        <span class="row">${m.user_id !== me() ? `<button class="btn sm" data-claimcode="${m.user_id}">${m.claim_code ? 'New code' : 'Hand off'}</button><button class="btn ghost sm" data-transfer="${m.user_id}">Make commish</button>${l.phase === 'setup' ? `<button class="btn ghost sm" data-kick="${m.user_id}">Remove</button>` : ''}` : ''}</span></div>`).join('')}
      <p class="tiny dim">Hand off gives you a one-time code. Send it to the new owner; they enter it on the home screen under "Take over a team" and get that team's roster, contracts and picks.</p></section></div>
    <div class="stack"><section class="card stack"><h3>Edit a contract</h3>
      <label class="f"><span>Player</span><select id="ecP"><option value="">Pick a player</option>${allOwned.map(({ c, p }) => `<option value="${c.player_id}" ${ec.pid === c.player_id ? 'selected' : ''}>${esc(p.name)} · ${esc(mem(c.user_id).team)} · ${fm(c.salary)} × ${c.years_left}</option>`).join('')}</select></label>
      ${ec.pid ? `<div class="grid g2" style="gap:10px"><label class="f"><span>Salary (millions)</span><div class="money"><input id="ecS" type="number" step="0.1" min="0" max="${toM(l.max_salary)}" value="${toM(ec.s)}"></div></label><label class="f"><span>Years left</span><select id="ecY">${[1,2,3,4,5].map(y => `<option ${y === ec.y ? 'selected' : ''}>${y}</option>`).join('')}</select></label></div>
        <div class="row"><button class="btn go" data-act="saveContract">Save contract</button><button class="btn bad" data-act="dropContract">Remove from team (no dead money)</button></div>` : ''}
      <p class="tiny dim">Every commissioner change shows up in the league's activity feed.</p></section></div></div>`;
}

/* phone alerts */
function alertsCard() {
  const ok = 'serviceWorker' in navigator && 'PushManager' in window && 'Notification' in window;
  const ios = /iPhone|iPad/.test(navigator.userAgent) && !window.navigator.standalone;
  return `<section class="card sec"><h3>Phone alerts</h3>
    <p class="small mute">On the clock, trade offers and answers, empty lineup spots, and starters who are out or on bye.</p>
    ${!ok ? `<p class="small" style="color:var(--gold)">${ios ? 'On iPhone, tap Share → Add to Home Screen, open the app from your home screen, then turn alerts on here.' : 'This browser does not support alerts.'}</p>`
      : S.pushOn ? `<div class="row"><span class="chip on">Alerts on for this device</span><button class="btn ghost sm" data-act="pushOff">Turn off</button></div>`
      : `<button class="btn cy" data-act="pushOn" ${S.busy ? 'disabled' : ''}>Turn on alerts</button>`}</section>`;
}
async function swReg() { return navigator.serviceWorker.register('sw.js'); }
const b64u = s => { const p = '='.repeat((4 - s.length % 4) % 4); const r = atob((s + p).replace(/-/g, '+').replace(/_/g, '/')); return Uint8Array.from(r, c => c.charCodeAt(0)); };
async function checkPush() { try { if (!('serviceWorker' in navigator)) return; const r = await navigator.serviceWorker.getRegistration('sw.js'); const s = r && await r.pushManager.getSubscription(); S.pushOn = !!s; } catch (e) {} }

/* ---------- new actions ---------- */
Object.assign(handlers, {
  copyLast: () => act(async () => {
    const prev = await rpc('week_view', { p_league: S.lid, p_week: S.week - 1 });
    const arr = (prev.lineups || {})[me()] || []; const owned = new Set(mine().map(c => c.player_id)); const ed = {};
    SLOTS.forEach((s, i) => { const pid = arr[i] && arr[i].player_id; ed[s] = pid && owned.has(pid) ? pid : null; });
    if (!Object.values(ed).some(Boolean)) throw new Error('You didn\u2019t save a lineup last week.');
    S.ed = ed;
  }, 'Last week\u2019s lineup copied. Check it, then save.'),
  rookiePick: () => act(async () => { const p = S.P.get(S.sel); await rpc('rookie_pick', { p_league: S.lid, p_player: S.sel }); S.sel = null; await loadSnap(); return p.name + ' drafted.'; }, r => r),
  startRookie: async () => { if (await ask('Start the rookie draft?', 'Worst record picks first, the champion picks last. The pick clock and auto-pick work like the main draft.', 'Start')) await act(async () => { await rpc('start_rookie_draft', { p_league: S.lid }); await loadSnap(); S.tab = 'draft'; setHash(); }, 'The rookie draft is on.'); },
  undoPick: async () => { if (await ask('Undo the last pick?', 'The player goes back to the pool and that team is on the clock again. Their auto-draft is turned off.', 'Undo', true)) await act(async () => { const n = await rpc('commish_undo_pick', { p_league: S.lid }); await loadSnap(); return 'Pick undone: ' + n; }, r => r); },
  saveContract: () => act(async () => { const e = S.edit; await rpc('commish_edit_contract', { p_league: S.lid, p_player: e.pid, p_salary: fromM($('#ecS').value), p_years: Number($('#ecY').value) }); S.edit = null; await loadSnap(); }, 'Contract updated.'),
  dropContract: async () => { const e = S.edit; const p = S.P.get(e.pid); if (await ask('Remove ' + p.name + '?', 'He leaves the team with no dead money. This shows in the activity feed.', 'Remove', true)) await act(async () => { await rpc('commish_drop_player', { p_league: S.lid, p_player: e.pid }); S.edit = null; await loadSnap(); }, 'Player removed.'); },
  moreFeed: () => act(async () => { await loadFeed(true); }),
  pushOn: () => act(async () => {
    const perm = await Notification.requestPermission(); if (perm !== 'granted') throw new Error('Alerts are blocked for this site in your browser settings.');
    const key = await rpc('vapid_public', {}); if (!key) throw new Error('Alerts are not set up yet. Try again in a minute.');
    const reg = await swReg(); await navigator.serviceWorker.ready;
    const sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: b64u(key) });
    const j = sub.toJSON(); await rpc('save_push_sub', { p_endpoint: j.endpoint, p_p256dh: j.keys.p256dh, p_auth: j.keys.auth }); S.pushOn = true;
  }, 'Alerts are on for this device.'),
  pushOff: () => act(async () => { const r = await navigator.serviceWorker.getRegistration('sw.js'); const s = r && await r.pushManager.getSubscription(); if (s) { await rpc('delete_push_sub', { p_endpoint: s.endpoint }); await s.unsubscribe(); } S.pushOn = false; }, 'Alerts are off for this device.'),
  sendTrade: () => act(async () => { const T = S.trade; await rpc('propose_trade', { p_league: S.lid, p_to: T.to, p_give: T.give, p_get: T.get, p_note: T.note || null, p_give_picks: T.gp || [], p_get_picks: T.tp || [], p_give_cap: Number(T.gc) || 0, p_get_cap: Number(T.tc) || 0 }); S.trade = null; await loadSnap(); }, 'Trade offer sent.'),
});
async function saveQueue(list) { await rpc('set_queue', { p_league: S.lid, p_players: list }); S.snap.queue = list; render(); }

document.addEventListener('click', async e => {
  const t = e.target; let el;
  if ((el = t.closest('[data-lseg]'))) { S.lseg = el.dataset.lseg; if (S.lseg === 'feed') S.feed = null; if (S.lseg === 'history') S.hist = null; render(); return; }
  if ((el = t.closest('[data-q]'))) { const id = el.dataset.q; const q = [...(S.snap.queue || [])]; const i = q.indexOf(id); i >= 0 ? q.splice(i, 1) : q.push(id); saveQueue(q).catch(er => toast(er.message, true)); return; }
  if ((el = t.closest('[data-qmove]'))) { const [id, d] = el.dataset.qmove.split(':'); const q = [...(S.snap.queue || [])]; const i = q.indexOf(id); const j = i + Number(d); if (i < 0 || j < 0 || j >= q.length) return; [q[i], q[j]] = [q[j], q[i]]; saveQueue(q).catch(er => toast(er.message, true)); return; }
  if ((el = t.closest('[data-veto]'))) { if (await ask('Veto this trade offer?', 'It will be cancelled for both teams.', 'Veto', true)) await act(async () => { await rpc('commish_cancel_trade', { p_trade: el.dataset.veto }); await loadSnap(); }, 'Trade vetoed.'); return; }
  if ((el = t.closest('[data-reverse]'))) { if (await ask('Reverse this trade?', 'Players, picks and cap space go back to where they were, if nothing has moved since.', 'Reverse', true)) await act(async () => { await rpc('commish_reverse_trade', { p_trade: el.dataset.reverse }); await reloadAll(); }, 'Trade reversed.'); return; }
  if ((el = t.closest('[data-claimcode]'))) { const uid = el.dataset.claimcode; if (await ask('Hand off ' + mem(uid).team + '?', 'You get a one-time code. Whoever enters it takes over this team and the current owner loses it.', 'Make code')) await act(async () => { const c = await rpc('commish_claim_code', { p_league: S.lid, p_user: uid }); await loadSnap(); try { await navigator.clipboard.writeText(c); } catch (er) {} return 'Team code ' + c + ' (copied)'; }, r => r); return; }
  if ((el = t.closest('[data-transfer]'))) { const uid = el.dataset.transfer; if (await ask('Make ' + mem(uid).team + ' the commissioner?', 'You lose commissioner tools.', 'Transfer', true)) await act(async () => { await rpc('commish_transfer', { p_league: S.lid, p_user: uid }); await loadSnap(); S.lseg = 'home'; }, 'Commissioner changed.'); return; }
  if ((el = t.closest('[data-kick]'))) { const uid = el.dataset.kick; if (await ask('Remove ' + mem(uid).team + '?', 'They can rejoin with the join code.', 'Remove', true)) await act(async () => { await rpc('commish_remove_team', { p_league: S.lid, p_user: uid }); await loadSnap(); }, 'Team removed.'); return; }
}, true);
document.addEventListener('change', e => {
  const t = e.target;
  if (t.id === 'feedDraft') { S.feedHideDraft = !t.checked; S.feed = null; S.feedEnd = false; render(); }
  if (t.id === 'h2hSel') { S.h2h = t.value; render(); }
  if (t.id === 'ecP') { const c = owner(t.value); S.edit = c ? { pid: t.value, s: c.salary, y: c.years_left } : null; render(); }
  if (t.id === 'tgc' && S.trade) { S.trade.gc = Math.max(0, fromM(t.value) || 0); render(); }
  if (t.id === 'ttc' && S.trade) { S.trade.tc = Math.max(0, fromM(t.value) || 0); render(); }
});
document.addEventListener('input', e => { if (e.target.id === 'hq') { S.hq = e.target.value; render(); } });
document.addEventListener('submit', e => {
  if (e.target.id !== 'claimForm') return; e.preventDefault(); e.stopImmediatePropagation();
  const fd = Object.fromEntries(new FormData(e.target));
  act(async () => { const lid = await rpc('claim_team', { p_code: fd.code, p_team: fd.team || null }); location.hash = `#/l/${lid}/roster`; }, 'The team is yours.');
}, true);
checkPush();

/* release: choose a normal cut (part of the salary stays as dead money) or the once-per-offseason free cut */
function releaseDialog(p, c) {
  const l = L(); const m = members().find(x => x.user_id === me()) || {};
  const sal = c.next_years ? c.next_salary : c.salary; const dead = Math.ceil(c.salary * l.cut_pct / 100); const free = isFA() && !m.free_cut_used;
  return new Promise(res => {
    const el = document.createElement('div'); el.className = 'modal';
    el.innerHTML = `<div class="card stack"><h2>Release ${esc(p.name)}?</h2>
      <p class="mute">${dead > 0 ? `${fm(dead)} a year (${l.cut_pct}% of his ${fm(c.salary)}) stays on your cap as dead money for ${plural(c.years_left, 'more season')}.` : 'No dead money.'}</p>
      ${free ? '<p class="small" style="color:var(--volt)">Or use your free cut: no dead money at all. One per offseason.</p>' : ''}
      <div class="row" style="justify-content:flex-end"><button class="btn ghost" data-x="">Cancel</button>${free ? '<button class="btn cy" data-x="free">Free cut</button>' : ''}<button class="btn bad" data-x="cut">Release</button></div></div>`;
    el.addEventListener('click', e => { const b = e.target.closest('[data-x]'); if (b || e.target === el) { el.remove(); res(b ? b.dataset.x || null : null); } });
    document.body.appendChild(el);
  });
}
document.addEventListener('click', async e => {
  const el = e.target.closest('[data-release]'); if (!el) return;
  e.stopImmediatePropagation();
  const pid = el.dataset.release; const p = S.P.get(pid); const c = owner(pid);
  const how = await releaseDialog(p, c); if (!how) return;
  await act(async () => { const r = await rpc('release_player', { p_league: S.lid, p_player: pid, p_free: how === 'free' }); await loadSnap(); return p.name + ' released' + (r.dead ? ` (${fm(r.dead)} dead money × ${r.years})` : ' with no dead money') + '.'; }, r => r);
}, true);

// boot() runs at the end of ux.js
