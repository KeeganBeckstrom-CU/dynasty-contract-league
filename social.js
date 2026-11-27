/* ===================== Sleeper-style league app =====================
   League chat (always open on wide screens, a tab on phones), direct messages, a Team tab
   (lineup + roster + IR + taxi), projections and win probability, all matchups, NFL scores,
   Trend, trade block + interest + exploding offers + counters, nicknames, team avatars,
   co-owners, dues, power rankings, weekly awards, playoff bracket. Loaded last; boot() at the bottom. */

S.ext = S.ext || null; S.chat = S.chat || null; S.mseg = S.mseg || 'mine'; S.pseg = S.pseg || 'list'; S.teamView = S.teamView || null;
S.chatMode = S.chatMode || 'league'; S.reply = null; S.own = null; S.trend = null; S.awards = {}; S.power = null; S.bracket = null;
const wide = () => innerWidth >= 1180;
const ext = () => S.ext || { slots: {}, teams: {}, block: [], interest: {}, my_interest: [], nicknames: {}, trade_meta: {}, unread: 0, dm_unread: 0 };
const slotOf = pid => ext().slots[pid] || 'active';
const nick = pid => ext().nicknames[pid];
const teamLook = uid => (ext().teams || {})[uid] || {};

/* ---------- data loading ---------- */
async function loadExtras() { try { S.ext = await rpc('league_extras', { p_league: S.lid }); } catch (e) { /* new functions not deployed yet */ } }
const _loadSnap2 = loadSnap;
loadSnap = async function (...a) { const r = await _loadSnap2(...a); await loadExtras(); return r; };
async function loadChat(older) {
  if (!S.lid) return;
  try {
    if (older && S.chat && S.chat.messages.length) {
      const r = await rpc('chat_list', { p_league: S.lid, p_before: S.chat.messages[0].id });
      S.chat.messages = [...r.messages, ...S.chat.messages]; S.chat.more = r.messages.length >= 60;
    } else if (S.chat && S.chat.lid === S.lid && S.chat.messages.length) {
      const last = S.chat.messages[S.chat.messages.length - 1].id;
      const r = await rpc('chat_list', { p_league: S.lid, p_after: last - 200 > 0 ? last - 200 : null, p_limit: 200 });
      // refresh the recent window (reactions and votes change), keep older pages
      const keep = S.chat.messages.filter(m => m.id < (r.messages[0] ? r.messages[0].id : Infinity));
      S.chat.messages = [...keep, ...r.messages]; S.chat.pinned = r.pinned;
    } else {
      const r = await rpc('chat_list', { p_league: S.lid });
      S.chat = { lid: S.lid, messages: r.messages, pinned: r.pinned, more: r.messages.length >= 60, lastRead: r.last_read };
    }
  } catch (e) { S.chat = S.chat || { lid: S.lid, messages: [], pinned: [], error: e.message }; }
}
async function markRead() {
  const m = S.chat && S.chat.messages; if (!m || !m.length) return;
  const last = m[m.length - 1].id; if (S.chat.readTo >= last) return; S.chat.readTo = last;
  try { await rpc('chat_read', { p_league: S.lid, p_last: last }); if (S.ext) S.ext.unread = 0; } catch (e) {}
}

/* ---------- tabs: Matchup, Team, Players, Trades, Chat, League ---------- */
TAB_ICONS.team = TAB_ICONS.roster;
TAB_ICONS.chat = ICON('<path d="M4 5h16v11H9l-5 4V5z"/>');
const _tabsFor2 = tabsFor;
tabsFor = l => {
  const t = _tabsFor2(l); const out = []; let teamDone = false;
  for (const x of t) {
    if (x[0] === 'lineup' || x[0] === 'roster') { if (!teamDone) { out.push(['team', 'Team', TAB_ICONS.team]); teamDone = true; } continue; }
    if (x[0] === 'league') out.push(['chat', 'Chat', TAB_ICONS.chat]);
    out.push(x);
  }
  return out;
};
const _setHash = setHash;
const tabAlias = t => (t === 'lineup' || t === 'roster') ? 'team' : t;
const _leagueView = leagueView;
leagueView = function () {
  if (S.tab === 'lineup') { S.tab = 'team'; S.teamView = 'lineup'; }
  if (S.tab === 'roster') { S.tab = 'team'; S.teamView = 'roster'; }
  if (S.tab === 'chat' && wide()) S.tab = tabsFor(L())[0][0];
  let body;
  if (S.tab === 'team') body = teamTab();
  else if (S.tab === 'chat') body = chatView();
  else if (S.tab === 'matchup') body = matchupTab2();
  else if (S.tab === 'players' && S.pseg === 'trend') body = playersSeg() + trendView();
  else if (S.tab === 'players') { const o = S.tab; body = playersSeg() + _leagueView(); }
  else body = _leagueView();
  return wide() ? `<div class="withchat"><div class="mainc">${body}</div><aside class="chatdock">${chatView(true)}</aside></div>` : body;
};
// tab bar: badges for chat and trades, "Team" lit for lineup/roster
navBar = function () {
  const l = L(); const live = S.wv && S.wv.games && S.wv.games.some(g => g.state === 'in');
  const inbox = (S.snap.trades || []).some(t => t.status === 'pending' && t.receiver === me());
  const un = ext().unread + ext().dm_unread; const cur = tabAlias(S.tab);
  return `<nav class="tabs">${tabsFor(l).filter(t => !(t[0] === 'chat' && wide())).map(([k, v, ic]) => `<button data-tab="${k}" class="${cur === k ? 'on' : ''}"><span class="ic">${ic}</span>${v}${k === 'chat' && un ? `<span class="badge">${un > 99 ? '99+' : un}</span>` : (k === 'matchup' && live) || (k === 'trades' && inbox) ? '<span class="dot"></span>' : ''}</button>`).join('')}</nav>`;
};

