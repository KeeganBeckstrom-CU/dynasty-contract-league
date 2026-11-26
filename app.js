/* Dynasty Contract League — front end. All rules are enforced by the database; this file only displays and asks. */
const CFG = { url: 'https://ttriyoxliyoyeyigadqj.supabase.co', key: 'sb_publishable_LEhrbN4vH63kC4HYaaQ3_w_wLllCaUk' };
const SKEY = 'dcl-session-v2';
const SLOTS = ['QB','RB1','RB2','WR1','WR2','TE','FLEX1','FLEX2','SF'];
const SLOT_LABEL = { QB:'QB', RB1:'RB', RB2:'RB', WR1:'WR', WR2:'WR', TE:'TE', FLEX1:'FLEX', FLEX2:'FLEX', SF:'SF' };
const slotOk = (s, pos) => s === 'QB' ? pos === 'QB' : s.startsWith('RB') ? pos === 'RB' : s.startsWith('WR') ? pos === 'WR' : s === 'TE' ? pos === 'TE'
  : s.startsWith('FLEX') ? ['RB','WR','TE'].includes(pos) : s === 'SF';
const PHASE = { setup: 'Filling up', draft: 'Draft', season: 'Season', fa: 'Free agency' };
const TIMERS = [[30,'30 sec'],[60,'1 min'],[120,'2 min'],[300,'5 min'],[3600,'1 hour'],[28800,'8 hours'],[86400,'24 hours'],[0,'No clock']];

/* ---------- tiny helpers ---------- */
const $ = s => document.querySelector(s);
const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;' })[c]);
const fm = n => '$' + Math.round(n || 0).toLocaleString('en-US');
const f1 = n => n == null ? '–' : (Math.round(n * 10) / 10).toFixed(1);
const hash = s => { let h = 7; for (const c of String(s)) h = (h * 31 + c.charCodeAt(0)) % 100003; return h; };
const pick = (arr, seed) => arr[hash(seed) % arr.length];
const plural = (n, w) => n + ' ' + w + (n === 1 ? '' : 's');
const logo = (t, cls = '') => TEAMS[t] ? `<img class="logo ${cls}" alt="" src="logos/${t}.png" loading="lazy">` : `<span class="logo ${cls}"></span>`;
const posTag = p => `<span class="pos ${p}">${p}</span>`;
const sleep = ms => new Promise(r => setTimeout(r, ms));

/* ---------- api ---------- */
let sess = null; try { sess = JSON.parse(localStorage.getItem(SKEY) || 'null'); } catch (e) {}
const saveSess = s => { sess = s; try { s ? localStorage.setItem(SKEY, JSON.stringify(s)) : localStorage.removeItem(SKEY); } catch (e) {} };
async function http(path, { method = 'GET', body, auth = true } = {}, retry = true) {
  const headers = { apikey: CFG.key, 'Content-Type': 'application/json' };
  if (auth && sess) headers.Authorization = 'Bearer ' + sess.access_token;
  let r;
  try { r = await fetch(CFG.url + path, { method, headers, body: body ? JSON.stringify(body) : undefined }); }
  catch (e) { throw new Error('Can’t reach the server. Check your connection.'); }
  const txt = await r.text(); let j = null; try { j = txt ? JSON.parse(txt) : null; } catch (e) {}
  if (r.status === 401 && auth && sess && retry) { if (await refresh()) return http(path, { method, body, auth }, false); saveSess(null); render(); throw new Error('Please sign in again.'); }
  if (!r.ok) {
    let m = (j && (j.message || j.msg || j.error_description || j.error)) || ('Something went wrong (' + r.status + ')');
    if (/JWT expired/i.test(m) && retry && await refresh()) return http(path, { method, body, auth }, false);
    if (/Invalid login credentials/i.test(m)) m = 'Wrong email or password.';
    if (/Email not confirmed/i.test(m)) m = 'Confirm your email first. Check your inbox for the link.';
    throw new Error(m);
  }
  return j;
}
const rpc = (fn, args) => http('/rest/v1/rpc/' + fn, { method: 'POST', body: args || {} });
const get = path => http('/rest/v1/' + path);
async function refresh() {
  if (!sess || !sess.refresh_token) return false;
  try {
    const r = await fetch(CFG.url + '/auth/v1/token?grant_type=refresh_token', { method: 'POST', headers: { apikey: CFG.key, 'Content-Type': 'application/json' }, body: JSON.stringify({ refresh_token: sess.refresh_token }) });
    if (!r.ok) return false; const j = await r.json();
    saveSess({ access_token: j.access_token, refresh_token: j.refresh_token, user: j.user }); return true;
  } catch (e) { return false; }
}
const me = () => sess && sess.user && sess.user.id;

/* ---------- state ---------- */
const S = {
  leagues: null, lid: null, snap: null, off: 0, tab: null, P: new Map(), A: new Map(), talks: new Map(),
  week: null, wv: null, sel: null, yrs: 3, amt: null, q: '', pos: 'All', who: 'fa',
  ed: null, pickSlot: null, trade: null, teamOpen: null, busy: false, msg: null, modal: null, authMode: 'in', expiring: null
};
const L = () => S.snap && S.snap.league;
const members = () => (S.snap && S.snap.members) || [];
const mem = uid => members().find(m => m.user_id === uid) || { team: 'Unknown', name: '' };
const contracts = () => (S.snap && S.snap.contracts) || [];
const owner = pid => contracts().find(c => c.player_id === pid);
const mine = () => contracts().filter(c => c.user_id === me());
const deadOf = uid => ((S.snap && S.snap.dead) || []).filter(d => d.user_id === uid);
const capUsed = uid => (members().find(m => m.user_id === uid) || {}).cap_used || 0;
const nowS = () => new Date(Date.now() + S.off);

/* pricing: same numbers the database uses */
function askOf(pid, y, mark = 1) {
  const a = S.A.get(pid), l = L(); if (!a || !l) return null;
  return Math.min(l.max_salary, Math.max(l.min_salary, Math.round(a['b' + y] * l.cap / 1000 * mark)));
}

/* agent lines from the Negotiation Room */
const LINES = {
  sign: ["Done. He's thrilled, let's get the paperwork in.", "You've got a deal. He wanted to be here.", "That works. Pleasure doing business."],
  signFirst: ["First offer and you met his number. He signs right now.", "That's his number. No reason to keep talking, he's in."],
  close: ["You're close enough. He'll take it.", "He was hoping for a little more, but he'll sign."],
  counter: ["He likes the interest, but he's looking for {c}.", "We're in the neighborhood. He'd sign at {c}.", "Respectful offer. Get to {c} and we're done."],
  Lowball: ["That's light. He's bumping his number to {c}.", "Come on. That costs you, he's at {c} now."],
  Disrespectful: ["That's disrespectful. His price just went up to {c}.", "He took that personally. New number: {c}."],
  Insulting: ["Are you serious? That's an insult. He wants {c} now.", "He laughed and hung up. When he calls back, it's {c}."],
  walk: ["We're done here. He won't talk to you again until the next window.", "He's taking his talents elsewhere. Try again next window."],
  tag: ["He's not happy about the tag, but he'll play under it.", "Tagged. One year, and he'll be watching the market."]
};
function agentLine(h) {
  const seed = (h.t || '') + h.a;
  if (h.tag) return pick(LINES.tag, seed);
  if (h.k === 'ok') return (h.take ? 'You took his counter. ' : '') + pick(LINES[h.line] || LINES.sign, seed);
  if (h.k === 'counter') return pick(LINES.counter, seed).replace('{c}', fm(h.c));
  if (h.k === 'low') return pick(LINES[h.tier], seed).replace('{c}', fm(h.c));
  if (h.k === 'walk') return h.tier + '. ' + pick(LINES.walk, seed);
  return '';
}

/* ---------- loading ---------- */
const PKEY = 'dcl-players-v1';
async function fetchPlayers() {
  const [ps, as] = await Promise.all([
    get('players?select=id,name,pos,nfl_team,age,jersey,status,ppg,games,ppg_prev,games_prev&limit=2000'),
    get('player_asks?select=player_id,b1,b2,b3,b4,b5&limit=2000')
  ]);
  S.P = new Map(ps.map(p => [p.id, p])); S.A = new Map(as.map(a => [a.player_id, a]));
  try { localStorage.setItem(PKEY, JSON.stringify({ at: Date.now(), ps, as })); } catch (e) {}
}
async function loadPlayers() {
  if (S.P.size) return;
  let c = null; try { c = JSON.parse(localStorage.getItem(PKEY) || 'null'); } catch (e) {}
  if (c && c.ps && c.ps.length) {
    S.P = new Map(c.ps.map(p => [p.id, p])); S.A = new Map(c.as.map(a => [a.player_id, a]));
    if (Date.now() - c.at > 6 * 3600e3) fetchPlayers().then(render).catch(() => {});
    return;
  }
  await fetchPlayers();
}
async function loadLeagues() {
  const rows = await get('league_members?select=team_name,leagues(id,name,season,phase,join_code,team_count,champion)&user_id=eq.' + me());
  S.leagues = rows.filter(r => r.leagues).map(r => ({ team: r.team_name, ...r.leagues }));
}
async function loadSnap() {
  const t0 = Date.now();
  const s = await rpc('league_snapshot', { p_league: S.lid });
  S.off = new Date(s.now).getTime() - (t0 + Date.now()) / 2;
  S.snap = s;
  if (S.week == null) S.week = s.league.week;
}
async function loadTalks() {
  const l = L(); if (!l) return;
  const rows = await get(`negotiations?select=*&league_id=eq.${S.lid}&user_id=eq.${me()}&season=eq.${l.season}&phase=eq.${l.phase}`);
  S.talks = new Map(rows.map(r => [r.player_id, r]));
}
async function loadWeek() {
  const l = L(); if (!l || l.phase === 'setup' || l.phase === 'draft') { S.wv = null; return; }
  S.wv = await rpc('week_view', { p_league: S.lid, p_week: S.week });
  S.ed = null; S.pickSlot = null;
}

