// Runs inside Google Photos next to watch.js. Describes how the page for phones is built, never what is on it, and
// fetches for worker.js where Safari does not let that do it.
(() => {
  const api = globalThis.browser ?? chrome;
  let last = '', count = 0;
  const path = () => '/' + location.pathname.split('/').filter(Boolean).map((p) => /^[a-z]{1,12}$/.test(p) ? p : `(${p.length})`).join('/');
  const ending = (src) => (src.match(/^https:\/\/[^/]*?([\w-]+\.\w+)\//)?.[1] ?? src.split(':')[0]) + ' ' + (src.match(/=[^=/?]*(?=\?|$)/)?.[0].slice(0, 40) ?? '');
  function describe(e) {
    const r = e.getBoundingClientRect(), back = getComputedStyle(e).backgroundImage.match(/url\(["']?(.*?)["']?\)/)?.[1];
    return `${e.localName} ${Math.round(r.width)}x${Math.round(r.height)}${e.currentSrc ? ' shows ' + ending(e.currentSrc) : ''}${back ? ' behind ' + ending(back) : ''}`;
  }
  setInterval(() => {
    if (document.visibilityState !== 'visible') return;
    const now = path();
    if (now === last || count >= 40) return;
    last = now; count++;
    setTimeout(() => {
      const text = `address ${now}, links to photos ${document.querySelectorAll('a[href*="/photo/"]').length}, images ${document.images.length}. In the middle: `
        + document.elementsFromPoint(innerWidth / 2, innerHeight / 2).slice(0, 6).map(describe).join(' < ');
      try { api.runtime.sendMessage({ type: 'phone-page', text }).catch(() => {}); } catch { /* the app was updated */ }
    }, 1500);
  }, 300);

  api.runtime.onMessage.addListener((message, sender, reply) => {
    if (message.type !== 'phone-get') return;
    (async () => {
      const r = await fetch(message.url, { credentials: 'include', ...(message.range && { headers: { Range: message.range } }) });
      if (!r.ok) throw new Error(`answered ${r.status}`);
      const blob = await r.blob();
      const data = await new Promise((done) => { const f = new FileReader(); f.onload = () => done(f.result.split(',')[1]); f.readAsDataURL(blob); });
      return { data, status: r.status, type: r.headers.get('content-type') ?? '', part: r.headers.get('content-range') };
    })().then(reply, (e) => reply({ error: e.message }));
    return true;
  });
})();