/* ---------- projections and win probability ---------- */
const BAD = ['Out', 'Injured Reserve', 'Suspended', 'Physically Unable to Perform'];
function projOf(p) {
  if (!p) return 0;
  if (BAD.includes(p.injury) || p.status === 'RES') return 0;
  if (S.wv && (S.wv.games || []).length && !gameOf(p.nfl_team)) return 0;
  let b = p.games ? +p.ppg : +(p.ppg_prev || 0);
  if (p.injury === 'Doubtful') b *= 0.25; else if (p.injury === 'Questionable') b *= 0.9;
  return Math.round(b * 10) / 10;
}
function teamProj(lineup) {
  let pts = 0, proj = 0, varr = 0, ytp = [];
  (lineup || []).forEach(x => {
    if (!x || !x.player_id) return; const p = S.P.get(x.player_id); const g = p && gameOf(p.nfl_team); const pr = projOf(p); const got = +(x.pts || 0);
    pts += got;
    if (!g || g.state === 'post') proj += got;
    else if (g.state === 'in') { proj += got + pr * 0.45; varr += Math.pow(pr * 0.35, 2); }
    else { proj += pr; varr += Math.pow(pr * 0.5 + 2, 2); ytp.push(p.pos); }
  });
  return { pts, proj: Math.round(proj * 10) / 10, sd: Math.sqrt(varr), ytp };
}
const phi = z => { const t = 1 / (1 + 0.2316419 * Math.abs(z)); const d = 0.3989423 * Math.exp(-z * z / 2); const p = d * t * (0.3193815 + t * (-0.3565638 + t * (1.781478 + t * (-1.821256 + t * 1.330274)))); return z > 0 ? 1 - p : p; };
function winProb(a, b, final) {
  if (final) return a.pts > b.pts ? 1 : a.pts < b.pts ? 0 : 0.5;
  const sd = Math.sqrt(a.sd * a.sd + b.sd * b.sd); if (sd < 0.5) return a.proj > b.proj ? 1 : a.proj < b.proj ? 0 : 0.5;
  return phi((a.proj - b.proj) / sd);
}
const record = uid => { const s = (S.snap.standings || []).find(x => x.user_id === uid); return s ? `${s.w}-${s.l}${s.t ? '-' + s.t : ''}` : ''; };
function teamAv(uid, size = 40) {
  const t = teamLook(uid); const m = mem(uid) || {}; const ini = esc(((m.team || '?').match(/[A-Za-z0-9]/g) || ['?']).slice(0, 2).join('').toUpperCase());
  return `<span class="tav" style="width:${size}px;height:${size}px;font-size:${Math.round(size * (t.avatar ? .52 : .36))}px;background:${t.color || 'var(--s3)'}">${t.avatar ? esc(t.avatar) : ini}</span>`;
}
function scoreCard(uid, side, wp, final, lead) {
  const lu = (S.wv.lineups || {})[uid] || []; const tp = teamProj(lu); const m = mem(uid) || {};
  return `<div class="sc ${side} ${lead ? 'lead' : ''}">
    <div class="sc-top">${teamAv(uid, 40)}<div class="grow" style="min-width:0"><span class="tiny mute ell" style="display:block">@${esc(m.name || '')}</span><b class="ell" style="display:block">${esc(m.team || '')}</b></div></div>
    <div class="sc-pts num">${f1(tp.pts)}</div>
    <div class="sc-meta"><span>${Math.round(wp * 100)}%</span><span class="mute">${record(uid)}</span><span class="mute">proj ${f1(tp.proj)}</span></div>
    <div class="wpbar"><i style="width:${Math.round(wp * 100)}%"></i></div>
    ${!final && tp.ytp.length ? `<div class="tiny mute">Yet to play (${tp.ytp.length}): ${tp.ytp.join(', ')}</div>` : ''}</div>`;
}
function pairRow(x, s, r) {
  if (!x || !x.player_id) return `<div class="cell ${r ? 'r' : ''}"><span class="dim small">Empty</span></div>`;
  const p = S.P.get(x.player_id) || {}; const g = gameOf(p.nfl_team); const nn = nick(x.player_id);
  const short = (p.name || '').replace(/^(\S)\S*\s/, '$1. ');
  return `<div class="cell tap ${r ? 'r' : ''}" data-card="${x.player_id}">${avatar(p, 34)}<div class="who grow"><b>${esc(short)} ${injTag(p)}</b><span>${p.pos} · ${esc(gameLine(p.nfl_team))}</span>${nn ? `<span class="nn">“${esc(nn)}”</span>` : ''}</div>
    <div class="pp"><span class="p">${x.pts == null ? (x.locked ? '0.0' : '–') : f1(x.pts)}</span><span class="tiny mute">${g && g.state === 'post' ? '' : f1(projOf(p))}</span></div></div>`;
}
function matchupTab2() {
  const l = L(), wv = S.wv;
  if (!wv) return '<div class="spin"></div>';
  const seg = `<div class="seg">${[['mine', 'My matchup'], ['all', 'League'], ['nfl', 'NFL scores']].map(([k, v]) => `<button data-mseg="${k}" class="${S.mseg === k ? 'on' : ''}">${v}</button>`).join('')}</div>`;
  const ms = wv.matchups || []; const myM = ms.find(m => m.home === me() || m.away === me());
  const kindLabel = k => ({ semi: 'Semifinal', final: 'Championship', third: 'Third place' }[k] || '');
  let body = '';
  if (S.mseg === 'nfl') body = nflScores();
  else if (S.mseg === 'all') body = ms.map(m => miniMatch(m)).join('') || '<p class="empty">No games this week.</p>';
  else if (myM) {
    const home = myM.home === me(); const a = home ? myM.home : myM.away, b = home ? myM.away : myM.home;
    const ta = teamProj((wv.lineups || {})[a]), tb = teamProj((wv.lineups || {})[b]); const wp = winProb(ta, tb, wv.final);
    const la = (wv.lineups || {})[a] || [], lb = (wv.lineups || {})[b] || [];
    body = `${kindLabel(myM.kind) ? `<div class="banner">${kindLabel(myM.kind)}</div>` : ''}
      <div class="scorecards">${scoreCard(a, 'l', wp, wv.final, wp >= 0.5)}${scoreCard(b, 'r', 1 - wp, wv.final, wp < 0.5)}</div>
      <section class="card stack" style="gap:0"><div class="between" style="padding-bottom:8px"><h3>Starters</h3>${wv.final ? '<span class="chip">Final</span>' : (wv.games || []).some(g => g.state === 'in') ? '<span class="chip live">Live</span>' : ''}</div>
        <div class="lu">${SLOTS.map((s, i) => pairRow(la[i], s, false) + `<div class="mid">${posTag(SLOT_LABEL[s])}</div>` + pairRow(lb[i], s, true)).join('')}</div></section>`;
  } else body = `<section class="card"><p class="mute">${l.reg_end < S.week ? 'You are not in a playoff game this week.' : 'No game for you this week.'}</p></section>`;
  const champ = l.champion ? `<div class="banner row"><span style="font-size:22px">🏆</span><div><b>${esc(mem(l.champion).team)}</b> won the ${l.season} title.</div></div>` : '';
  return `<div class="stack">${champ}${S.mseg === 'mine' && S.wv ? todoCard() : ''}<div class="between">${weekPicker()}</div>${seg}${body}
    <p class="tiny dim">Live stats from ESPN's public feed. Projections use each player's points per game this season, adjusted for injuries and byes.</p></div>`;
}
function miniMatch(m) {
  const ta = teamProj((S.wv.lineups || {})[m.home]), tb = teamProj((S.wv.lineups || {})[m.away]); const wp = winProb(ta, tb, S.wv.final);
  const side = (uid, t, p, r) => `<div class="mm-side ${r ? 'r' : ''}">${teamAv(uid, 32)}<div class="grow" style="min-width:0"><b class="ell" style="display:block">${esc(mem(uid).team)}</b><span class="tiny mute">${record(uid)} · ${Math.round(p * 100)}%</span></div><span class="num mm-pts">${f1(t.pts)}</span></div>`;
  return `<section class="card mm ${m.home === me() || m.away === me() ? 'hl' : ''}">${side(m.home, ta, wp, false)}<div class="wpbar two"><i style="width:${Math.round(wp * 100)}%"></i></div>${side(m.away, tb, 1 - wp, true)}</section>`;
}
function nflScores() {
  const gs = (S.wv && S.wv.games) || []; if (!gs.length) return '<p class="empty">No NFL games this week.</p>';
  const row = (t, sc, win) => `<div class="gr2">${logo(t, 'sm')}<span class="grow">${t}</span><b class="num ${win ? '' : 'mute'}">${sc ?? ''}</b></div>`;
  return `<div class="nfl">${gs.map(g => { const done = g.state === 'post'; const hw = done && g.home_score > g.away_score, aw = done && g.away_score > g.home_score;
    return `<div class="card ng">${row(g.away, g.state === 'pre' ? '' : g.away_score, !done || aw)}${row(g.home, g.state === 'pre' ? '' : g.home_score, !done || hw)}
      <span class="tiny ${g.state === 'in' ? '' : 'mute'}" style="${g.state === 'in' ? 'color:var(--red)' : ''}">${g.state === 'in' ? 'Live' : done ? 'Final' : new Date(g.kickoff).toLocaleString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' })}</span></div>`; }).join('')}</div>`;
}

/* ---------- Team tab: lineup, roster, IR, taxi ---------- */
function teamTab() {
  const l = L(); const inSeason = l.phase === 'season';
  if (inSeason && !S.wv && !S.wvLoading) { S.wvLoading = true; loadWeek().catch(() => {}).finally(() => { S.wvLoading = false; render(); }); }
  if (!S.teamView) S.teamView = inSeason ? 'lineup' : 'roster';
  if (!inSeason && S.teamView === 'lineup') S.teamView = 'roster';
  const m = mem(me()) || {};
  const head = `<section class="teamhead">${teamAv(me(), 52)}<div class="grow" style="min-width:0"><h2 class="ell">${esc(m.team || '')}</h2><span class="small mute">${record(me()) || PHASE[l.phase]} · ${fm(l.cap - capView(me()))} cap space</span></div>
    <button class="btn sm" data-teamlook>Edit look</button></section>`;
  const seg = `<div class="seg">${[...(inSeason ? [['lineup', 'Lineup']] : []), ['roster', 'Roster'], ['reserve', 'IR & taxi']].map(([k, v]) => `<button data-tview="${k}" class="${S.teamView === k ? 'on' : ''}">${v}</button>`).join('')}</div>`;
  const body = S.teamView === 'lineup' ? lineupTab() : S.teamView === 'reserve' ? reserveView() : rosterTab();
  return `<div class="stack">${head}${seg}${body}</div>`;
}
function reserveView() {
  const e = ext(); const mineC = mine();
  const rows = slot => mineC.filter(c => slotOf(c.player_id) === slot).map(c => { const p = S.P.get(c.player_id) || {};
    return `<div class="rrow" data-card="${p.id}" role="button" tabindex="0">${avatar(p, 40)}<div class="grow" style="min-width:0"><div class="nm ell">${esc(p.name)} ${injTag(p)}</div><div class="sub">${posTag(p.pos)} ${esc(teamLabel(p))} · ${fm(c.salary)}</div></div>
      <button class="btn sm" data-setslot="${p.id}" data-slotto="active">Activate</button></div>`; }).join('');
  const eligible = (slot) => mineC.filter(c => slotOf(c.player_id) === 'active').map(c => S.P.get(c.player_id)).filter(p => p && (slot === 'ir' ? (BAD.includes(p.injury) || p.status === 'RES') : (p.experience != null && p.experience <= 1)));
  const elig = (slot) => { const ps = eligible(slot); return ps.length ? `<div class="small mute" style="padding-top:8px">Can move here:</div>${ps.map(p => `<div class="rrow" data-card="${p.id}" role="button">${avatar(p, 34)}<div class="grow" style="min-width:0"><div class="nm ell">${esc(p.name)} ${injTag(p)}</div></div><button class="btn sm" data-setslot="${p.id}" data-slotto="${slot}">Move to ${slot === 'ir' ? 'IR' : 'taxi'}</button></div>`).join('')}` : ''; };
  const n = slot => mineC.filter(c => slotOf(c.player_id) === slot).length;
  return `<section class="card stack"><div class="between"><h3>Injured reserve</h3><span class="small mute">${n('ir')} of ${e.ir_slots ?? 2}</span></div>
      <p class="small mute">Players who are out or on injured reserve can sit here without using a roster spot. Their salary still counts.</p>${rows('ir') || '<p class="small dim">Empty</p>'}${elig('ir')}</section>
    <section class="card stack"><div class="between"><h3>Taxi squad</h3><span class="small mute">${n('taxi')} of ${e.taxi_slots ?? 3}</span></div>
      <p class="small mute">Rookies and second-year players can develop here without using a roster spot. Taxi players can't be started.</p>${rows('taxi') || '<p class="small dim">Empty</p>'}${elig('taxi')}</section>`;
}
function teamLookDialog() {
  const t = teamLook(me()); const em = ['🏈','🔥','🦅','🐐','👑','💰','🦈','🐻','🦁','🐺','⚡','🎯','🚀','🧊','🍀','🎲'];
  const cols = ['#ff7a1a','#3fd69a','#6cc4ff','#6d7df5','#ff5d6c','#ffc24a','#00ceb8','#a25bff','#e84393','#2d3a52'];
  const el = document.createElement('div'); el.className = 'modal';
  let av = t.avatar || '', col = t.color || '#2d3a52';
  const draw = () => { el.innerHTML = `<div class="card stack"><div class="between"><h2>Team look</h2><button class="btn ghost sm" data-x>Cancel</button></div>
    <div class="row" style="gap:12px"><span class="tav" style="width:64px;height:64px;font-size:32px;background:${col}">${av || esc(((mem(me()).team || '?').match(/[A-Za-z0-9]/g) || ['?']).slice(0, 2).join('').toUpperCase())}</span><b>${esc(mem(me()).team)}</b></div>
    <div><div class="small mute" style="margin-bottom:6px">Icon</div><div class="row">${['', ...em].map(e => `<button class="chip ${av === e ? 'on' : ''}" data-av="${e}" style="font-size:18px;min-width:40px;justify-content:center">${e || 'Aa'}</button>`).join('')}</div></div>
    <div><div class="small mute" style="margin-bottom:6px">Color</div><div class="row">${cols.map(c => `<button data-col="${c}" aria-label="${c}" style="width:34px;height:34px;border-radius:50%;background:${c};border:2px solid ${col === c ? 'var(--ink)' : 'transparent'};cursor:pointer"></button>`).join('')}</div></div>
    <button class="btn go" data-save>Save</button></div>`; };
  draw();
  el.addEventListener('click', async e => {
    const a = e.target.closest('[data-av]'); if (a) { av = a.dataset.av; draw(); return; }
    const c = e.target.closest('[data-col]'); if (c) { col = c.dataset.col; draw(); return; }
    if (e.target.closest('[data-save]')) { el.remove(); await act(async () => { await rpc('set_team_look', { p_league: S.lid, p_avatar: av, p_color: col }); await loadExtras(); }, 'Team look saved.'); return; }
    if (e.target === el || e.target.closest('[data-x]')) el.remove();
  });
  document.body.appendChild(el);
}

/* ---------- Players: list + Trend ---------- */
const playersSeg = () => `<div class="seg" style="margin-bottom:16px">${[['list', 'Players'], ['trend', 'Trend']].map(([k, v]) => `<button data-pseg="${k}" class="${S.pseg === k ? 'on' : ''}">${v}</button>`).join('')}</div>`;
function trendView() {
  if (!S.trend) { loadTrend(); return '<div class="spin"></div>'; }
  const own = new Map(contracts().map(c => [c.player_id, c.user_id]));
  const best = [...S.P.values()].filter(p => !own.has(p.id) && p.nfl_team !== 'FA').sort((a, b) => projOf(b) - projOf(a)).slice(0, 8);
  const pc = p => { const [c1] = teamInfo(p.nfl_team); return `<button class="bcard" data-card="${p.id}" style="--c1:${c1}">${avatar(p, 40)}<b class="ell">${esc(p.name.replace(/^(\S)\S*\s/, '$1. '))}</b><span class="tiny">${p.pos} · ${p.nfl_team}</span><span class="num">${f1(projOf(p))}</span></button>`; };
  const list = (arr, up) => arr.length ? arr.map((x, i) => { const p = S.P.get(x.player_id); if (!p) return ''; const o = S.own && S.own[p.id];
    return `<div class="trow tap" data-card="${p.id}"><span class="num dim">${i + 1}</span>${avatar(p, 34)}<div class="grow" style="min-width:0"><b class="ell" style="display:block">${esc(p.name)}</b><span class="tiny mute">${p.pos} · ${p.nfl_team}${own.has(p.id) ? ' · ' + esc(mem(own.get(p.id)).team) : ' · Free agent'}</span></div>
      <div style="text-align:right"><b class="num" style="color:${up ? 'var(--good)' : 'var(--red)'}">${up ? '+' : '−'}${x.n}</b><div class="tiny mute">${o ? o[0] + '% rostered' : ''}</div></div></div>`; }).join('') : '<p class="small dim">Nothing yet. Moves in the last 3 days show up here.</p>';
  return `<div class="stack"><section class="sec"><h3>Best available</h3><div class="bcards">${best.map(pc).join('')}</div></section>
    <div class="grid g2"><section class="card sec"><h3>Trending up</h3><p class="tiny mute">Signed or drafted most across every league in the app, last 3 days</p>${list(S.trend.up, true)}</section>
    <section class="card sec"><h3>Trending down</h3><p class="tiny mute">Released most, last 3 days</p>${list(S.trend.down, false)}</section></div>
    ${S.trend.talks.length ? `<section class="card sec"><h3>Most negotiated</h3><p class="tiny mute">Free agents getting the most offers this phase</p>${list(S.trend.talks, true)}</section>` : ''}</div>`;
}
async function loadTrend() { try { const [t, o] = await Promise.all([rpc('trending', { p_hours: 72 }), S.own ? Promise.resolve(S.own) : rpc('own_start', { p_season: L().season, p_week: L().week })]); S.trend = t; S.own = o; } catch (e) { S.trend = { up: [], down: [], talks: [] }; } render(); }
// rostered % on player rows
const _playerRows2 = playerRows;
playerRows = function (list, sel, queue) {
  if (!S.own && !S.ownLoading) { S.ownLoading = true; rpc('own_start', { p_season: L().season, p_week: L().week }).then(o => { S.own = o; render(); }).catch(() => {}); }
  let h = _playerRows2(list, sel, queue);
  if (S.own) h = h.replace(/data-sel="([^"]+)">([\s\S]*?)<span class="pr">/g, (m0, pid, mid) => { const o = S.own[pid]; return o ? m0.replace('</span></span>\n    <span class="pr">', ` · ${o[0]}% rost</span></span>\n    <span class="pr">`) : m0; });
  return h;
};