/* ---------- routing ---------- */
function tabsFor(l) {
  const all = [['matchup','Matchup','◉'],['lineup','Lineup','☰'],['draft','Draft','⏱'],['roster','Roster','▤'],['players','Players','⌕'],['trades','Trades','⇄'],['league','League','★']];
  const on = { setup: ['league','players'], draft: ['draft','roster','players','league'], season: ['matchup','lineup','roster','players','trades','league'], fa: ['roster','players','trades','matchup','league'] }[l.phase];
  return all.filter(t => on.includes(t[0]));
}
function readHash() {
  const m = location.hash.match(/^#\/l\/([0-9a-f-]{36})(?:\/(\w+))?/);
  return m ? { lid: m[1], tab: m[2] } : null;
}
async function openLeague(lid, tab) {
  if (S.lid !== lid) { S.lid = lid; S.snap = null; S.wv = null; S.week = null; S.sel = null; S.talks = new Map(); S.trade = null; }
  render();
  try {
    await loadPlayers(); await loadSnap();
    const tabs = tabsFor(L()).map(t => t[0]);
    S.tab = tabs.includes(tab) ? tab : tabs[0];
    await Promise.all([loadTalks(), loadWeek()]);
  } catch (e) { toast(e.message, true); S.lid = null; location.hash = ''; }
  setHash(); render();
}
function setHash() { const h = S.lid ? `#/l/${S.lid}/${S.tab}` : ''; if (location.hash !== h) history.replaceState(null, '', h || location.pathname); }
async function goHome() { S.lid = null; S.snap = null; setHash(); render(); try { await loadLeagues(); } catch (e) { toast(e.message, true); } render(); }

/* ---------- ui feedback ---------- */
let toastT;
function toast(text, bad) { S.msg = { text, bad }; clearTimeout(toastT); toastT = setTimeout(() => { S.msg = null; paintToast(); }, 4200); paintToast(); }
function paintToast() { let el = $('#toast'); if (!S.msg) { if (el) el.remove(); return; } if (!el) { el = document.createElement('div'); el.id = 'toast'; document.body.appendChild(el); } el.className = 'toast' + (S.msg.bad ? ' bad' : ''); el.textContent = S.msg.text; }
function ask(title, body, okText = 'Confirm', danger = false) {
  return new Promise(res => {
    const el = document.createElement('div'); el.className = 'modal';
    el.innerHTML = `<div class="card stack"><h2>${esc(title)}</h2><p class="mute">${body}</p><div class="row" style="justify-content:flex-end"><button class="btn ghost" data-x="0">Cancel</button><button class="btn ${danger ? 'bad' : 'go'}" data-x="1">${esc(okText)}</button></div></div>`;
    el.addEventListener('click', e => { const b = e.target.closest('[data-x]'); if (b || e.target === el) { el.remove(); res(!!(b && b.dataset.x === '1')); } });
    document.body.appendChild(el);
  });
}
async function act(fn, okMsg) {
  if (S.busy) return; S.busy = true; render();
  try { const r = await fn(); if (okMsg) toast(typeof okMsg === 'function' ? okMsg(r) : okMsg); return r; }
  catch (e) { toast(e.message, true); }
  finally { S.busy = false; render(); }
}

/* ---------- shell ---------- */
function render() {
  const app = $('#app'); const keep = document.activeElement && document.activeElement.id; const caret = keep && document.activeElement.selectionStart;
  if (!sess) app.innerHTML = authView();
  else if (!S.lid) app.innerHTML = topBar() + `<main>${homeView()}</main>`;
  else if (!S.snap) app.innerHTML = topBar() + '<main><div class="spin"></div></main>';
  else app.innerHTML = topBar() + navBar() + `<main>${leagueView()}</main>`;
  if (keep) { const el = document.getElementById(keep); if (el) { el.focus(); try { if (caret != null) el.setSelectionRange(caret, caret); } catch (e) {} } }
  tickClock();
}
function topBar() {
  const l = L();
  const left = l ? `<div class="lg"><b>${esc(l.name)}</b><span>${PHASE[l.phase]} · ${l.season}${l.phase === 'season' || l.phase === 'fa' ? ' · Week ' + l.week : ''}</span></div>` : '<span class="brand-t">Dynasty Contract League</span>';
  return `<header class="top"><div class="brand" data-act="home"><span class="mark">◆</span></div>${left}<span class="grow"></span>
    ${l ? `<div class="stat" style="text-align:right"><span>Cap left</span><b class="num" style="font-size:22px">${fm(l.cap - capUsed(me()))}</b></div>` : ''}
    <button class="btn ghost sm" data-act="${l ? 'home' : 'signout'}">${l ? 'Leagues' : 'Sign out'}</button></header>`;
}
function navBar() {
  const l = L(); const live = S.wv && S.wv.games && S.wv.games.some(g => g.state === 'in');
  const inbox = (S.snap.trades || []).some(t => t.status === 'pending' && t.receiver === me());
  return `<nav class="tabs">${tabsFor(l).map(([k, v, ic]) => `<button data-tab="${k}" class="${S.tab === k ? 'on' : ''}"><span class="ic">${ic}</span>${v}${(k === 'matchup' && live) || (k === 'trades' && inbox) ? '<span class="dot"></span>' : ''}</button>`).join('')}</nav>`;
}

/* ---------- auth ---------- */
function authView() {
  const up = S.authMode === 'up';
  return `<main><section class="auth stack">
    <div class="row"><span class="mark bigmark">◆</span><div><h1>Dynasty Contract League</h1><p class="mute">Contracts, a $1,000 cap, and agents who remember how you treated them.</p></div></div>
    <div class="card stack">
      <div class="seg"><button data-auth="in" class="${up ? '' : 'on'}">Sign in</button><button data-auth="up" class="${up ? 'on' : ''}">Create account</button></div>
      <form id="authForm" class="stack">
        ${up ? '<label class="f"><span>Your name</span><input name="name" required maxlength="30" autocomplete="nickname"></label>' : ''}
        <label class="f"><span>Email</span><input name="email" type="email" required autocomplete="email"></label>
        <label class="f"><span>Password</span><input name="password" type="password" minlength="6" required autocomplete="${up ? 'new-password' : 'current-password'}"></label>
        <button class="btn go wide" ${S.busy ? 'disabled' : ''}>${up ? 'Create account' : 'Sign in'}</button>
      </form>
    </div></section></main>`;
}
async function authSubmit(fd) {
  if (S.authMode === 'up') {
    const redirect = location.origin + location.pathname;
    const s = await http('/auth/v1/signup?redirect_to=' + encodeURIComponent(redirect), { method: 'POST', auth: false, body: { email: fd.email, password: fd.password, data: { name: fd.name } } });
    if (!s.access_token) { S.authMode = 'in'; toast('Check your email and tap the confirm link, then sign in.'); return; }
    saveSess({ access_token: s.access_token, refresh_token: s.refresh_token, user: s.user });
  } else {
    const s = await http('/auth/v1/token?grant_type=password', { method: 'POST', auth: false, body: { email: fd.email, password: fd.password } });
    saveSess({ access_token: s.access_token, refresh_token: s.refresh_token, user: s.user });
  }
  await boot();
}

/* ---------- home ---------- */
function homeView() {
  if (!S.leagues) return '<div class="spin"></div>';
  const cards = S.leagues.map(l => `<button class="card pl" data-league="${l.id}" style="padding:16px">
      <span class="mark">◆</span><span class="grow"><span class="nm" style="font-size:17px">${esc(l.name)}</span>
      <span class="sub">${esc(l.team)} · ${PHASE[l.phase]} · ${l.season}</span></span>
      ${l.phase === 'setup' ? `<span class="chip">Code ${esc(l.join_code)}</span>` : `<span class="chip on">${PHASE[l.phase]}</span>`}</button>`).join('');
  return `<div class="stack">
    <section class="hero stack"><span class="up eyebrow">Your leagues</span><h1>Welcome back${sess.user.user_metadata && sess.user.user_metadata.name ? ', ' + esc(sess.user.user_metadata.name) : ''}.</h1>
      <div class="stack" style="gap:8px">${cards || '<p class="mute">You are not in a league yet. Start one or join with a code from a friend.</p>'}</div></section>
    <div class="grid g2">
      <section class="card stack"><h2>Start a league</h2>
        <form id="createForm" class="stack">
          <label class="f"><span>League name</span><input name="name" required maxlength="40" placeholder="The Cap Space"></label>
          <label class="f"><span>Your team name</span><input name="team" required maxlength="40" placeholder="My Team"></label>
          <div class="grid g3" style="gap:10px">
            <label class="f"><span>Teams</span><select name="teams">${[4,6,8,10,12,14,16].map(n => `<option ${n === 12 ? 'selected' : ''}>${n}</option>`).join('')}</select></label>
            <label class="f"><span>Pick clock</span><select name="clock">${TIMERS.map(([v, t]) => `<option value="${v}" ${v === 120 ? 'selected' : ''}>${t}</option>`).join('')}</select></label>
            <label class="f"><span>First week</span><select name="week">${Array.from({ length: 17 }, (_, i) => `<option ${i === 0 ? 'selected' : ''}>${i + 1}</option>`).join('')}</select></label>
          </div>
          <p class="small mute">$1,000 cap, 28-man rosters, 1 QB · 2 RB · 2 WR · 1 TE · 2 FLEX · 1 SF, 1.5 points per TE catch. If you draft after your first week has passed, the season starts with the next week.</p>
          <button class="btn go" ${S.busy ? 'disabled' : ''}>Create league</button>
        </form></section>
      <section class="card stack"><h2>Join a league</h2>
        <form id="joinForm" class="stack">
          <label class="f"><span>Join code</span><input name="code" required maxlength="6" placeholder="ABC123" style="text-transform:uppercase;letter-spacing:.2em;font-weight:700"></label>
          <label class="f"><span>Your team name</span><input name="team" required maxlength="40" placeholder="My Team"></label>
          <button class="btn go" ${S.busy ? 'disabled' : ''}>Join league</button>
        </form></section>
    </div></div>`;
}

/* ---------- league ---------- */
function leagueView() {
  const v = { matchup: matchupTab, lineup: lineupTab, draft: draftTab, roster: rosterTab, players: playersTab, trades: tradesTab, league: leagueTab }[S.tab];
  return v ? v() : '';
}
function gameOf(team) { return S.wv && (S.wv.games || []).find(g => g.home === team || g.away === team); }
function gameLine(team) {
  const g = gameOf(team); if (!g) return 'Bye';
  const opp = g.home === team ? 'vs ' + g.away : '@ ' + g.home;
  if (g.state === 'pre') return opp + ' · ' + new Date(g.kickoff).toLocaleString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' });
  const us = g.home === team ? g.home_score : g.away_score, them = g.home === team ? g.away_score : g.home_score;
  return `${opp} · ${g.state === 'in' ? 'Live' : 'Final'} ${us ?? 0}-${them ?? 0}`;
}
const locked = pid => { const p = S.P.get(pid); const g = p && gameOf(p.nfl_team); return !!(g && new Date(g.kickoff) <= nowS()); };
function weekPicker() {
  const l = L(); const lo = l.start_week, hi = l.reg_end + (l.reg_end <= 15 ? 2 : 0);
  return `<div class="row"><button class="btn sm" data-week="${S.week - 1}" ${S.week <= lo ? 'disabled' : ''}>‹</button><b class="num" style="font-size:20px">Week ${S.week}</b><button class="btn sm" data-week="${S.week + 1}" ${S.week >= hi ? 'disabled' : ''}>›</button>${S.week !== l.week ? `<button class="btn ghost sm" data-week="${l.week}">Now</button>` : ''}</div>`;
}
function gamesStrip() {
  const gs = (S.wv && S.wv.games) || []; if (!gs.length) return '';
  return `<div class="games">${gs.map(g => `<div class="game"><div class="gr">${logo(g.away, 'sm')}${g.away}<b>${g.state === 'pre' ? '' : g.away_score ?? ''}</b></div><div class="gr">${logo(g.home, 'sm')}${g.home}<b>${g.state === 'pre' ? '' : g.home_score ?? ''}</b></div>
    <span class="tiny ${g.state === 'in' ? '' : 'mute'}" style="${g.state === 'in' ? 'color:var(--red)' : ''}">${g.state === 'in' ? 'Live' : g.state === 'post' ? 'Final' : new Date(g.kickoff).toLocaleString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' })}</span></div>`).join('')}</div>`;
}

function matchupTab() {
  const l = L(), wv = S.wv;
  if (!wv) return '<div class="spin"></div>';
  const ms = wv.matchups || [];
  const myM = ms.find(m => m.home === me() || m.away === me());
  const champ = l.champion ? `<div class="banner row"><span style="font-size:26px">🏆</span><div><b>${esc(mem(l.champion).team)}</b> won the ${l.season} title.</div></div>` : '';
  const kindLabel = k => ({ semi: 'Semifinal', final: 'Championship', third: 'Third place' }[k] || '');
  let head = '';
  if (myM) {
    const home = myM.home === me(); const a = home ? myM.home : myM.away, b = home ? myM.away : myM.home;
    const ap = home ? myM.home_pts : myM.away_pts, bp = home ? myM.away_pts : myM.home_pts;
    const la = (wv.lineups || {})[a] || [], lb = (wv.lineups || {})[b] || [];
    const row = (x, r) => { if (!x || !x.player_id) return `<div class="cell ${r ? 'r' : ''}"><span class="dim">Empty</span></div>`; const p = S.P.get(x.player_id) || {};
      return `<div class="cell ${r ? 'r' : ''}">${logo(p.nfl_team, 'sm')}<div class="who grow"><b>${esc(p.name)}</b><span>${esc(gameLine(p.nfl_team))}</span></div><span class="p">${x.pts == null ? (x.locked ? '0.0' : '–') : f1(x.pts)}</span></div>`; };
    head = `<section class="card hl stack">
      <div class="between"><span class="up" style="color:var(--volt)">${kindLabel(myM.kind) || 'Your matchup'}</span>${wv.final ? '<span class="chip">Final</span>' : (wv.games || []).some(g => g.state === 'in') ? '<span class="chip live">Live</span>' : ''}</div>
      <div class="score"><div class="side"><span class="mute small">${esc(mem(a).team)}</span><span class="pts ${ap > bp && wv.final ? 'win' : ''}">${f1(ap)}</span></div><span class="vs">vs</span>
        <div class="side r"><span class="mute small">${esc(mem(b).team)}</span><span class="pts ${bp > ap && wv.final ? 'win' : ''}">${f1(bp)}</span></div></div>
      <div class="lu">${SLOTS.map((s, i) => row(la[i], false) + `<div class="mid">${posTag(SLOT_LABEL[s])}</div>` + row(lb[i], true)).join('')}</div>
    </section>`;
  } else head = `<section class="card"><p class="mute">${l.reg_end < S.week ? 'You are not in a playoff game this week.' : 'No game for you this week.'}</p></section>`;
  const others = ms.filter(m => m !== myM).map(m => `<div class="mrow"><div><b>${esc(mem(m.home).team)}</b></div><div class="row"><span class="num">${f1(m.home_pts)}</span><span class="dim">–</span><span class="num">${f1(m.away_pts)}</span></div><div style="text-align:right"><b>${esc(mem(m.away).team)}</b></div></div>`).join('');
  return `<div class="stack">${champ}<div class="between">${weekPicker()}</div>${gamesStrip()}${head}
    ${others ? `<section class="sec"><h3>Around the league</h3>${others}</section>` : ''}
    <p class="tiny dim">Live stats from ESPN's public feed, refreshed every minute. Scoring: 0.04/pass yd, 4/pass TD, −2/INT, 0.1/rush & rec yd, 6/TD, 1/catch (1.5 for TEs), −2/fumble lost.</p></div>`;
}

function myLineupFromWV() { const arr = ((S.wv && S.wv.lineups) || {})[me()] || []; const o = {}; SLOTS.forEach((s, i) => o[s] = (arr[i] && arr[i].player_id) || null); return o; }
function lineupTab() {
  const l = L(); if (!S.wv) return '<div class="spin"></div>';
  const has = (S.wv.lineups || {})[me()];
  if (!has) return `<div class="stack"><div class="between">${weekPicker()}</div><section class="card"><p class="mute">You have no game in week ${S.week}.</p></section></div>`;
  const cur = S.ed || myLineupFromWV(); const pts = S.wv.mystats || {};
  const inLineup = new Set(Object.values(cur).filter(Boolean));
  const slots = SLOTS.map(s => { const pid = cur[s]; const p = pid && S.P.get(pid); const lk = pid && locked(pid);
    return `<button class="slot ${S.pickSlot === s ? 'pick' : ''} ${lk ? 'lock' : ''}" data-slot="${s}" ${lk ? 'data-locked="1"' : ''}>
      <span class="lab">${SLOT_LABEL[s]}</span>
      ${p ? `<span class="row" style="gap:10px;min-width:0;flex-wrap:nowrap">${logo(p.nfl_team)}<span class="grow" style="min-width:0"><b style="display:block;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">${esc(p.name)}</b><span class="small mute">${posTag(p.pos)} ${esc(gameLine(p.nfl_team))}${lk ? ' · 🔒' : ''}</span></span></span>` : '<span class="dim">Empty — tap to fill</span>'}
      <span class="p">${pid && pts[pid] != null ? f1(pts[pid]) : ''}</span></button>`; }).join('');
  let pickList = '';
  if (S.pickSlot) {
    const s = S.pickSlot;
    const cands = mine().map(c => S.P.get(c.player_id)).filter(p => p && slotOk(s, p.pos) && p.id !== cur[s] && !locked(p.id))
      .sort((a, b) => (b.ppg || b.ppg_prev || 0) - (a.ppg || a.ppg_prev || 0));
    pickList = `<section class="card stack"><div class="between"><h3>Fill ${SLOT_LABEL[s]}</h3><button class="btn ghost sm" data-act="unslot">Close</button></div>
      ${cur[s] && !locked(cur[s]) ? '<button class="btn sm bad" data-put="">Leave empty</button>' : ''}
      <div class="list">${cands.map(p => `<button class="pl" data-put="${p.id}">${logo(p.nfl_team)}<span class="grow"><span class="nm">${esc(p.name)}</span><span class="sub">${posTag(p.pos)} ${esc(gameLine(p.nfl_team))}${inLineup.has(p.id) ? ' · in lineup (swap)' : ''}${p.status === 'RES' ? ' · IR' : ''}</span></span><span class="pr" style="color:var(--ink)">${f1(p.ppg || p.ppg_prev)}<span class="tiny mute"> ppg</span></span></button>`).join('') || '<p class="empty">No one else can play here.</p>'}</div></section>`;
  }
  const bench = mine().map(c => S.P.get(c.player_id)).filter(p => p && !inLineup.has(p.id)).sort((a, b) => 'QBRBWRTE'.indexOf(a.pos) - 'QBRBWRTE'.indexOf(b.pos) || (b.ppg || 0) - (a.ppg || 0));
  const total = Object.values(cur).reduce((t, pid) => t + (pid && pts[pid] || 0), 0);
  return `<div class="stack"><div class="between">${weekPicker()}<div class="row">${S.ed ? '<button class="btn ghost sm" data-act="resetLineup">Undo</button>' : ''}<button class="btn go" data-act="saveLineup" ${S.ed && !S.busy ? '' : 'disabled'}>Save lineup</button></div></div>
    ${!S.wv.saved && !S.ed ? '<p class="small mute">This is your auto lineup (best season averages, skipping byes and IR). It locks in when the week kicks off unless you save changes.</p>' : ''}
    <div class="grid gside"><section class="sec"><div class="between"><h3>Starters</h3><span class="num" style="font-size:22px">${f1(total)} pts</span></div>${slots}</section>
    <div class="stack">${pickList}<section class="card sec"><h3>Bench</h3>${bench.map(p => `<div class="pl" style="cursor:default">${logo(p.nfl_team, 'sm')}<span class="grow"><span class="nm">${esc(p.name)}</span><span class="sub">${posTag(p.pos)} ${esc(gameLine(p.nfl_team))}</span></span><span class="num" style="font-size:18px">${pts[p.id] != null ? f1(pts[p.id]) : ''}</span></div>`).join('') || '<p class="mute">Nobody on the bench.</p>'}</section></div></div></div>`;
}

function rosterTab() {
  const l = L(); const uid = me(); const used = capUsed(uid); const dead = deadOf(uid);
  const deadSum = dead.reduce((t, d) => t + d.salary, 0);
  const rows = mine().map(c => ({ c, p: S.P.get(c.player_id) || {} })).sort((a, b) => 'QBRBWRTE'.indexOf(a.p.pos) - 'QBRBWRTE'.indexOf(b.p.pos) || b.c.salary - a.c.salary);
  const fa = l.phase === 'fa'; const tagUsed = (members().find(m => m.user_id === uid) || {}).tag_used;
  const tr = rows.map(({ c, p }) => {
    const exp = c.years_left === 1 && c.next_years == null;
    return `<tr><td><div class="row" style="flex-wrap:nowrap">${logo(p.nfl_team, 'sm')}<div><b>${esc(p.name)}</b><div class="small mute">${posTag(p.pos)} ${esc(p.nfl_team)} · age ${p.age ?? '–'}</div></div></div></td>
      <td class="r num" style="font-size:19px">${fm(c.salary)}</td><td class="r">${plural(c.years_left, 'yr')}${c.next_years ? `<div class="tiny" style="color:var(--volt)">${c.next_tag ? 'Tagged' : 'Extended'}: ${fm(c.next_salary)} × ${c.next_years}</div>` : ''}</td>
      <td class="r"><div class="row" style="justify-content:flex-end;flex-wrap:nowrap">
        ${fa && exp ? `<button class="btn cy sm" data-extend="${c.player_id}">Extend</button>${tagUsed ? '' : `<button class="btn sm" data-tag="${c.player_id}">Tag</button>`}` : ''}
        ${l.phase !== 'draft' ? `<button class="btn ghost sm" data-release="${c.player_id}">Release</button>` : ''}</div></td></tr>`; }).join('');
  const counts = ['QB','RB','WR','TE'].map(k => `<span class="chip">${k} ${rows.filter(r => r.p.pos === k).length}</span>`).join('');
  return `<div class="stack">
    <section class="hero stack"><div class="between"><span class="up eyebrow">${esc(mem(uid).team)}</span><span class="row">${counts}</span></div>
      <div class="row" style="gap:28px"><div class="stat"><b>${fm(l.cap - used)}</b><span>Cap space</span></div><div class="stat"><b>${fm(used - deadSum)}</b><span>Contracts</span></div>
        <div class="stat"><b style="color:${deadSum ? 'var(--red)' : 'inherit'}">${fm(deadSum)}</b><span>Dead money</span></div><div class="stat"><b>${rows.length}/${l.roster_size}</b><span>Roster</span></div></div>
      <div class="capbar"><i class="u" style="width:${(used - deadSum) / l.cap * 100}%"></i><i class="d" style="width:${deadSum / l.cap * 100}%"></i></div></section>
    ${fa ? `<div class="banner small">Free agency: extend players in the last year of their deal (3 offers each), or use your one franchise tag${tagUsed ? ' (used)' : ''}. New deals start next season.</div>` : ''}
    <section class="card"><div class="tw"><table class="t"><thead><tr><th>Player</th><th class="r">Salary</th><th class="r">Years</th><th></th></tr></thead><tbody>${tr || '<tr><td colspan="4" class="empty">No players yet.</td></tr>'}</tbody></table></div></section>
    ${dead.length ? `<section class="card sec"><h3>Dead money</h3><table class="t"><tbody>${dead.map(d => `<tr><td>${esc(d.player_name)}</td><td class="r num" style="color:var(--red)">${fm(d.salary)}</td><td class="r">${plural(d.years_left, 'yr')} left</td></tr>`).join('')}</tbody></table></section>` : ''}
  </div>`;
}

function playerRows(list, sel) {
  return list.slice(0, 200).map(({ p, a, own }) => `<button class="pl ${sel === p.id ? 'sel' : ''}" data-sel="${p.id}">${logo(p.nfl_team)}
    <span class="grow"><span class="nm">${esc(p.name)}</span><span class="sub">${posTag(p.pos)} ${esc(p.nfl_team)} · ${p.age ?? '–'} yrs${p.status === 'RES' ? ' · IR' : ''}${own ? ' · <span style="color:var(--cyan)">' + esc(own) + '</span>' : ''}</span></span>
    <span class="pr">${a == null ? '' : fm(a)}</span></button>`).join('') || '<p class="empty">No players match.</p>';
}
function filtered(freeOnly) {
  const own = new Map(contracts().map(c => [c.player_id, c.user_id]));
  return [...S.P.values()].filter(p => (!freeOnly || !own.has(p.id)) && (S.pos === 'All' || p.pos === S.pos) && (!S.q || p.name.toLowerCase().includes(S.q.toLowerCase())))
    .map(p => ({ p, a: askOf(p.id, 3, (S.talks.get(p.id) || {}).mark || 1), own: own.has(p.id) ? mem(own.get(p.id)).team : null }))
    .sort((x, y) => (y.a || 0) - (x.a || 0) || (y.p.ppg || 0) - (x.p.ppg || 0));
}
function filterBar(showWho) {
  return `<div class="stack" style="gap:8px"><div class="filters"><input id="q" placeholder="Search players" value="${esc(S.q)}" autocomplete="off">
    <select id="pos">${['All','QB','RB','WR','TE'].map(p => `<option ${S.pos === p ? 'selected' : ''}>${p}</option>`).join('')}</select></div>
    ${showWho ? `<div class="seg"><button data-who="fa" class="${S.who === 'fa' ? 'on' : ''}">Free agents</button><button data-who="all" class="${S.who === 'all' ? 'on' : ''}">Everyone</button></div>` : ''}</div>`;
}

function playersTab() {
  const l = L(); const list = filtered(S.who === 'fa' && l.phase !== 'setup');
  const p = S.sel && S.P.get(S.sel);
  return `<div class="grid gside"><section class="card sec">${filterBar(l.phase !== 'setup')}<div class="list">${playerRows(list, S.sel)}</div><p class="tiny dim">Prices are 3-year asks. A player's ask rises if you lowball him.</p></section>
    <div class="stack">${p ? dealPanel(p) : `<section class="card"><p class="mute">Pick a player to see his ask${l.phase === 'season' || l.phase === 'fa' ? ' and make an offer' : ''}.</p></section>`}</div></div>`;
}

function dealPanel(p) {
  const l = L(); const c = owner(p.id); const t = S.talks.get(p.id) || { used: 0, low: 0, walked: false, mark: 1, hist: [] };
  const [c1, c2, tn] = TEAMS[p.nfl_team] || ['#333', '#555', p.nfl_team];
  const head = `<div class="pcard"><div class="stripe" style="background:linear-gradient(90deg,${c1} 0 70%,${c2} 70%)"></div>${logo(p.nfl_team, 'lg')}
    <div class="grow"><h2>${esc(p.name)}</h2><div class="small mute">${posTag(p.pos)} ${esc(tn)} · age ${p.age ?? '–'}${p.status === 'RES' ? ' · on IR' : ''}</div>
    <div class="small mute">${p.games ? f1(p.ppg) + ' PPG in ' + l.season + ' (' + p.games + ' g)' : 'No games this season'} · ${p.ppg_prev ? f1(p.ppg_prev) + ' PPG last year' : 'no stats last year'}</div></div></div>`;
  const extend = c && c.user_id === me() && l.phase === 'fa' && c.years_left === 1 && c.next_years == null;
  if (c && !extend) {
    return `<section class="card stack">${head}<div class="between"><div class="stat"><b>${fm(c.salary)}</b><span>${plural(c.years_left, 'year')} left</span></div><div style="text-align:right"><span class="up mute">Team</span><div><b>${esc(mem(c.user_id).team)}</b></div></div></div>
      ${c.user_id !== me() && (l.phase === 'season' || l.phase === 'fa') ? `<button class="btn cy" data-tradefor="${p.id}">Propose a trade for him</button>` : ''}</section>`;
  }
  if (l.phase === 'setup' || l.phase === 'draft') {
    return `<section class="card stack">${head}<div class="lens">${[1,2,3,4,5].map(y => `<button class="${y === 3 ? 'on' : ''}" disabled><span>${y} yr</span><b>${fm(askOf(p.id, y))}</b></button>`).join('')}</div><p class="small mute">${l.phase === 'draft' ? 'Draft him from the Draft tab when you are on the clock.' : 'Contract talks open after the draft.'}</p></section>`;
  }
  const mark = Number(t.mark) || 1; const yrs = S.yrs; const A = askOf(p.id, yrs, mark);
  const counter = t.counter_amt != null ? Math.round(t.counter_amt * A / askOf(p.id, t.counter_yrs, mark)) : null;
  const lim = l.phase === 'season' ? 5 : 3; const left = lim - (t.used || 0);
  const space = l.cap - capUsed(me()) + (extend ? c.salary : 0);
  const full = !extend && mine().length >= l.roster_size;
  if (S.amt == null) S.amt = Math.max(l.min_salary, Math.min(counter || Math.round(A * .9), space > 0 ? space : A));
  const amt = S.amt; const hi = Math.max(l.min_salary + 1, Math.min(l.max_salary, Math.round(Math.max(A * 1.15, A + 10))));
  const base0 = askOf(p.id, yrs, 1); const mood = mark > 1 ? Math.round((A / base0 - 1) * 100) : 0;
  const why = t.walked ? `He walked away from you. He'll talk again ${l.phase === 'season' ? 'in free agency' : 'next season'}.` : left < 1 ? 'You are out of offers for him until the next window. You can still take his counter.' : full ? 'Your roster is full. Release someone first.' : amt > space ? 'That is more than your cap space.' : '';
  const can = !t.walked && left > 0 && !full && amt <= space && amt >= l.min_salary && !S.busy;
  const msgs = (t.hist || []).map(h => `${h.take || h.tag ? '' : `<div class="msg you">You offered <b>${fm(h.a)}</b> a year for ${plural(h.y, 'year')}.</div>`}<div class="msg ag ${h.k === 'ok' ? 'ok' : h.tier ? 'bad' : ''}">${h.tier ? `<b>${h.tier}, +${Math.round(h.pct * 100)}%.</b> ` : ''}${esc(agentLine(h))}</div>`).join('');
  return `<section class="card stack">${head}
    ${extend ? `<div class="banner small">Extension talks. His current deal ends this season; a new one starts next season.</div>` : ''}
    <div class="between"><div><span class="up mute">Offers left</span><div class="balls" style="margin-top:6px">${Array.from({ length: lim }, (_, i) => `<i class="${i < left ? 'on' : ''}"></i>`).join('')}</div></div>
      ${mood ? `<span class="chip" style="color:var(--red);border-color:rgba(255,84,112,.4)">Ask up ${mood}%</span>` : ''}</div>
    <div><span class="up mute">Contract length · his ask</span><div class="lens" style="margin-top:6px">${[1,2,3,4,5].map(y => `<button data-yrs="${y}" class="${y === yrs ? 'on' : ''}"><span>${y} yr</span><b>${fm(askOf(p.id, y, mark))}</b></button>`).join('')}</div></div>
    <div class="grid g2" style="gap:10px;align-items:end"><label class="f"><span>Your offer per year</span><input type="range" id="rng" min="${l.min_salary}" max="${hi}" value="${Math.min(amt, hi)}"></label>
      <label class="f"><span>Salary</span><div class="money"><input id="amt" type="number" inputmode="numeric" min="${l.min_salary}" max="${l.max_salary}" value="${amt}"></div></label></div>
    <div class="row" style="gap:22px" id="offerSum" data-a="${A}" data-space="${space}" data-yrs="${yrs}" data-lim="${left}" data-block="${t.walked || left < 1 || full ? 1 : 0}"><div class="stat"><b id="vG">${fm(amt * yrs)}</b><span>Guaranteed</span></div><div class="stat"><b id="vS" style="color:${space - amt < 0 ? 'var(--red)' : 'inherit'}">${fm(space - amt)}</b><span>Space after</span></div><div class="stat"><b id="vA">${amt >= A ? '+' : '−'}${fm(Math.abs(A - amt))}</b><span>Vs. his ask</span></div></div>
    <div class="row"><button class="btn go" id="offerBtn" data-act="offer" ${can ? '' : 'disabled'}>Make offer (${left} left)</button>
      ${counter && !t.walked ? `<button class="btn cy" data-act="counter" ${counter <= space && !S.busy && !full ? '' : 'disabled'}>Take his counter: ${fm(counter)}</button>` : ''}</div>
    ${why ? `<p class="small" style="color:var(--gold)">${why}</p>` : ''}
    <div class="talk" id="talk">${msgs || '<div class="msg sys">No offers yet. Meet his ask on your first offer and he signs on the spot. Lowball him and his price goes up; do it twice and he walks.</div>'}</div>
  </section>`;
}

/* ---------- draft ---------- */
function draftTab() {
  const l = L(); const picks = S.snap.picks || [];
  const on = picks.find(k => !k.player_id); const mineOn = on && on.user_id === me();
  const made = picks.filter(k => k.player_id);
  const recent = made.slice(-14).reverse().map(k => { const p = S.P.get(k.player_id) || {}; const c = owner(k.player_id) || {};
    return `<div class="pickc ${k.user_id === me() ? 'me' : ''}"><span class="tiny mute">R${k.round} · #${k.pick_no} · ${esc(mem(k.user_id).team)}</span><b style="font-size:13.5px">${esc(p.name)}</b><span class="small">${posTag(p.pos)} <span class="num" style="color:var(--gold)">${fm(c.salary)}</span> × ${c.years_left || ''}</span></div>`; }).join('');
  const next = picks.filter(k => !k.player_id).slice(1, 9).map(k => `<div class="pickc next ${k.user_id === me() ? 'me' : ''}"><span class="tiny mute">R${k.round} · #${k.pick_no}</span><b style="font-size:13.5px">${esc(mem(k.user_id).team)}</b></div>`).join('');
  const myAuto = (members().find(m => m.user_id === me()) || {}).autodraft;
  const used = capUsed(me()); const spots = l.roster_size - mine().length;
  const maxSpend = l.cap - used - l.min_salary * Math.max(0, spots - 1);
  let form = '';
  if (mineOn) {
    const p = S.sel && S.P.get(S.sel);
    if (p && !owner(p.id)) {
      const A = askOf(p.id, S.yrs); if (S.amt == null || S.amt < A) S.amt = A;
      form = `<section class="card hl stack"><div class="row">${logo(p.nfl_team, 'lg')}<div class="grow"><h2>${esc(p.name)}</h2><span class="small mute">${posTag(p.pos)} ${esc(p.nfl_team)} · age ${p.age ?? '–'} · ${f1(p.ppg)} PPG</span></div></div>
        <div class="lens">${[1,2,3,4,5].map(y => `<button data-yrs="${y}" class="${y === S.yrs ? 'on' : ''}"><span>${y} yr</span><b>${fm(askOf(p.id, y))}</b></button>`).join('')}</div>
        <label class="f"><span>Salary (at least his ask)</span><div class="money"><input id="amt" type="number" inputmode="numeric" min="${A}" max="${l.max_salary}" value="${S.amt}"></div></label>
        <p class="small ${A > maxSpend ? '' : 'mute'}" style="${A > maxSpend ? 'color:var(--red)' : ''}">You can spend up to ${fm(maxSpend)} on this pick and still fill your roster at $${l.min_salary} a spot.</p>
        <button class="btn go" id="draftBtn" data-act="draft" data-min="${A}" data-max="${maxSpend}" ${S.busy || A > maxSpend || S.amt > maxSpend ? 'disabled' : ''}>Draft and sign: ${fm(S.amt)} × ${S.yrs}</button></section>`;
    } else form = `<section class="card hl"><p><b>You're on the clock.</b> Pick a player from the list.</p></section>`;
  }
  return `<div class="stack">
    <section class="hero"><div class="between" style="flex-wrap:wrap;gap:14px">
      <div class="clock"><div><span class="up eyebrow">${on ? `Round ${on.round} · Pick ${on.pick_no} of ${picks.length}` : 'Draft complete'}</span><h2 style="margin-top:4px">${on ? esc(mem(on.user_id).team) + (mineOn ? ' (you)' : '') : ''}</h2></div>
        ${on && l.pick_deadline ? '<span class="t num" id="clock">--:--</span>' : ''}</div>
      <div class="row"><div class="stat"><b>${fm(l.cap - used)}</b><span>Your cap</span></div><div class="stat"><b>${mine().length}/${l.roster_size}</b><span>Roster</span></div>
        <button class="btn ${myAuto ? 'cy' : ''} sm" data-act="auto">${myAuto ? 'Auto-draft on' : 'Auto-draft off'}</button></div></div></section>
    ${made.length || next ? `<div class="board">${recent}${next}</div>` : ''}
    <div class="grid gside"><section class="card sec">${filterBar(false)}<div class="list">${playerRows(filtered(true).map(x => ({ ...x, a: askOf(x.p.id, 3) })), S.sel)}</div></section>
      <div class="stack">${form}${myRosterMini()}</div></div></div>`;
}
function myRosterMini() {
  const rows = mine().map(c => ({ c, p: S.P.get(c.player_id) || {} })).sort((a, b) => 'QBRBWRTE'.indexOf(a.p.pos) - 'QBRBWRTE'.indexOf(b.p.pos) || b.c.salary - a.c.salary);
  return `<section class="card sec"><div class="between"><h3>Your roster</h3><span class="row">${['QB','RB','WR','TE'].map(k => `<span class="chip">${k} ${rows.filter(r => r.p.pos === k).length}</span>`).join('')}</span></div>
    ${rows.map(({ c, p }) => `<div class="between small"><span>${posTag(p.pos)} ${esc(p.name)}</span><span class="num" style="font-size:16px">${fm(c.salary)} × ${c.years_left}</span></div>`).join('') || '<p class="mute">No picks yet.</p>'}</section>`;
}
let clockTimer;
function tickClock() {
  clearInterval(clockTimer);
  const l = L(); if (!l || l.phase !== 'draft' || !l.pick_deadline) return;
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

/* ---------- trades ---------- */
function tradesTab() {
  const l = L(); const ts = S.snap.trades || []; const T = S.trade;
  const names = arr => arr.map(id => { const p = S.P.get(id) || {}; const c = owner(id); return `<div class="small">${posTag(p.pos)} ${esc(p.name)} <span class="mute">${c ? fm(c.salary) + ' × ' + c.years_left : ''}</span></div>`; }).join('') || '<div class="small mute">Nothing</div>';
  const card = t => { const out = t.proposer === me();
    return `<div class="card flat stack"><div class="between"><b>${out ? 'You → ' + esc(mem(t.receiver).team) : esc(mem(t.proposer).team) + ' → you'}</b><span class="chip ${t.status === 'accepted' ? 'on' : ''}">${t.status}</span></div>
      <div class="grid g2" style="gap:10px"><div><span class="up mute">${out ? 'You give' : 'They give'}</span>${names(t.give_players)}</div><div><span class="up mute">${out ? 'You get' : 'You give'}</span>${names(t.get_players)}</div></div>
      ${t.note ? `<p class="small mute">“${esc(t.note)}”</p>` : ''}
      ${t.status === 'pending' ? (out ? `<button class="btn ghost sm" data-cancel="${t.id}">Cancel offer</button>` : `<div class="row"><button class="btn go sm" data-accept="${t.id}">Accept</button><button class="btn bad sm" data-reject="${t.id}">Decline</button></div>`) : ''}</div>`; };
  const pending = ts.filter(t => t.status === 'pending'); const done = ts.filter(t => t.status !== 'pending' && (t.proposer === me() || t.receiver === me() || t.status === 'accepted')).slice(0, 10);
  let builder = '';
  if (T) {
    const other = members().filter(m => m.user_id !== me());
    const sideList = (uid, set, key) => contracts().filter(c => c.user_id === uid).map(c => ({ c, p: S.P.get(c.player_id) || {} }))
      .sort((a, b) => b.c.salary - a.c.salary).map(({ c, p }) => `<label class="check"><input type="checkbox" data-tpick="${key}" value="${c.player_id}" ${set.includes(c.player_id) ? 'checked' : ''}>
        <span class="grow">${posTag(p.pos)} ${esc(p.name)}</span><span class="num" style="font-size:16px">${fm(c.salary)} × ${c.years_left}</span></label>`).join('');
    const sum = ids => ids.reduce((t, id) => t + ((owner(id) || {}).salary || 0), 0);
    const myAfter = l.cap - capUsed(me()) + sum(T.give) - sum(T.get); const thAfter = T.to ? l.cap - capUsed(T.to) + sum(T.get) - sum(T.give) : null;
    builder = `<section class="card hl stack"><div class="between"><h2>New trade</h2><button class="btn ghost sm" data-act="closeTrade">Close</button></div>
      <label class="f"><span>Trade with</span><select id="tto"><option value="">Pick a team</option>${other.map(m => `<option value="${m.user_id}" ${T.to === m.user_id ? 'selected' : ''}>${esc(m.team)}</option>`).join('')}</select></label>
      ${T.to ? `<div class="grid g2"><div class="sec"><h3>You give</h3><div class="list" style="max-height:320px">${sideList(me(), T.give, 'give')}</div></div><div class="sec"><h3>You get</h3><div class="list" style="max-height:320px">${sideList(T.to, T.get, 'get')}</div></div></div>
      <div class="row" style="gap:22px"><div class="stat"><b style="color:${myAfter < 0 ? 'var(--red)' : 'inherit'}">${fm(myAfter)}</b><span>Your space after</span></div><div class="stat"><b style="color:${thAfter < 0 ? 'var(--red)' : 'inherit'}">${fm(thAfter)}</b><span>Their space after</span></div></div>
      <input id="tnote" maxlength="280" placeholder="Add a note (optional)" value="${esc(T.note || '')}">
      <button class="btn go" data-act="sendTrade" ${(T.give.length || T.get.length) && myAfter >= 0 && thAfter >= 0 && !S.busy ? '' : 'disabled'}>Send offer</button>` : ''}</section>`;
  }
  return `<div class="stack">${builder || '<div class="between"><h2>Trades</h2><button class="btn go" data-act="newTrade">Propose a trade</button></div>'}
    <section class="sec"><h3>Open offers</h3>${pending.map(card).join('') || '<p class="mute small">No open offers.</p>'}</section>
    ${done.length ? `<section class="sec"><h3>Recent</h3>${done.map(card).join('')}</section>` : ''}
    <p class="tiny dim">Contracts move with the player. Both teams must stay under the cap and the roster limit.</p></div>`;
}

/* ---------- league home ---------- */
function leagueTab() {
  const l = L(); const isC = l.commissioner === me(); const ms = members();
  const st = S.snap.standings || [];
  const stand = st.length && l.phase !== 'setup' && l.phase !== 'draft' ? `<section class="card sec"><h3>Standings</h3><div class="tw"><table class="t"><thead><tr><th>#</th><th>Team</th><th class="r">W-L-T</th><th class="r">PF</th><th class="r">PA</th></tr></thead><tbody>
    ${st.map((s, i) => `<tr class="${s.user_id === me() ? 'me' : ''}"><td class="num">${i + 1}</td><td><b>${esc(mem(s.user_id).team)}</b>${i < 4 && l.reg_end <= 15 ? ' <span class="tiny" style="color:var(--volt)">●</span>' : ''}</td><td class="r num">${s.w}-${s.l}${s.t ? '-' + s.t : ''}</td><td class="r num">${f1(s.pf)}</td><td class="r num">${f1(s.pa)}</td></tr>`).join('')}</tbody></table></div>
    <p class="tiny dim">${l.reg_end <= 15 ? `Regular season weeks ${l.start_week}–${l.reg_end}. Top 4 make the playoffs: semis week ${l.reg_end + 1}, title game week ${l.reg_end + 2}.` : `Regular season weeks ${l.start_week}–${l.reg_end}. Best record wins the title.`}</p></section>` : '';
  const teams = ms.map(m => { const open = S.teamOpen === m.user_id; const cs = contracts().filter(c => c.user_id === m.user_id).map(c => ({ c, p: S.P.get(c.player_id) || {} })).sort((a, b) => b.c.salary - a.c.salary);
    return `<div class="card flat"><button class="between pl" data-team="${m.user_id}" style="padding:4px 0"><span><b>${esc(m.team)}</b> <span class="small mute">${esc(m.name)}${m.user_id === l.commissioner ? ' · commissioner' : ''}</span></span><span class="small mute">${m.roster}/${l.roster_size} · ${fm(l.cap - m.cap_used)} left</span></button>
      ${open ? `<div class="stack" style="gap:4px;margin-top:8px">${cs.map(({ c, p }) => `<div class="between small"><span>${posTag(p.pos)} ${esc(p.name)}</span><span class="num" style="font-size:16px">${fm(c.salary)} × ${c.years_left}</span></div>`).join('') || '<p class="small mute">No players.</p>'}</div>` : ''}</div>`; }).join('');
  let comm = '';
  if (isC) {
    const full = ms.length === l.team_count;
    comm = `<section class="card stack"><h3>Commissioner</h3>
      ${l.phase === 'setup' ? `<p class="small mute">${ms.length} of ${l.team_count} teams have joined.</p>
        <div class="grid g2" style="gap:10px"><label class="f"><span>Pick clock</span><select id="setClock">${TIMERS.map(([v, t]) => `<option value="${v}" ${v === l.pick_seconds ? 'selected' : ''}>${t}</option>`).join('')}</select></label>
        <label class="f"><span>First week</span><select id="setWeek">${Array.from({ length: 17 }, (_, i) => `<option ${i + 1 === l.start_week ? 'selected' : ''}>${i + 1}</option>`).join('')}</select></label></div>
        <button class="btn" data-act="saveSettings">Save settings</button>
        <button class="btn go" data-act="startDraft" ${full && !S.busy ? '' : 'disabled'}>Start the draft</button>` : ''}
      ${l.phase === 'draft' ? `<label class="f"><span>Pick clock</span><select id="setClock">${TIMERS.map(([v, t]) => `<option value="${v}" ${v === l.pick_seconds ? 'selected' : ''}>${t}</option>`).join('')}</select></label><button class="btn" data-act="saveSettings">Update clock</button>` : ''}
      ${l.phase === 'draft' || l.phase === 'setup' ? `<div class="sec"><span class="up mute">Auto-draft (for absent owners)</span>${ms.map(m => `<label class="check"><input type="checkbox" data-autofor="${m.user_id}" ${m.autodraft ? 'checked' : ''}><span class="grow">${esc(m.team)}</span></label>`).join('')}</div>` : ''}
      ${l.phase === 'season' ? `<p class="small mute">When the season is over, open free agency. Pending trades are cancelled.</p><button class="btn" data-act="advance">Start free agency</button>` : ''}
      ${l.phase === 'fa' ? `<p class="small mute">Start the ${l.season + 1} season: contracts lose a year, expired deals come off, extensions and tags kick in, a new schedule is made.</p><button class="btn go" data-act="advance">Start ${l.season + 1} season</button>` : ''}
    </section>`;
  }
  return `<div class="stack">
    <section class="hero"><div class="between" style="flex-wrap:wrap;gap:16px"><div class="stack" style="gap:6px"><span class="up eyebrow">${PHASE[l.phase]} · ${l.season}</span><h1>${esc(l.name)}</h1>
      <span class="small mute">${l.team_count} teams · ${fm(l.cap)} cap · ${l.roster_size}-man rosters · TE premium</span></div>
      <div style="text-align:right"><span class="up mute">Join code</span><div class="code">${esc(l.join_code)}</div><button class="btn sm" data-act="copyInvite">Copy invite</button></div></div></section>
    ${l.champion ? `<div class="banner row"><span style="font-size:26px">🏆</span><div><b>${esc(mem(l.champion).team)}</b> won the ${l.season} title.</div></div>` : ''}
    <div class="grid g2"><div class="stack">${stand}<section class="sec"><div class="between"><h3>Teams</h3><button class="btn ghost sm" data-act="rename">Rename my team</button></div>${teams}</section></div>
      <div class="stack">${comm}<section class="card sec"><h3>Rules</h3><ul class="small mute" style="margin:0;padding-left:18px;display:flex;flex-direction:column;gap:6px">
        <li>${fm(l.cap)} hard cap and ${l.roster_size} roster spots. Every contract is fully guaranteed.</li>
        <li>Snake draft: you offer each pick a contract on the spot, at or above his ask.</li>
        <li>Free agents: 5 offers per player during the season, 3 in free agency. Lowball him and his price climbs 5–20%. Lowball twice and he walks.</li>
        <li>Free agency: extend your players in their last year, or use one franchise tag per offseason.</li>
        <li>Releasing a player keeps his salary on your cap as dead money until his deal would have ended.</li>
        <li>Lineup: QB, 2 RB, 2 WR, TE, 2 FLEX, SUPERFLEX. Players lock at their kickoff.</li></ul></section></div></div></div>`;
}

/* ---------- actions ---------- */
async function reloadAll() { await loadSnap(); await Promise.all([loadTalks(), loadWeek()]); }
const handlers = {
  home: () => goHome(),
  signout: async () => { saveSess(null); S.leagues = null; S.lid = null; S.snap = null; render(); },
  copyInvite: async () => { const l = L(); const txt = `Join my dynasty league "${l.name}" at ${location.origin + location.pathname} — code ${l.join_code}`; try { await navigator.clipboard.writeText(txt); toast('Invite copied.'); } catch (e) { toast(txt); } },
  rename: async () => { const n = prompt('New team name', mem(me()).team); if (n) await act(async () => { await rpc('rename_team', { p_league: S.lid, p_team: n }); await loadSnap(); }, 'Team renamed.'); },
  startDraft: async () => { if (await ask('Start the draft?', 'Draft order is random. Nobody else can join after this.', 'Start draft')) await act(async () => { await rpc('start_draft', { p_league: S.lid }); await loadSnap(); S.tab = 'draft'; setHash(); }, 'The draft is on.'); },
  saveSettings: () => act(async () => { const l = L(); await rpc('league_settings', { p_league: S.lid, p_pick_seconds: Number(($('#setClock') || {}).value ?? l.pick_seconds), p_start_week: Number(($('#setWeek') || {}).value ?? l.start_week) }); await loadSnap(); }, 'Settings saved.'),
  advance: async () => { const l = L(); const to = l.phase === 'season' ? 'free agency' : `the ${l.season + 1} season`; if (await ask('Move to ' + to + '?', 'This affects every team and cannot be undone.', 'Continue')) await act(async () => { await rpc('advance_phase', { p_league: S.lid }); S.week = null; await reloadAll(); const tabs = tabsFor(L()).map(t => t[0]); if (!tabs.includes(S.tab)) S.tab = tabs[0]; setHash(); }, 'Done.'); },
  auto: () => act(async () => { const on = !(members().find(m => m.user_id === me()) || {}).autodraft; await rpc('set_autodraft', { p_league: S.lid, p_user: me(), p_on: on }); await loadSnap(); }, r => 'Auto-draft updated.'),
  draft: () => act(async () => { const p = S.P.get(S.sel); const amt = Math.round(Number(($('#amt') || {}).value || S.amt)); await rpc('draft_pick_player', { p_league: S.lid, p_player: S.sel, p_salary: amt, p_years: S.yrs }); S.sel = null; S.amt = null; await loadSnap(); return p.name + ' signed: ' + fm(amt) + ' × ' + S.yrs; }, r => r),
  offer: () => act(async () => { const p = S.P.get(S.sel); const amt = Math.round(Number(($('#amt') || {}).value || S.amt)); const r = await rpc('make_offer', { p_league: S.lid, p_player: S.sel, p_salary: amt, p_years: S.yrs }); await loadSnap(); await loadTalks(); S.amt = null; return (r.k === 'ok' ? '✅ ' : '') + agentLine(r); }, r => r),
  counter: () => act(async () => { const r = await rpc('take_counter', { p_league: S.lid, p_player: S.sel, p_years: S.yrs }); await loadSnap(); await loadTalks(); S.amt = null; return 'Signed at ' + fm(r.a) + ' × ' + r.y; }, r => r),
  saveLineup: () => act(async () => { await rpc('set_lineup', { p_league: S.lid, p_week: S.week, p_slots: S.ed }); await loadWeek(); }, 'Lineup saved.'),
  resetLineup: () => { S.ed = null; S.pickSlot = null; render(); },
  unslot: () => { S.pickSlot = null; render(); },
  newTrade: () => { S.trade = { to: null, give: [], get: [], note: '' }; render(); },
  closeTrade: () => { S.trade = null; render(); },
  sendTrade: () => act(async () => { const T = S.trade; await rpc('propose_trade', { p_league: S.lid, p_to: T.to, p_give: T.give, p_get: T.get, p_note: T.note || null }); S.trade = null; await loadSnap(); }, 'Trade offer sent.'),
};

document.addEventListener('click', async e => {
  const t = e.target; const d = sel => t.closest(sel);
  let el;
  if ((el = d('[data-auth]'))) { S.authMode = el.dataset.auth; render(); return; }
  if ((el = d('[data-act]'))) { const h = handlers[el.dataset.act]; if (h) await h(el); return; }
  if ((el = d('[data-league]'))) { location.hash = `#/l/${el.dataset.league}`; return; }
  if ((el = d('[data-tab]'))) { S.tab = el.dataset.tab; S.pickSlot = null; setHash(); render(); if ((S.tab === 'matchup' || S.tab === 'lineup') && !S.wv) { await loadWeek().catch(() => {}); render(); } window.scrollTo(0, 0); return; }
  if ((el = d('[data-week]'))) { S.week = Number(el.dataset.week); S.wv = null; render(); try { await loadWeek(); } catch (er) { toast(er.message, true); } render(); return; }
  if ((el = d('[data-sel]'))) { S.sel = el.dataset.sel; S.amt = null; S.yrs = 3; render(); if (innerWidth < 900) { const panel = document.querySelector('.gside > .stack'); if (panel) panel.scrollIntoView({ behavior: 'smooth' }); } return; }
  if ((el = d('[data-yrs]'))) { const old = S.yrs; S.yrs = Number(el.dataset.yrs); if (S.amt != null && S.sel) { const m = (S.talks.get(S.sel) || {}).mark || 1; S.amt = Math.round(S.amt * askOf(S.sel, S.yrs, m) / askOf(S.sel, old, m)); } render(); return; }
  if ((el = d('[data-who]'))) { S.who = el.dataset.who; render(); return; }
  if ((el = d('[data-slot]'))) { if (el.dataset.locked) { toast('His game has started. He is locked in.', true); return; } S.pickSlot = S.pickSlot === el.dataset.slot ? null : el.dataset.slot; render(); if (S.pickSlot && innerWidth < 900) { const pk = document.querySelector('.gside > .stack'); if (pk) pk.scrollIntoView({ behavior: 'smooth' }); } return; }
  if ((el = d('[data-put]'))) { const pid = el.dataset.put || null; const s = S.pickSlot; const cur = { ...(S.ed || myLineupFromWV()) };
    const from = pid && Object.keys(cur).find(k => cur[k] === pid);
    if (from) { const back = cur[s]; if (back && !slotOk(from, (S.P.get(back) || {}).pos)) { cur[from] = null; } else cur[from] = back || null; }
    cur[s] = pid; S.ed = cur; S.pickSlot = null; render(); return; }
  if ((el = d('[data-release]'))) { const pid = el.dataset.release; const p = S.P.get(pid); const c = owner(pid);
    if (await ask('Release ' + p.name + '?', `His ${fm(c.salary)} a year stays on your cap as dead money for ${plural(c.years_left, 'more season')}.`, 'Release', true))
      await act(async () => { await rpc('release_player', { p_league: S.lid, p_player: pid }); await loadSnap(); }, p.name + ' released.'); return; }
  if ((el = d('[data-extend]'))) { S.sel = el.dataset.extend; S.amt = null; S.yrs = 3; S.tab = 'players'; S.who = 'all'; setHash(); render(); return; }
  if ((el = d('[data-tag]'))) { const pid = el.dataset.tag; const p = S.P.get(pid);
    if (await ask('Franchise tag ' + p.name + '?', 'One year at the tag price for his position, starting next season. You get one tag per offseason.', 'Use tag'))
      await act(async () => { const r = await rpc('use_tag', { p_league: S.lid, p_player: pid }); await loadSnap(); return p.name + ' tagged at ' + fm(r.a) + ' for next season.'; }, r => r); return; }
  if ((el = d('[data-team]'))) { S.teamOpen = S.teamOpen === el.dataset.team ? null : el.dataset.team; render(); return; }
  if ((el = d('[data-tradefor]'))) { const c = owner(el.dataset.tradefor); S.trade = { to: c.user_id, give: [], get: [el.dataset.tradefor], note: '' }; S.tab = 'trades'; setHash(); render(); return; }
  if ((el = d('[data-accept]'))) { if (await ask('Accept this trade?', 'Players and their contracts move right away.', 'Accept')) await act(async () => { await rpc('respond_trade', { p_trade: el.dataset.accept, p_accept: true }); await reloadAll(); }, 'Trade accepted.'); return; }
  if ((el = d('[data-reject]'))) { await act(async () => { await rpc('respond_trade', { p_trade: el.dataset.reject, p_accept: false }); await loadSnap(); }, 'Trade declined.'); return; }
  if ((el = d('[data-cancel]'))) { await act(async () => { await rpc('cancel_trade', { p_trade: el.dataset.cancel }); await loadSnap(); }, 'Offer cancelled.'); return; }
});
document.addEventListener('input', e => {
  const id = e.target.id;
  if (id === 'q') { S.q = e.target.value; render(); }
  if (id === 'amt' || id === 'rng') { const v = Math.round(Number(e.target.value)); if (v > 0) { S.amt = v; syncOffer(id); } }
  if (id === 'tnote' && S.trade) S.trade.note = e.target.value;
});
document.addEventListener('change', async e => {
  const t = e.target;
  if (t.id === 'pos') { S.pos = t.value; render(); }
  if (t.id === 'tto') { S.trade = { to: t.value || null, give: S.trade.give, get: [], note: S.trade.note }; render(); }
  if (t.dataset.tpick) { const k = t.dataset.tpick; const set = new Set(S.trade[k]); t.checked ? set.add(t.value) : set.delete(t.value); S.trade[k] = [...set]; render(); }
  if (t.dataset.autofor) { await act(async () => { await rpc('set_autodraft', { p_league: S.lid, p_user: t.dataset.autofor, p_on: t.checked }); await loadSnap(); }, 'Auto-draft updated.'); }
});
document.addEventListener('submit', async e => {
  e.preventDefault(); const f = e.target; const fd = Object.fromEntries(new FormData(f));
  if (f.id === 'authForm') return act(() => authSubmit(fd));
  if (f.id === 'createForm') return act(async () => { const l = await rpc('create_league', { p_name: fd.name, p_team: fd.team, p_teams: Number(fd.teams), p_pick_seconds: Number(fd.clock), p_start_week: Number(fd.week) }); location.hash = `#/l/${l.id}/league`; return l; }, l => 'League created. Share code ' + l.join_code + '.');
  if (f.id === 'joinForm') return act(async () => { const l = await rpc('join_league', { p_code: fd.code, p_team: fd.team }); location.hash = `#/l/${l.id}/league`; return l; }, l => 'You’re in ' + l.name + '.');
});
window.addEventListener('hashchange', () => { if (!sess) return; const h = readHash(); if (h) openLeague(h.lid, h.tab || S.tab); else if (S.lid) goHome(); });

/* typing a salary updates the numbers in place, so no keystrokes are lost */
function syncOffer(from) {
  const amt = S.amt; const other = from === 'amt' ? $('#rng') : $('#amt'); if (other) other.value = amt;
  const sum = $('#offerSum');
  if (sum) {
    const A = +sum.dataset.a, space = +sum.dataset.space, yrs = +sum.dataset.yrs, l = L();
    $('#vG').textContent = fm(amt * yrs);
    const vS = $('#vS'); vS.textContent = fm(space - amt); vS.style.color = space - amt < 0 ? 'var(--red)' : 'inherit';
    $('#vA').textContent = (amt >= A ? '+' : '−') + fm(Math.abs(A - amt));
    const b = $('#offerBtn'); if (b) b.disabled = sum.dataset.block === '1' || amt > space || amt < l.min_salary || S.busy;
  }
  const d = $('#draftBtn');
  if (d) { d.textContent = `Draft and sign: ${fm(amt)} × ${S.yrs}`; d.disabled = S.busy || amt < +d.dataset.min || amt > +d.dataset.max; }
}

/* ---------- live refresh ---------- */
let polling = false;
setInterval(async () => {
  if (!sess || !S.lid || !S.snap || polling || S.busy || document.hidden) return;
  const typing = document.activeElement && /INPUT|SELECT|TEXTAREA/.test(document.activeElement.tagName);
  const l = L(); const live = S.wv && (S.wv.games || []).some(g => g.state === 'in');
  const due = l.phase === 'draft' ? 4000 : live ? 30000 : 60000;
  if (Date.now() - (S.lastPoll || 0) < due) return;
  polling = true; S.lastPoll = Date.now();
  try {
    const before = JSON.stringify([S.snap.picks && S.snap.picks.filter(k => k.player_id).length, l.phase, S.snap.trades.length]);
    await loadSnap();
    if ((S.tab === 'matchup' || (S.tab === 'lineup' && !S.ed)) && l.phase !== 'draft') await loadWeek();
    const after = JSON.stringify([S.snap.picks && S.snap.picks.filter(k => k.player_id).length, L().phase, S.snap.trades.length]);
    if (!typing && (before !== after || S.tab === 'matchup' || l.phase === 'draft')) render();
    if (L().phase !== l.phase) { const tabs = tabsFor(L()).map(t => t[0]); if (!tabs.includes(S.tab)) { S.tab = tabs[0]; setHash(); render(); } }
  } catch (e) {} finally { polling = false; }
}, 1000);

/* ---------- boot ---------- */
async function boot() {
  // returning from the email confirmation link
  if (/access_token=/.test(location.hash)) {
    const q = new URLSearchParams(location.hash.slice(1));
    try { const u = await fetch(CFG.url + '/auth/v1/user', { headers: { apikey: CFG.key, Authorization: 'Bearer ' + q.get('access_token') } }).then(r => r.json());
      saveSess({ access_token: q.get('access_token'), refresh_token: q.get('refresh_token'), user: u }); toast('Email confirmed. You’re signed in.'); } catch (e) {}
    history.replaceState(null, '', location.pathname);
  } else if (/error_description=/.test(location.hash)) {
    toast(decodeURIComponent((location.hash.match(/error_description=([^&]+)/) || [])[1] || 'Sign-in link failed').replace(/\+/g, ' '), true);
    history.replaceState(null, '', location.pathname);
  }
  if (!sess) { render(); return; }
  const h = readHash();
  if (h) return openLeague(h.lid, h.tab);
  render();
  try { await loadLeagues(); } catch (e) { toast(e.message, true); }
  render();
}
boot();
