/* Theme picker. Loaded in <head> so the saved look is applied before anything draws.
   The choice is saved on this phone right away and on the person's account (auth user metadata),
   so it follows them to any device they sign in on. */
const THEMES = [
  ['broadcast', 'Sunday Broadcast', 'The original: TV-graphics dark mode', '#06080c', 'DCL'],
  ['side', '8-Bit', 'Bricks, coins and blue skies', '#5c94fc', '1-1'],
  ['arcade', 'Arcade', 'Neon maze, high scores', '#000000', '1UP'],
  ['crime', 'Crime Saga', 'Sunset city, cash and missions', '#2a0f4a', 'WANTED'],
  ['block', 'Block World', 'Stone, grass and inventory slots', '#0d1430', 'CRAFT'],
];
const TKEY = 'dcl-theme';
function applyTheme(t) {
  if (!THEMES.some(x => x[0] === t)) t = 'broadcast';
  const root = document.documentElement;
  if (t === 'broadcast') root.removeAttribute('data-theme'); else root.setAttribute('data-theme', t);
  const meta = document.querySelector('meta[name=theme-color]'); if (meta) meta.content = THEMES.find(x => x[0] === t)[3];
  try { localStorage.setItem(TKEY, t); } catch (e) {}
  return t;
}
const curTheme = () => document.documentElement.getAttribute('data-theme') || 'broadcast';
try { applyTheme(localStorage.getItem(TKEY) || 'broadcast'); } catch (e) {}
// called by saveSess: an account's saved theme wins over this phone's
function themeFromUser(u) { const t = u && u.user_metadata && u.user_metadata.theme; if (t && t !== curTheme()) applyTheme(t); }

function themeDialog() {
  const el = document.createElement('div'); el.className = 'modal';
  const draw = () => {
    const on = curTheme();
    el.innerHTML = `<div class="card stack" style="max-width:560px"><div class="between"><h2>Pick your look</h2><button class="btn ghost sm" data-x>Done</button></div>
      <p class="mute small">Only changes the app for you. Everyone in the league can pick their own.</p>
      <div class="themes">${THEMES.map(([k, n, d, , tag]) => `<button class="thm ${on === k ? 'on' : ''}" data-thm="${k}"><span class="sw t-${k}"><i>${tag}</i></span><b>${n}</b><span>${d}</span></button>`).join('')}</div></div>`;
  };
  draw();
  el.addEventListener('click', async e => {
    const b = e.target.closest('[data-thm]');
    if (b) {
      const t = applyTheme(b.dataset.thm); draw();
      if (typeof sess !== 'undefined' && sess) {
        try { const u = await http('/auth/v1/user', { method: 'PUT', body: { data: { theme: t } } }); if (u && u.id) saveSess({ ...sess, user: u }); }
        catch (err) { /* saved on this phone anyway */ }
      }
      return;
    }
    if (e.target === el || e.target.closest('[data-x]')) el.remove();
  });
  document.body.appendChild(el);
}
document.addEventListener('click', e => { if (e.target.closest('[data-themes]')) { e.preventDefault(); e.stopImmediatePropagation(); themeDialog(); } }, true);
// pick up a theme chosen on another device
window.addEventListener('load', () => setTimeout(() => {
  if (typeof sess === 'undefined' || !sess) return;
  http('/auth/v1/user').then(u => { if (u && u.id) saveSess({ ...sess, user: u }); }).catch(() => {});
}, 1500));