/* ---------- trades: block, interest, expiring offers, counters ---------- */
const _tradesTab = tradesTab;
tradesTab = function () {
  const e = ext(); const own = new Map(contracts().map(c => [c.player_id, c.user_id]));
  let html = _tradesTab();
  // expiry + counter labels and a Counter button on offers to you
  (S.snap.trades || []).filter(t => t.status === 'pending').forEach(t => {
    const meta = e.trade_meta[t.id] || {};
    const tags = `${meta.expires_at ? `<span class="chip" style="color:var(--gold)">Expires ${relTime(meta.expires_at)}</span>` : ''}${meta.counter_of ? '<span class="chip">Counteroffer</span>' : ''}`;
    if (t.receiver === me()) html = html.replace(`data-reject="${t.id}">Decline</button>`, `data-reject="${t.id}">Decline</button><button class="btn sm" data-counter="${t.id}">Counter</button>${tags}`);
    else if (tags) html = html.replace(`data-cancel="${t.id}">Cancel offer</button>`, `data-cancel="${t.id}">Cancel offer</button>${tags}`);
  });
  if (S.trade) html = html.replace(/(<button[^>]*data-act="sendTrade")/, `<label class="small mute row" style="gap:8px">Offer expires <select id="texp" style="width:auto;min-height:36px">${[[0, 'Never'], [1, 'In 1 hour'], [6, 'In 6 hours'], [24, 'In 24 hours'], [72, 'In 3 days']].map(([h, v]) => `<option value="${h}" ${(S.trade.exp || 0) == h ? 'selected' : ''}>${v}</option>`).join('')}</select></label>$1`);
  // trade block
  const mineIds = new Set(mine().map(c => c.player_id));
  const byTeam = {}; e.block.forEach(b => (byTeam[b.user_id] = byTeam[b.user_id] || []).push(b));
  const card = b => { const p = S.P.get(b.player_id) || {}; const mineB = b.user_id === me(); const intr = e.my_interest.includes(b.player_id);
    return `<div class="blk" data-card="${p.id}" role="button">${avatar(p, 38)}<div class="grow" style="min-width:0"><b class="ell" style="display:block">${esc(p.name)}</b><span class="tiny mute">${p.pos} · ${p.nfl_team}${b.note ? ' · “' + esc(b.note) + '”' : ''}</span>${mineB && e.interest[b.player_id] ? `<span class="tiny" style="display:block;color:var(--good)">${plural(e.interest[b.player_id], 'team')} interested</span>` : ''}</div>
      ${mineB ? `<button class="btn ghost sm" data-unblock="${p.id}">Remove</button>` : `<button class="btn sm ${intr ? 'cy' : ''}" data-interest="${p.id}" ${intr ? 'disabled' : ''}>${intr ? 'Interested' : 'Interested?'}</button><button class="btn sm" data-tradefor="${p.id}">Offer</button>`}</div>`; };
  const block = `<section class="card sec" id="tblock"><div class="between"><h3>Trade block</h3><button class="btn sm" data-blockadd>Add a player</button></div>
    ${e.block.length ? Object.entries(byTeam).map(([uid, bs]) => `<div class="small mute" style="padding-top:6px">${esc(mem(uid).team)}</div>${bs.map(card).join('')}`).join('') : '<p class="small dim">Nobody is shopping anyone yet. Put a player on the block from his profile or with Add a player.</p>'}</section>`;
  return html.replace('<div class="stack">', '<div class="stack">' + block);
};
function relTime(t) { const ms = new Date(t) - Date.now(); if (ms <= 0) return 'now'; const h = ms / 36e5; return h < 1 ? 'in ' + Math.max(1, Math.round(ms / 6e4)) + 'm' : h < 48 ? 'in ' + Math.round(h) + 'h' : 'in ' + Math.round(h / 24) + 'd'; }
const agoS = t => { const s = (Date.now() - new Date(t)) / 1000; return s < 60 ? 'now' : s < 3600 ? Math.round(s / 60) + 'm' : s < 86400 ? Math.round(s / 3600) + 'h' : s < 604800 ? Math.round(s / 86400) + 'd' : new Date(t).toLocaleDateString([], { month: 'short', day: 'numeric' }); };
handlers.sendTrade = () => act(async () => {
  const T = S.trade;
  const id = await rpc('propose_trade', { p_league: S.lid, p_to: T.to, p_give: T.give, p_get: T.get, p_note: T.note || null, p_give_picks: T.gp || [], p_get_picks: T.tp || [], p_give_cap: Number(T.gc) || 0, p_get_cap: Number(T.tc) || 0 });
  const tid = typeof id === 'string' ? id : id && id.id;
  if (tid && T.exp) await rpc('set_trade_expiry', { p_trade: tid, p_hours: Number(T.exp) }).catch(() => {});
  if (tid && T.counterOf) { await rpc('mark_counter', { p_trade: tid, p_of: T.counterOf }).catch(() => {}); await rpc('respond_trade', { p_trade: T.counterOf, p_accept: false }).catch(() => {}); }
  S.trade = null; await loadSnap();
}, 'Trade offer sent.');

