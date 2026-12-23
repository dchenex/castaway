// Runs inside Google Photos. Notices which photo is open on its own, and says so.
(() => {
  const api = globalThis.browser ?? chrome;
  let current = null, seq = 0, lastBeat = 0;

  // Google Photos gives an opened photo its own address, such as /photo/… or /album/…/photo/…
  const photoIsOpen = () => /\/photo\//.test(location.pathname) && document.visibilityState === 'visible';

  // The neighbours are loaded too, so take the picture that covers most of the window.
  function openPhoto() {
    if (!photoIsOpen()) return null;
    let best = null, most = innerWidth * innerHeight * 0.05;
    for (const img of document.images) {
      const src = img.currentSrc || img.src;
      if (!/^https:\/\/[^/]+\.(googleusercontent\.com|usercontent\.google\.com)\//.test(src) || !img.naturalWidth) continue;
      if (img.checkVisibility && !img.checkVisibility({ opacityProperty: true, visibilityProperty: true })) continue;
      const r = img.getBoundingClientRect();
      const area = Math.max(0, Math.min(r.right, innerWidth) - Math.max(r.left, 0)) * Math.max(0, Math.min(r.bottom, innerHeight) - Math.max(r.top, 0));
      if (area > most) { most = area; best = src; }
    }
    return best;
  }

  // The same photo in another size has the same address up to the last "=".
  const identity = (src) => src.split('?')[0].replace(/=[^=/]*$/, '');

  function tell(message) {
    try { return api.runtime.sendMessage(message).catch(() => null); }
    catch { clearInterval(timer); return Promise.resolve(null); } // the extension was updated; this copy is done
  }

  function look() {
    const src = openPhoto();
    if (src ? !current || identity(src) !== identity(current) : current && !photoIsOpen()) {
      current = src; seq = Date.now(); lastBeat = seq;
      tell(src ? { type: 'show', src, seq } : { type: 'clear', seq });
    } else if (document.visibilityState === 'visible' && Date.now() - lastBeat > 2000) {
      lastBeat = Date.now();
      const asked = seq;
      tell({ type: 'beat', seq: current ? seq : 0 }).then((answer) => {
        if (answer === 'resend' && current && asked === seq) tell({ type: 'show', src: current, seq });
      });
    }
  }
  // Firefox and Zen keep a separate sign-in for each container tab, so there the photo is fetched from this tab.
  if (api.runtime.getManifest().manifest_version === 2) {
    api.runtime.onMessage.addListener((message) => message.type === 'get'
      ? fetch(message.src, { credentials: 'include' }).then((r) => { if (!r.ok) throw new Error(`photo: ${r.status}`); return r.blob(); }) : undefined);
  }

  const timer = setInterval(look, 200);
  document.addEventListener('visibilitychange', look);
  addEventListener('pagehide', () => { if (current) tell({ type: 'clear', seq: Date.now() }); current = null; });
})();
