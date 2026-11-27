/* Look + account menu. Loaded in <head> so the saved look is applied before anything draws.
   The look is saved on this device right away and on the account, with the time it was picked,
   so the newest choice wins on every device (an older account value can't undo a new pick). */
const THEMES = [
  ['broadcast', 'Sunday Night', 'Navy and pylon orange. The default.', '#0f1b2d', 'DCL'],
  ['sleeper', 'Sleeper style', 'Slate and mint, pill tabs. Feels like the Sleeper app.', '#181c28', 'PPR'],
  ['side', '8-Bit', 'Bricks, coins and blue skies', '#5c94fc', '1-1'],
  ['arcade', 'Arcade', 'Neon maze, high scores', '#000000', '1UP'],
  ['crime', 'Crime Saga', 'Sunset city, cash and missions', '#2a0f4a', 'WANTED'],
  ['block', 'Block World', 'Stone, grass and inventory slots', '#0d1430', 'CRAFT'],
];
const TKEY = 'dcl-theme', TAT = 'dcl-theme-at';
function applyTheme(t) {
  if (!THEMES.some(x => x[0] === t)) t = 'broadcast';
  const root = document.documentElement;
  if (t === 'broadcast') root.removeAttribute('data-theme'); else root.setAttribute('data-theme', t);
  const meta = document.querySelector('meta[name=theme-color]'); if (meta) meta.content = THEMES.find(x => x[0] === t)[3];
  try { localStorage.setItem(TKEY, t); } catch (e) {}
  return t;
}
const curTheme = () => document.documentElement.getAttribute('data-theme') || 'broadcast';
const localAt = () => { try { return Number(localStorage.getItem(TAT)) || 0; } catch (e) { return 0; } };
try { applyTheme(localStorage.getItem(TKEY) || 'broadcast'); } catch (e) {}
// called by saveSess: use the account's look only if it was picked more recently than this device's
function themeFromUser(u) {
  const md = (u && u.user_metadata) || {}; if (!md.theme) return;
  const at = Number(md.theme_at) || 0;
  if (at >= localAt() && md.theme !== curTheme()) { applyTheme(md.theme); try { localStorage.setItem(TAT, String(at)); } catch (e) {} }
}
async function pickTheme(t) {
  const at = Date.now(); applyTheme(t); try { localStorage.setItem(TAT, String(at)); } catch (e) {}
  if (typeof sess !== 'undefined' && sess) {
    try { const u = await http('/auth/v1/user', { method: 'PUT', body: { data: { theme: t, theme_at: at } } }); if (u && u.id) saveSess({ ...sess, user: u }); }
    catch (err) { /* kept on this device either way */ }
  }
}
const themeGrid = () => `<div class="themes">${THEMES.map(([k, n, d, , tag]) => `<button class="thm ${curTheme() === k ? 'on' : ''}" data-thm="${k}" aria-pressed="${curTheme() === k}"><span class="sw t-${k}"><i>${tag}</i></span><b>${n}</b><span>${d}</span></button>`).join('')}</div>`;

/* account sheet: your look, your leagues, sign out */
function closeAccount() { const s = document.getElementById('acctsheet'); if (s) { s.remove(); document.body.classList.remove('noscroll'); } }
function accountSheet() {
  closeAccount();
  const el = document.createElement('div'); el.className = 'sheetwrap open'; el.id = 'acctsheet';
  const draw = () => {
    const u = (typeof sess !== 'undefined' && sess && sess.user) || {}; const md = u.user_metadata || {};
    el.innerHTML = `<div class="sheet" role="dialog" aria-label="Account"><div class="grab" data-x></div><div class="acc">
      <div class="who"><span class="acct">${typeof initials === 'function' ? initials() : ''}</span><div class="grow" style="min-width:0"><b class="ell" style="display:block">${esc(md.name || 'You')}</b><span class="small mute ell" style="display:block">${esc(u.email || '')}</span></div>
        <button class="btn ghost sm" data-x>Done</button></div>
      <section class="sec"><h3>Look</h3><p class="small mute">Only changes the app for you. It's saved to your account, so it follows you to any phone.</p>${themeGrid()}</section>
      ${u.id ? `<div class="acc-list"><button data-acc="home">Your leagues <span class="dim" aria-hidden="true">›</span></button><button data-acc="signout" class="bad">Sign out</button></div>` : ''}
    </div></div>`;
  };
  draw();
  el.addEventListener('click', async e => {
    const b = e.target.closest('[data-thm]'); if (b) { await pickTheme(b.dataset.thm); draw(); return; }
    const a = e.target.closest('[data-acc]');
    if (a) { closeAccount(); if (a.dataset.acc === 'home') handlers.home(); else handlers.signout(); return; }
    if (e.target === el || e.target.closest('[data-x]')) closeAccount();
  });
  document.body.appendChild(el); document.body.classList.add('noscroll');
}
document.addEventListener('click', e => { if (e.target.closest('[data-account],[data-themes]')) { e.preventDefault(); e.stopImmediatePropagation(); accountSheet(); } }, true);
document.addEventListener('keydown', e => { if (e.key === 'Escape') closeAccount(); });
// pick up a look chosen on another device
window.addEventListener('load', () => setTimeout(() => {
  if (typeof sess === 'undefined' || !sess) return;
  http('/auth/v1/user').then(u => { if (u && u.id) saveSess({ ...sess, user: u }); }).catch(() => {});
}, 1500));