/* ---------- player profile: block, IR/taxi, nickname ---------- */
const _cardHTML = cardHTML;
cardHTML = function (pid) {
  let h = _cardHTML(pid); const c = owner(pid); const mineP = c && c.user_id === me(); const p = S.P.get(pid) || {}; const e = ext();
  const nn = nick(pid);
  const extra = [];
  if (mineP && (L().phase === 'season' || L().phase === 'fa')) {
    const onBlock = e.block.some(b => b.player_id === pid);
    extra.push(`<button class="btn sm" data-${onBlock ? 'unblock' : 'blockon'}="${pid}">${onBlock ? 'Off the trade block' : 'Put on trade block'}</button>`);
    const sl = slotOf(pid);
    if (sl !== 'active') extra.push(`<button class="btn sm" data-setslot="${pid}" data-slotto="active">Activate</button>`);
    else { if (BAD.includes(p.injury) || p.status === 'RES') extra.push(`<button class="btn sm" data-setslot="${pid}" data-slotto="ir">Move to IR</button>`);
      if (p.experience != null && p.experience <= 1) extra.push(`<button class="btn sm" data-setslot="${pid}" data-slotto="taxi">Move to taxi</button>`); }
  } else if (c && !mineP) {
    const intr = e.my_interest.includes(pid);
    extra.push(`<button class="btn sm ${intr ? 'cy' : ''}" data-interest="${pid}" ${intr ? 'disabled' : ''}>${intr ? 'Interest sent' : 'Show trade interest'}</button>`);
  }
  extra.push(`<button class="btn ghost sm" data-nick="${pid}">${nn ? 'Nickname: “' + esc(nn) + '”' : 'Give him a nickname'}</button>`);
  const slotTag = mineP && slotOf(pid) !== 'active' ? `<span class="chip" style="color:var(--gold)">${slotOf(pid) === 'ir' ? 'IR' : 'Taxi'}</span>` : '';
  h = h.replace('<button class="chip watch', slotTag + '<button class="chip watch');
  return h.replace('<div class="pbody stack">', `<div class="pbody stack"><div class="row">${extra.join('')}</div>`);
};

