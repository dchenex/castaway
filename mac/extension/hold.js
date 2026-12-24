// A button over the open photo that keeps it on the TV while you look around, and lets go again. The app decides; this only asks and shows.
(() => {
  const api = globalThis.browser ?? chrome;
  const onPhoto = () => /\/photo\/[^/]+/.test(location.pathname);
  const host = document.createElement('castaway-hold'), button = document.createElement('button');
  host.attachShadow({ mode: 'open' }).append(button);
  Object.assign(host.style, { position: 'fixed', left: '50%', transform: 'translateX(-50%)', zIndex: 2147483647, display: 'none' });
  Object.assign(button.style, { font: '600 14px system-ui, sans-serif', padding: '10px 18px', border: '0', borderRadius: '20px', cursor: 'pointer', boxShadow: '0 1px 6px rgba(0,0,0,.5)', whiteSpace: 'nowrap' });
  button.tabIndex = -1; // the arrow keys stay with Google Photos

  // Fingers tell nothing until they touch, so there the button also comes with each photo, larger and above Google's own.
  const isTouched = matchMedia('(pointer: coarse)').matches;
  if (isTouched) Object.assign(button.style, { fontSize: '16px', padding: '14px 24px', borderRadius: '26px', touchAction: 'manipulation' });
  let state = 'none', path = location.pathname, moved = Date.now(), asked = 0, asking = false; // 'free': there is a photo to hold, 'held', or 'none'
  function draw() {
    const held = state === 'held', isShown = document.visibilityState === 'visible' && (held || state === 'free' && onPhoto() && Date.now() - moved < 3000);
    host.style.display = isShown ? 'block' : 'none';
    if (!isShown) return;
    const inside = document.fullscreenElement ?? document.documentElement;
    if (host.parentNode !== inside) inside.append(host);
    host.style.bottom = document.querySelector('iframe[src*="youtube.googleapis.com"]') ? '96px' : isTouched ? 'calc(env(safe-area-inset-bottom, 0px) + 84px)' : '24px'; // clear of the player's controls
    const text = held ? 'Held on TV · Let go' : 'Hold on TV';
    if (button.textContent !== text) button.textContent = text;
    Object.assign(button.style, held ? { background: '#ffc857', color: '#1b1400' } : { background: 'rgba(32,33,36,.92)', color: '#fff' });
  }
  async function ask(set = '') {
    if (asking && !set) return;
    const mine = ++asked; asking = true; let now = 'none';
    try { now = await api.runtime.sendMessage({ type: 'hold', set }) || 'none'; }
    catch { if (!api.runtime?.id) { clearInterval(timer); host.remove(); } } // the extension was updated; this copy is done
    if (mine === asked) { state = now; asking = false; draw(); } // a click counts more than a question before it
  }
  button.addEventListener('click', (e) => { e.stopPropagation(); ask(state === 'held' ? 'off' : 'on'); });
  for (const what of ['mousedown', 'mouseup', 'pointerdown', 'pointerup', 'touchstart', 'touchend', 'dblclick']) {
    button.addEventListener(what, (e) => { e.stopPropagation(); if (what === 'mousedown') e.preventDefault(); }); // not a click on the photo
  }
  document.addEventListener('mousemove', () => { moved = Date.now(); draw(); }, { passive: true });
  if (isTouched) document.addEventListener('touchstart', () => { moved = Date.now(); draw(); }, { passive: true, capture: true });
  document.addEventListener('visibilitychange', () => ask());
  const timer = setInterval(() => {
    if (isTouched && path !== location.pathname) { path = location.pathname; moved = Date.now(); }
    if (document.visibilityState === 'visible' && (state === 'held' || onPhoto())) ask(); else draw();
  }, 1000);
  ask();
})();