/* ---------- league chat ---------- */
const REACTS = ['👍', '😂', '🔥', '😮', '😢', '💯'];
function chatView(dock) {
  if (S.chatMode !== 'league') return dmView(dock);
  if (!S.chat || S.chat.lid !== S.lid) { if (!S.chatLoading) { S.chatLoading = true; loadChat().then(() => { S.chatLoading = false; render(); scrollChat(true); markRead(); }); } return `<div class="chatbox ${dock ? 'dock' : ''}"><div class="spin"></div></div>`; }
  const c = S.chat; const msgs = c.messages; const lastRead = c.lastRead || 0;
  let lastDay = '', lastUser = null, lastAt = 0, newMarked = false;
  const items = msgs.map(m => {
    const d = new Date(m.created_at); const day = d.toDateString(); let out = '';
    if (day !== lastDay) { out += `<div class="cday">${d.toLocaleDateString([], { weekday: 'long', month: 'short', day: 'numeric' })}</div>`; lastDay = day; lastUser = null; }
    if (!newMarked && m.id > lastRead && m.user_id !== me() && lastRead) { out += '<div class="cnew"><span>New</span></div>'; newMarked = true; }
    if (m.kind === 'system') { const line = eventLine(m.data || {}); lastUser = null; return out + (line ? `<div class="csys" data-msg="${m.id}"><span class="csys-ic">${sysIcon(m.data && m.data.kind)}</span><div class="grow"><div class="small">${line}</div><span class="tiny dim">${agoS(m.created_at)}</span>${reactRow(m)}</div><button class="cact" data-cmenu="${m.id}" aria-label="Message actions">⋯</button></div>` : ''); }
    const cont = lastUser === m.user_id && (d - lastAt) < 5 * 60e3; lastUser = m.user_id; lastAt = d;
    const body = m.deleted ? '<i class="dim">Message deleted</i>' : fmtBody(m.body);
    const poll = m.kind === 'poll' ? pollHTML(m) : '';
    return out + `<div class="cmsg ${cont ? 'cont' : ''} ${m.user_id === me() ? 'me' : ''}" data-msg="${m.id}">${cont ? '<span class="cav"></span>' : teamAv(m.user_id, 34).replace('class="tav"', 'class="tav cav"')}
      <div class="grow" style="min-width:0">${cont ? '' : `<div class="chead"><b>${esc((mem(m.user_id) || {}).team || 'Former member')}</b><span class="tiny dim">${agoS(m.created_at)}</span>${m.pinned ? '<span class="tiny" style="color:var(--gold)">Pinned</span>' : ''}</div>`}
        ${m.reply ? `<div class="creply">${esc((mem(m.reply.user_id) || {}).team || 'League')}: ${esc(m.reply.body || 'a transaction')}</div>` : ''}
        ${m.kind === 'poll' ? poll : `<div class="cbody">${body}</div>`}${reactRow(m)}</div>
      ${m.deleted ? '' : `<button class="cact" data-cmenu="${m.id}" aria-label="Message actions">⋯</button>`}</div>`;
  }).join('');
  const pins = (c.pinned || []).length ? `<button class="cpins" data-showpins>📌 ${esc(c.pinned[0].body)}${c.pinned.length > 1 ? ` <span class="dim">+${c.pinned.length - 1}</span>` : ''}</button>` : '';
  const dmUn = ext().dm_unread;
  return `<div class="chatbox ${dock ? 'dock' : ''}">
    <div class="chathead"><h3>League chat</h3><span class="grow"></span><button class="btn ghost sm" data-chatmode="dms">Messages${dmUn ? ` <span class="badge">${dmUn}</span>` : ''}</button></div>${pins}
    <div class="clist" id="clist">${c.more ? '<button class="btn ghost sm wide" data-older>Load older messages</button>' : ''}${items || '<p class="empty">Say something to the league.</p>'}</div>
    ${S.reply ? `<div class="creplybar"><span class="grow ell small">Replying to <b>${esc(S.reply.who)}</b>: ${esc(S.reply.body)}</span><button class="btn ghost sm" data-noreply aria-label="Cancel reply">✕</button></div>` : ''}
    <form class="ccompose" id="chatForm"><button type="button" class="btn ghost sm" data-poll title="Start a poll" aria-label="Start a poll">${ICON('<path d="M5 20V10M12 20V4M19 20v-7"/>')}</button>
      <input id="chatIn" name="body" placeholder="Message the league" autocomplete="off" maxlength="2000" enterkeyhint="send"><button class="btn go sm" aria-label="Send">${ICON('<path d="M4 12l16-8-6 16-2-7-8-1z"/>')}</button></form></div>`;
}
const sysIcon = k => ({ sign: '✍️', extend: '🖊', tag: '🏷', release: '✂️', trade: '🔁', rookie_draft: '🎓', commish: '⚖️', phase: '📅', champion: '🏆', join: '👋', claim: '👋', block: '🛒' }[k] || '📣');
function fmtBody(b) {
  let h = esc(b);
  members().forEach(m => { const t = esc('@' + m.team); if (h.includes(t)) h = h.split(t).join(`<span class="mention ${m.user_id === me() ? 'me' : ''}">${t}</span>`); });
  h = h.replace(/@everyone/g, '<span class="mention me">@everyone</span>');
  h = h.replace(/(https?:\/\/[^\s<]+)/g, '<a href="$1" target="_blank" rel="noopener">$1</a>');
  return h;
}
function reactRow(m) {
  const r = m.reactions || {}; const keys = Object.keys(r); if (!keys.length) return '';
  return `<div class="creacts">${keys.map(k => `<button class="creact ${r[k].includes(me()) ? 'on' : ''}" data-react="${m.id}" data-emoji="${k}">${k} <span>${r[k].length}</span></button>`).join('')}</div>`;
}
function pollHTML(m) {
  const opts = (m.data && m.data.options) || []; const p = m.poll || { counts: {}, voters: 0 }; const tot = p.voters || 0;
  return `<div class="poll"><b>📊 ${esc(m.body)}</b>${opts.map((o, i) => { const n = (p.counts || {})[i] || 0; const pct = tot ? Math.round(n / tot * 100) : 0;
    return `<button class="popt ${p.mine === i ? 'on' : ''}" data-vote="${m.id}" data-opt="${i}"><i style="width:${pct}%"></i><span class="grow">${esc(o)}</span><span class="small">${n}</span></button>`; }).join('')}<span class="tiny dim">${plural(tot, 'vote')}</span></div>`;
}
function scrollChat(force) { const el = document.getElementById('clist'); if (!el) return; const near = el.scrollHeight - el.scrollTop - el.clientHeight < 160; if (force || near) el.scrollTop = el.scrollHeight; }
function chatMenu(id) {
  const m = S.chat.messages.find(x => x.id === +id); if (!m) return;
  const canMod = m.user_id === me() || L().commissioner === me();
  const el = document.createElement('div'); el.className = 'modal';
  el.innerHTML = `<div class="card stack" style="max-width:360px"><div class="row" style="justify-content:space-between">${REACTS.map(r => `<button class="btn ghost" data-r="${r}" style="font-size:24px;padding:0 8px">${r}</button>`).join('')}</div>
    <div class="acc-list"><button data-a="reply">Reply</button>${m.kind !== 'system' && canMod ? `<button data-a="pin">${m.pinned ? 'Unpin' : 'Pin to top'}</button>` : ''}${m.kind !== 'system' ? '<button data-a="copy">Copy text</button>' : ''}${m.kind !== 'system' && canMod ? '<button data-a="del" class="bad">Delete</button>' : ''}</div></div>`;
  el.addEventListener('click', async e => {
    const r = e.target.closest('[data-r]'); const a = e.target.closest('[data-a]');
    if (r) { el.remove(); await react(m.id, r.dataset.r); return; }
    if (a) { el.remove(); const k = a.dataset.a;
      if (k === 'reply') { S.reply = { id: m.id, who: m.kind === 'system' ? 'League' : mem(m.user_id).team, body: m.kind === 'system' ? 'a transaction' : m.body.slice(0, 80) }; render(); const i = $('#chatIn'); if (i) i.focus(); }
      if (k === 'pin') await act(async () => { await rpc('chat_pin', { p_msg: m.id, p_on: !m.pinned }); await loadChat(); }, m.pinned ? 'Unpinned.' : 'Pinned.');
      if (k === 'copy') { try { await navigator.clipboard.writeText(m.body); toast('Copied.'); } catch (er) {} }
      if (k === 'del') await act(async () => { await rpc('chat_delete', { p_msg: m.id }); await loadChat(); }, 'Deleted.');
      return; }
    if (e.target === el) el.remove();
  });
  document.body.appendChild(el);
}
async function react(id, emoji) {
  const m = S.chat.messages.find(x => x.id === +id); if (m) { const r = m.reactions = m.reactions || {}; const arr = r[emoji] = r[emoji] || []; const i = arr.indexOf(me()); if (i >= 0) arr.splice(i, 1); else arr.push(me()); if (!arr.length) delete r[emoji]; render(); }
  try { await rpc('chat_react', { p_msg: +id, p_emoji: emoji }); } catch (e) { toast(e.message, true); }
}
function pollDialog() {
  const el = document.createElement('div'); el.className = 'modal';
  el.innerHTML = `<form class="card stack" id="pollForm"><div class="between"><h2>New poll</h2><button type="button" class="btn ghost sm" data-x>Cancel</button></div>
    <input name="q" placeholder="Ask the league something" maxlength="200" required>${[1, 2, 3, 4].map(i => `<input name="o${i}" placeholder="Option ${i}${i > 2 ? ' (optional)' : ''}" maxlength="60" ${i <= 2 ? 'required' : ''}>`).join('')}
    <button class="btn go">Post poll</button></form>`;
  el.addEventListener('click', e => { if (e.target === el || e.target.closest('[data-x]')) el.remove(); });
  el.addEventListener('submit', async e => { e.preventDefault(); e.stopPropagation(); const fd = Object.fromEntries(new FormData(e.target)); el.remove();
    await act(async () => { await rpc('chat_post', { p_league: S.lid, p_body: fd.q, p_poll: { options: [fd.o1, fd.o2, fd.o3, fd.o4].filter(Boolean) } }); await loadChat(); setTimeout(() => scrollChat(true), 30); }, 'Poll posted.'); });
  document.body.appendChild(el); el.querySelector('input').focus();
}

/* ---------- direct messages ---------- */
S.dms = null; S.dmPeople = null; S.dmThread = null;
function dmView(dock) {
  const back = `<button class="btn ghost sm" data-chatmode="league" aria-label="Back to league chat">‹ League chat</button>`;
  if (S.chatMode === 'dms') {
    if (!S.dms) { Promise.all([rpc('dm_threads'), rpc('dm_people')]).then(([t, p]) => { S.dms = t; S.dmPeople = p; render(); }).catch(e => { S.dms = []; S.dmPeople = []; toast(e.message, true); render(); }); return `<div class="chatbox ${dock ? 'dock' : ''}"><div class="chathead">${back}</div><div class="spin"></div></div>`; }
    const talked = new Set(S.dms.map(t => t.other));
    return `<div class="chatbox ${dock ? 'dock' : ''}"><div class="chathead">${back}<span class="grow"></span><h3>Messages</h3></div><div class="clist">
      ${S.dms.map(t => `<button class="dmrow" data-dm="${t.other}"><span class="acct">${esc((t.name || '?')[0].toUpperCase())}</span><div class="grow" style="min-width:0"><b class="ell" style="display:block">${esc(t.name || 'Someone')}</b><span class="small mute ell" style="display:block">${esc(t.last_body || '')}</span></div><span class="tiny dim">${agoS(t.last_at)}</span>${t.unread ? `<span class="badge">${t.unread}</span>` : ''}</button>`).join('')}
      ${(S.dmPeople || []).filter(p => !talked.has(p.user_id)).length ? `<div class="small mute" style="padding:12px 4px 4px">Start a conversation</div>${(S.dmPeople || []).filter(p => !talked.has(p.user_id)).map(p => `<button class="dmrow" data-dm="${p.user_id}"><span class="acct">${esc((p.name || '?')[0].toUpperCase())}</span><b class="grow ell">${esc(p.name)}</b></button>`).join('')}` : ''}
      ${!S.dms.length && !(S.dmPeople || []).length ? '<p class="empty">No one to message yet.</p>' : ''}</div></div>`;
  }
  const uid = S.chatMode.slice(3); const name = ((S.dmPeople || []).find(p => p.user_id === uid) || (S.dms || []).find(t => t.other === uid) || {}).name || 'Message';
  if (!S.dmThread || S.dmThread.uid !== uid) { rpc('dm_list', { p_with: uid }).then(r => { S.dmThread = { uid, msgs: r }; render(); scrollChat(true); }).catch(e => toast(e.message, true)); return `<div class="chatbox ${dock ? 'dock' : ''}"><div class="chathead"><button class="btn ghost sm" data-chatmode="dms">‹ Messages</button></div><div class="spin"></div></div>`; }
  return `<div class="chatbox ${dock ? 'dock' : ''}"><div class="chathead"><button class="btn ghost sm" data-chatmode="dms">‹ Messages</button><span class="grow"></span><h3 class="ell">${esc(name)}</h3></div>
    <div class="clist" id="clist">${S.dmThread.msgs.map(m => `<div class="dmb ${m.from_user === realMe() ? 'me' : ''}"><div>${fmtBody(m.body)}</div><span class="tiny dim">${agoS(m.created_at)}</span></div>`).join('') || '<p class="empty">Say hi.</p>'}</div>
    <form class="ccompose" id="dmForm"><input id="dmIn" placeholder="Message ${esc(name)}" autocomplete="off" maxlength="2000" enterkeyhint="send"><button class="btn go sm" aria-label="Send">${ICON('<path d="M4 12l16-8-6 16-2-7-8-1z"/>')}</button></form></div>`;
}

/* ---------- League tab: power rankings, awards, bracket ---------- */
function powerView() {
  if (!S.power || S.power.lid !== S.lid) { rpc('power_rankings', { p_league: S.lid }).then(r => { S.power = { lid: S.lid, rows: r }; render(); }).catch(e => { S.power = { lid: S.lid, rows: [], err: e.message }; render(); }); return '<div class="spin"></div>'; }
  return `<section class="card sec"><h3>Power rankings</h3><p class="small mute">Half all-play record (how you'd do against every team every week), 30% points scored, 20% roster value.</p>
    ${S.power.rows.map((r, i) => `<div class="rrow" style="cursor:default"><span class="num" style="width:24px;font-size:20px">${i + 1}</span>${teamAv(r.user_id, 36)}<div class="grow" style="min-width:0"><div class="nm ell">${esc(mem(r.user_id).team)}</div><div class="sub">${r.w}-${r.l} · all-play ${r.all_w}-${r.all_l} · ${f1(r.pf)} pts · value ${valTag(r.value)}</div></div><b class="num" style="font-size:20px">${r.score}</b></div>`).join('')}</section>`;
}
function awardsView() {
  const l = L(); const wk = Math.min(S.awk || (l.phase === 'season' ? l.week - 1 : l.reg_end), l.reg_end + 2);
  const key = S.lid + ':' + wk;
  if (wk < l.start_week) return '<p class="empty">Awards start after the first week is played.</p>';
  if (!S.awards[key]) { S.awards[key] = 'loading'; rpc('week_awards', { p_league: S.lid, p_week: wk }).then(r => { S.awards[key] = r; render(); }).catch(() => { S.awards[key] = {}; render(); }); }
  const a = S.awards[key]; const pick = `<div class="row"><button class="btn sm" data-awk="${wk - 1}" ${wk <= l.start_week ? 'disabled' : ''}>‹</button><b class="num" style="font-size:19px">Week ${wk}</b><button class="btn sm" data-awk="${wk + 1}" ${wk >= (l.phase === 'season' ? l.week - 1 : l.reg_end + 2) ? 'disabled' : ''}>›</button></div>`;
  if (a === 'loading') return pick + '<div class="spin"></div>';
  if (!a || !a.high || !a.high.pts) return `<div class="stack">${pick}<p class="empty">No scores for week ${wk} yet.</p></div>`;
  const pn = id => esc((S.P.get(id) || {}).name || 'a player');
  const tm = id => `<b>${esc(mem(id).team)}</b>`;
  const items = [
    ['🔥', 'Top score', a.high && `${tm(a.high.user_id)} put up ${f1(a.high.pts)}`],
    ['🧊', 'Lowest score', a.low && `${tm(a.low.user_id)} managed ${f1(a.low.pts)}`],
    ['💥', 'Biggest blowout', a.blowout && a.blowout.margin > 0 && `${tm(a.blowout.user_id)} beat ${tm(a.blowout.other)} by ${f1(a.blowout.margin)}`],
    ['😬', 'Closest game', a.closest && `${tm(a.closest.user_id)} edged ${tm(a.closest.other)} by ${f1(a.closest.margin)}`],
    ['🍀', 'Tough luck', a.unlucky && `${tm(a.unlucky.user_id)} scored ${f1(a.unlucky.pts)} and still lost`],
    ['⭐', 'Best start', a.best_start && `${pn(a.best_start.player_id)} scored ${f1(a.best_start.pts)} for ${tm(a.best_start.user_id)}`],
    ['🪑', 'Bench king', a.bench_king && `${pn(a.bench_king.player_id)} scored ${f1(a.bench_king.pts)} on ${tm(a.bench_king.user_id)}'s bench`],
    ['📉', 'Points left on the bench', a.left_on_bench && `${tm(a.left_on_bench.user_id)} sat ${f1(a.left_on_bench.pts)} points`]].filter(x => x[2]);
  return `<div class="stack">${pick}<section class="card sec"><h3>Week ${wk} awards</h3>${items.map(([i, t, d]) => `<div class="award"><span class="aw-ic">${i}</span><div><div class="small mute">${t}</div><div>${d}</div></div></div>`).join('')}
    <button class="btn sm" data-shareawards="${wk}">Post to league chat</button></section></div>`;
}
function bracketView() {
  const l = L(); const weeks = l.reg_end <= 15 ? [l.reg_end + 1, l.reg_end + 2] : [];
  if (!weeks.length) return '<p class="empty">This league has no playoff weeks.</p>';
  if (!S.bracket || S.bracket.lid !== S.lid) { S.bracket = { lid: S.lid, w: {} };
    weeks.forEach(w => rpc('week_view', { p_league: S.lid, p_week: w }).then(r => { S.bracket.w[w] = r; render(); }).catch(() => { S.bracket.w[w] = { matchups: [] }; render(); })); }
  const seeds = (S.snap.standings || []).slice(0, 4);
  const mm = (m, label) => `<div class="bm"><div class="tiny mute">${label}</div>${[['home', 'home_pts'], ['away', 'away_pts']].map(([s, p]) => `<div class="bt ${m[p] > m[s === 'home' ? 'away_pts' : 'home_pts'] && (S.bracket.w[weeks[0]] || {}).final ? 'win' : ''}">${teamAv(m[s], 24)}<span class="grow ell">${esc(mem(m[s]).team)}</span><b class="num">${f1(m[p])}</b></div>`).join('')}</div>`;
  const col = (w, title) => { const v = S.bracket.w[w]; if (!v) return `<div class="bcol"><h3>${title}</h3><div class="spin"></div></div>`;
    const ps = (v.matchups || []).filter(m => m.kind); return `<div class="bcol"><h3>${title}</h3><span class="tiny mute">Week ${w}</span>${ps.length ? ps.map(m => mm(m, { semi: 'Semifinal', final: 'Championship', third: 'Third place' }[m.kind] || '')).join('') : '<p class="small dim">Set when the regular season ends.</p>'}</div>`; };
  return `<div class="stack"><section class="card sec"><h3>Playoff seeds</h3><p class="small mute">Top 4 after week ${l.reg_end} make it. 1 plays 4, 2 plays 3.</p>
    ${seeds.map((s, i) => `<div class="rrow" style="cursor:default;min-height:48px"><span class="num" style="width:22px">${i + 1}</span>${teamAv(s.user_id, 30)}<span class="grow ell">${esc(mem(s.user_id).team)}</span><span class="small mute">${s.w}-${s.l}</span></div>`).join('')}</section>
    <div class="bracket">${col(weeks[0], 'Semifinals')}${col(weeks[1], 'Finals')}</div></div>`;
}

/* ---------- commissioner extras: dues, IR/taxi sizes; co-owners for everyone ---------- */
const _commishView = commishView;
commishView = function () {
  const e = ext(); const l = L();
  return _commishView() + `<section class="card sec"><h3>League dues</h3><div class="row"><label class="small mute">Dues per team ($)</label><input id="duesAmt" type="number" min="0" step="5" value="${e.dues || 0}" style="width:120px"><button class="btn sm" data-setdues>Save</button></div>
    ${e.dues ? members().map(m => `<label class="check"><input type="checkbox" data-paid="${m.user_id}" ${(e.teams[m.user_id] || {}).dues_paid ? 'checked' : ''}> ${esc(m.team)}</label>`).join('') : '<p class="small dim">Set an amount to track who has paid. Money is handled outside the app.</p>'}</section>
    <section class="card sec"><h3>Roster extras</h3><div class="row"><label class="small mute">IR spots</label><input id="irN" type="number" min="0" max="5" value="${e.ir_slots ?? 2}" style="width:80px"><label class="small mute">Taxi spots</label><input id="taxiN" type="number" min="0" max="6" value="${e.taxi_slots ?? 3}" style="width:80px"><button class="btn sm" data-setextras>Save</button></div></section>`;
};
const _leagueHome = leagueHome;
leagueHome = function () {
  const e = ext(); const t = e.teams[me()] || {}; const co = t.co || [];
  const dues = e.dues ? `<section class="card sec"><div class="between"><h3>Dues</h3><span class="small mute">$${e.dues} per team</span></div><div class="row">${members().map(m => `<span class="chip ${(e.teams[m.user_id] || {}).dues_paid ? 'on' : ''}">${(e.teams[m.user_id] || {}).dues_paid ? '✓' : '·'} ${esc(m.team)}</span>`).join('')}</div></section>` : '';
  const coown = `<section class="card sec"><h3>Co-owners</h3><p class="small mute">Let a friend help run your team. They get their own login and can do everything you can for this team.</p>
    ${co.length ? co.map(c => `<div class="between small"><span>${esc(c.name)}</span><button class="btn ghost sm" data-uncoown="${c.user_id}">Remove</button></div>`).join('') : ''}
    <div class="row">${t.co_code ? `<span class="code" style="font-size:22px">${esc(t.co_code)}</span><span class="small mute">Give this code to your co-owner. It works once.</span>` : '<button class="btn sm" data-cocode>Make a co-owner code</button>'}</div></section>`;
  return _leagueHome() + dues + coown;
};

/* ---------- events ---------- */
document.addEventListener('click', async e => {
  const t = e.target; let el;
  if ((el = t.closest('[data-mseg]'))) { e.stopImmediatePropagation(); S.mseg = el.dataset.mseg; render(); return; }
  if ((el = t.closest('[data-tview]'))) { e.stopImmediatePropagation(); S.teamView = el.dataset.tview; S.pickSlot = null; render(); return; }
  if ((el = t.closest('[data-pseg]'))) { e.stopImmediatePropagation(); S.pseg = el.dataset.pseg; render(); return; }
  if ((el = t.closest('[data-teamlook]'))) { e.stopImmediatePropagation(); teamLookDialog(); return; }
  if ((el = t.closest('[data-setslot]'))) { e.stopImmediatePropagation(); const pid = el.dataset.setslot, to = el.dataset.slotto; closeCard();
    await act(async () => { await rpc('set_slot', { p_league: S.lid, p_player: pid, p_slot: to }); await loadSnap(); if (S.wv) await loadWeek(); }, to === 'active' ? 'Activated.' : to === 'ir' ? 'Moved to IR.' : 'Moved to the taxi squad.'); return; }
  if ((el = t.closest('[data-blockon]'))) { e.stopImmediatePropagation(); const pid = el.dataset.blockon; const note = prompt('Add a note for the league (optional), e.g. "Looking for a RB"', '') ;
    if (note === null) return; await act(async () => { await rpc('set_trade_block', { p_league: S.lid, p_player: pid, p_on: true, p_note: note || null }); await loadExtras(); }, 'On the trade block.'); return; }
  if ((el = t.closest('[data-unblock]'))) { e.stopImmediatePropagation(); await act(async () => { await rpc('set_trade_block', { p_league: S.lid, p_player: el.dataset.unblock, p_on: false }); await loadExtras(); }, 'Off the trade block.'); return; }
  if ((el = t.closest('[data-blockadd]'))) { e.stopImmediatePropagation(); const opts = mine().map(c => S.P.get(c.player_id)).filter(Boolean).filter(p => !ext().block.some(b => b.player_id === p.id));
    const d = document.createElement('div'); d.className = 'modal'; d.innerHTML = `<div class="card stack"><div class="between"><h2>Trade block</h2><button class="btn ghost sm" data-x>Close</button></div><div class="list">${opts.map(p => `<button class="pl" data-blockon="${p.id}">${logo(p.nfl_team)}<span class="grow"><span class="nm">${esc(p.name)}</span><span class="sub">${posTag(p.pos)} ${p.nfl_team}</span></span></button>`).join('')}</div></div>`;
    d.addEventListener('click', ev => { if (ev.target === d || ev.target.closest('[data-x]') || ev.target.closest('[data-blockon]')) setTimeout(() => d.remove(), 0); }); document.body.appendChild(d); return; }
  if ((el = t.closest('[data-interest]'))) { e.stopImmediatePropagation(); await act(async () => { await rpc('show_interest', { p_league: S.lid, p_player: el.dataset.interest }); await loadExtras(); }, 'Their owner will see you’re interested.'); return; }
  if ((el = t.closest('[data-nick]'))) { e.stopImmediatePropagation(); const pid = el.dataset.nick; const n = prompt('Nickname (only you see it). Leave empty to remove.', nick(pid) || ''); if (n === null) return;
    await act(async () => { await rpc('set_nickname', { p_league: S.lid, p_player: pid, p_nick: n }); await loadExtras(); }, n ? 'Nickname saved.' : 'Nickname removed.'); return; }
  if ((el = t.closest('[data-counter]'))) { e.stopImmediatePropagation(); const tr = (S.snap.trades || []).find(x => x.id === el.dataset.counter); if (!tr) return;
    S.trade = { to: tr.proposer, give: [...tr.get_players], get: [...tr.give_players], gp: [...(tr.get_picks || [])], tp: [...(tr.give_picks || [])], gc: tr.get_cap || 0, tc: tr.give_cap || 0, note: '', counterOf: tr.id }; render(); window.scrollTo(0, 0); toast('Change the offer, then send it. Their original offer is declined when you do.'); return; }
  if ((el = t.closest('[data-chatmode]'))) { e.stopImmediatePropagation(); S.chatMode = el.dataset.chatmode; if (S.chatMode === 'dms') { S.dms = null; } render(); scrollChat(true); return; }
  if ((el = t.closest('[data-dm]'))) { e.stopImmediatePropagation(); S.chatMode = 'dm:' + el.dataset.dm; S.dmThread = null; render(); return; }
  if ((el = t.closest('[data-cmenu]'))) { e.stopImmediatePropagation(); chatMenu(el.dataset.cmenu); return; }
  if ((el = t.closest('[data-react]'))) { e.stopImmediatePropagation(); await react(el.dataset.react, el.dataset.emoji); return; }
  if ((el = t.closest('[data-vote]'))) { e.stopImmediatePropagation(); await act(async () => { await rpc('chat_vote', { p_msg: +el.dataset.vote, p_opt: +el.dataset.opt }); await loadChat(); }); return; }
  if ((el = t.closest('[data-poll]'))) { e.stopImmediatePropagation(); pollDialog(); return; }
  if ((el = t.closest('[data-noreply]'))) { e.stopImmediatePropagation(); S.reply = null; render(); return; }
  if ((el = t.closest('[data-older]'))) { e.stopImmediatePropagation(); const c = $('#clist'); const h = c ? c.scrollHeight : 0; await loadChat(true); render(); const c2 = $('#clist'); if (c2) c2.scrollTop = c2.scrollHeight - h; return; }
  if ((el = t.closest('[data-showpins]'))) { e.stopImmediatePropagation(); const d = document.createElement('div'); d.className = 'modal'; d.innerHTML = `<div class="card stack"><div class="between"><h2>Pinned</h2><button class="btn ghost sm" data-x>Close</button></div>${S.chat.pinned.map(p => `<div class="small" style="padding:8px 0;border-bottom:1px solid var(--row)"><b>${esc((mem(p.user_id) || {}).team || '')}</b>: ${fmtBody(p.body)}</div>`).join('')}</div>`; d.addEventListener('click', ev => { if (ev.target === d || ev.target.closest('[data-x]')) d.remove(); }); document.body.appendChild(d); return; }
  if ((el = t.closest('[data-awk]'))) { e.stopImmediatePropagation(); S.awk = +el.dataset.awk; render(); return; }
  if ((el = t.closest('[data-shareawards]'))) { e.stopImmediatePropagation(); const wk = el.dataset.shareawards; const txt = [...document.querySelectorAll('.award')].map(a => a.innerText.replace(/\n+/g, ': ')).join('\n');
    await act(async () => { await rpc('chat_post', { p_league: S.lid, p_body: `🏅 Week ${wk} awards\n` + txt }); S.chat = null; }, 'Posted to league chat.'); return; }
  if ((el = t.closest('[data-setdues]'))) { e.stopImmediatePropagation(); await act(async () => { await rpc('set_dues', { p_league: S.lid, p_amount: Number($('#duesAmt').value) || 0 }); await loadExtras(); }, 'Dues saved.'); return; }
  if ((el = t.closest('[data-setextras]'))) { e.stopImmediatePropagation(); await act(async () => { await rpc('league_settings_extra', { p_league: S.lid, p_ir: Number($('#irN').value), p_taxi: Number($('#taxiN').value) }); await loadExtras(); }, 'Saved.'); return; }
  if ((el = t.closest('[data-cocode]'))) { e.stopImmediatePropagation(); await act(async () => { await rpc('coowner_code', { p_league: S.lid }); await loadExtras(); }, 'Code made.'); return; }
  if ((el = t.closest('[data-uncoown]'))) { e.stopImmediatePropagation(); await act(async () => { await rpc('remove_coowner', { p_league: S.lid, p_user: el.dataset.uncoown }); await loadExtras(); }, 'Co-owner removed.'); return; }
}, true);
document.addEventListener('change', async e => {
  if (e.target.dataset && e.target.dataset.paid) { e.stopImmediatePropagation(); await act(async () => { await rpc('mark_dues', { p_league: S.lid, p_user: e.target.dataset.paid, p_paid: e.target.checked }); await loadExtras(); }); }
  if (e.target.id === 'texp' && S.trade) { e.stopImmediatePropagation(); S.trade.exp = Number(e.target.value); }
}, true);
document.addEventListener('submit', async e => {
  const f = e.target;
  if (f.id === 'chatForm') { e.preventDefault(); e.stopImmediatePropagation(); const i = $('#chatIn'); const body = i.value.trim(); if (!body) return; i.value = '';
    const reply = S.reply && S.reply.id; S.reply = null;
    try { await rpc('chat_post', { p_league: S.lid, p_body: body, p_reply_to: reply || null }); await loadChat(); render(); scrollChat(true); markRead(); const i2 = $('#chatIn'); if (i2) i2.focus(); } catch (er) { toast(er.message, true); i.value = body; } }
  if (f.id === 'dmForm') { e.preventDefault(); e.stopImmediatePropagation(); const i = $('#dmIn'); const body = i.value.trim(); if (!body) return; i.value = ''; const uid = S.chatMode.slice(3);
    try { await rpcRaw('dm_send', { p_to: uid, p_body: body }); S.dmThread.msgs = await rpcRaw('dm_list', { p_with: uid }); render(); scrollChat(true); const i2 = $('#dmIn'); if (i2) i2.focus(); } catch (er) { toast(er.message, true); } }
  if (f.id === 'coForm') { e.preventDefault(); e.stopImmediatePropagation(); const fd = Object.fromEntries(new FormData(f));
    await act(async () => { const r = await rpcRaw('join_as_coowner', { p_code: fd.code }); await loadLeagues(); location.hash = `#/l/${r.league_id}/matchup`; return r; }, r => 'You now help run ' + r.team + '.'); }
}, true);
// DMs are personal: they always go out as you, never as a mock team
const ASME2 = new Set(['dm_send', 'dm_list', 'dm_threads', 'dm_people', 'join_as_coowner', 'my_leagues', 'own_start', 'trending']);
const _hook = window.rpcHook;
window.rpcHook = (fn, args) => ASME2.has(fn) ? rpcRaw(fn, args) : _hook(fn, args);

/* ---------- co-owned teams: open the league as that team ---------- */
const _loadLeagues = loadLeagues;
loadLeagues = async function () {
  try { const r = await rpcRaw('my_leagues', {}); S.leagues = r.map(x => ({ ...x, team: x.team + (x.co_of ? ' (co-owner)' : '') })); }
  catch (e) { await _loadLeagues(); }
};
const _openLeague = openLeague;
openLeague = async function (lid, tab) {
  if (S.lid !== lid) { S.ext = null; S.chat = null; S.power = null; S.bracket = null; S.trend = null; S.coLid = null; S.chatMode = 'league'; S.reply = null; }
  const lg = (S.leagues || []).find(x => x.id === lid);
  if (lg && lg.co_of) { S.actAs = lg.co_of; S.actLid = lid; S.coLid = lid; }
  if (tab === 'lineup' || tab === 'roster') { S.teamView = tab; tab = 'team'; }
  return _openLeague(lid, tab);
};
const _hook2 = window.rpcHook;
window.rpcHook = (fn, args) => {
  if (S.coLid && S.coLid === S.lid && S.actAs && !ASME.has(fn) && !ASME2.has(fn) && !fn.startsWith('commish_')) return rpcRaw('mock_call', { p_league: S.lid, p_as: S.actAs, p_fn: fn, p_args: args || {} });
  return _hook2(fn, args);
};
// home: join as co-owner
const _homeView2 = homeView;
homeView = function () {
  const h = _homeView2(); if (!S.leagues) return h;
  return h.replace('<div class="grid g2">', `<section class="card stack"><h2>Co-own a team</h2><p class="small mute">A friend can make a co-owner code from their League tab.</p><form id="coForm" class="row"><input name="code" maxlength="6" placeholder="Co-owner code" style="flex:1;min-width:140px;text-transform:uppercase" required><button class="btn go">Join</button></form></section><div class="grid g2">`);
};

/* ---------- live refresh for chat ---------- */
let chatPolling = false;
setInterval(async () => {
  if (!sess || !S.lid || !S.snap || chatPolling || document.hidden) return;
  const visible = wide() || S.tab === 'chat';
  const typing = document.activeElement && document.activeElement.id && !['chatIn', 'dmIn'].includes(document.activeElement.id) && /INPUT|SELECT|TEXTAREA/.test(document.activeElement.tagName);
  chatPolling = true;
  try {
    if (visible && S.chatMode === 'league' && S.chat && S.chat.lid === S.lid) {
      const before = JSON.stringify(S.chat.messages.slice(-30).map(m => [m.id, m.reactions, m.poll, m.pinned, m.deleted]));
      await loadChat();
      if (JSON.stringify(S.chat.messages.slice(-30).map(m => [m.id, m.reactions, m.poll, m.pinned, m.deleted])) !== before && !typing) { const inp = $('#chatIn'); const v = inp && inp.value; render(); const i2 = $('#chatIn'); if (i2 && v) i2.value = v; scrollChat(false); markRead(); }
    } else if (visible && S.chatMode.startsWith('dm:') && S.dmThread) {
      const n = S.dmThread.msgs.length; S.dmThread.msgs = await rpcRaw('dm_list', { p_with: S.chatMode.slice(3) });
      if (S.dmThread.msgs.length !== n && !typing) { const inp = $('#dmIn'); const v = inp && inp.value; render(); const i2 = $('#dmIn'); if (i2 && v) i2.value = v; scrollChat(false); }
    } else if (Date.now() - (S.extAt || 0) > 20000) { S.extAt = Date.now(); const u0 = ext().unread + ext().dm_unread; await loadExtras(); if (ext().unread + ext().dm_unread !== u0 && !typing) render(); }
  } catch (er) {} finally { chatPolling = false; }
}, 4000);
addEventListener('resize', () => { if (S.lid && S.snap) render(); });
// mark read when the chat tab opens
document.addEventListener('click', e => { const el = e.target.closest('[data-tab="chat"]'); if (el) setTimeout(() => { scrollChat(true); markRead(); }, 50); });

boot();
