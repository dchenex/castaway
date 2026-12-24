// Runs inside Google Photos. Notices which photo or video is open on its own, and says so.
(() => {
  const api = globalThis.browser ?? chrome;
  let current = null, seq = 0, lastBeat = 0;

  // Google Photos gives an opened photo its own address, such as /photo/… or /album/…/photo/…
  const openId = () => document.visibilityState === 'visible' ? location.pathname.match(/\/photo\/([^/]+)/)?.[1] ?? null : null;
  const photoIsOpen = () => openId() !== null;
  const isGoogles = (src) => /^https:\/\/[^/]+\.(googleusercontent\.com|usercontent\.google\.com)\//.test(src);
  // While zoomed in, Google Photos draws the photo as many small tiles. They are not photos.
  const isTile = (img, src) => /(^|\s)XkWAb-/.test(img.className) || /=(?:[^=/?]*-)?x\d+-y\d+/.test(src);

  const area = (r) => Math.max(0, Math.min(r.right, innerWidth) - Math.max(r.left, 0)) * Math.max(0, Math.min(r.bottom, innerHeight) - Math.max(r.top, 0));
  const isVisible = (e) => !e.checkVisibility || e.checkVisibility({ opacityProperty: true, visibilityProperty: true });
  const address = (img) => img.currentSrc || img.src;
  const photos = () => [...document.images].filter((img) => img.naturalWidth && isGoogles(address(img)) && !isTile(img, address(img)));

  // The neighbours are loaded too, so take the picture that covers most of the window.
  function openPhoto() {
    if (!photoIsOpen()) return null;
    let best = null, most = innerWidth * innerHeight * 0.05;
    for (const img of photos()) {
      const size = area(img.getBoundingClientRect());
      if (size > most && isVisible(img)) { most = size; best = img; }
    }
    return best;
  }

  // The same photo in another size has the same address up to the last "=".
  const identity = (src) => src.split('?')[0].replace(/=[^=/]*$/, '');

  function tell(message) {
    try { return api.runtime.sendMessage(message).catch(() => null); }
    catch { timers.forEach(clearInterval); return Promise.resolve(null); } // the extension was updated; this copy is done
  }

  let id = null, shown = null;
  function look() {
    const img = openPhoto(), src = img && address(img), now = openId();
    if (src && current && now === shown && identity(src) !== identity(current)) { // it is on the TV already
      current = src; shown = null;
      tell({ type: 'opened', src, id, seq });
    } else if (src ? !current || identity(src) !== identity(current) : current && !photoIsOpen()) {
      current = src; seq = Date.now(); lastBeat = seq; id = now; view = 'whole';
      tell(src ? { type: 'show', src, id, seq } : { type: 'clear', seq });
    } else if (now && now !== id) { // the address changes before the picture does; it may be here already
      id = now;
      const early = Date.now();
      tell({ type: 'early', id, seq: early }).then((answer) => { if (answer === 'shown' && early > seq) { seq = early; view = 'whole'; shown = now; current ??= 'early'; } });
    } else if (document.visibilityState === 'visible' && Date.now() - lastBeat > 2000) {
      lastBeat = Date.now();
      const asked = seq;
      tell({ type: 'beat', seq: current ? seq : 0 }).then((answer) => {
        if (answer === 'resend' && current && asked === seq) { view = 'whole'; told = ''; tell({ type: 'show', src: current, id, seq }); }
      });
    }
    neighbours(img);
    film();
  }

  const idOf = (a) => a.href.match(/\/photo\/([^/?#]+)(?=[?#]|$)/)?.[1];
  function thumbnail(a) {
    const tile = a?.querySelector('[style*="background-image"], [data-latest-bg], img');
    const src = tile && (tile.dataset.latestBg || tile.style.backgroundImage.match(/url\(["']?(.*?)["']?\)/)?.[1] || tile.src);
    return src && isGoogles(src) ? src : null;
  }

  // Resting on a photo in the grid is a good sign that it is about to be opened.
  let resting = 0;
  document.addEventListener('mouseover', (e) => {
    clearTimeout(resting);
    const a = e.target.closest?.('a[href*="/photo/"]'), src = thumbnail(a);
    if (src && !photoIsOpen()) resting = setTimeout(() => tell({ type: 'likely', src, id: idOf(a) }), 200);
  }, { passive: true });

  // The photos before and after this one: from the grid behind it, or else from what the viewer has loaded.
  let told = '', lastAt = -1, step = 1;
  function neighbours(img) {
    if (!img || !current) return;
    const near = [], moved = (at) => { if (lastAt >= 0 && at !== lastAt) step = at < lastAt ? -1 : 1; lastAt = at; };
    const grid = [...document.querySelectorAll('a[href*="/photo/"]')], at = id ? grid.findIndex((a) => idOf(a) === id) : -1;
    if (at >= 0) {
      moved(at); // two further on in the same direction, and one back
      for (const a of [grid[at + step], grid[at + 2 * step], grid[at - step]]) { const src = thumbnail(a); if (src) near.push({ src, id: idOf(a) }); }
    }
    if (!near.length) {
      const all = photos().filter((p) => p.naturalWidth > 500 || p.naturalHeight > 500), here = all.indexOf(img);
      for (const p of [all[here + 1], all[here - 1], all[here + 2]]) if (p && identity(address(p)) !== identity(current)) near.push({ src: address(p) });
    }
    const key = seq + near.map((n) => identity(n.src)).join();
    if (near.length && key !== told) { told = key; tell({ type: 'near', near, seq }); }
  }

  // Which part of the photo is in the window: 'whole', or x, y, width and height as shares of the photo.
  let view = 'whole', telling = false;
  function visiblePart() {
    const zoomed = [...document.querySelectorAll('.XkWAb-GfpNfc')].find((e) => area(e.getBoundingClientRect()) && isVisible(e));
    const e = zoomed ?? openPhoto();
    if (!e) return null;
    let { left, top, width, height } = e.getBoundingClientRect();
    if (!zoomed && getComputedStyle(e).objectFit === 'contain') { // the photo may be smaller than its frame
      const scale = Math.min(width / e.naturalWidth, height / e.naturalHeight), w = e.naturalWidth * scale, h = e.naturalHeight * scale;
      left += (width - w) / 2; top += (height - h) / 2; width = w; height = h;
    }
    const frame = { left: 0, top: 0, right: innerWidth, bottom: innerHeight };
    for (let p = e.parentElement; p && p !== document.body; p = p.parentElement) {
      if (!/hidden|clip|auto|scroll/.test(getComputedStyle(p).overflow)) continue;
      const r = p.getBoundingClientRect();
      if (!r.width || !r.height) continue;
      frame.left = Math.max(frame.left, r.left); frame.top = Math.max(frame.top, r.top);
      frame.right = Math.min(frame.right, r.right); frame.bottom = Math.min(frame.bottom, r.bottom);
    }
    // Larger than the window means zoomed. A photo sliding past is only partly visible, but not larger.
    if (width <= (frame.right - frame.left) * 1.02 && height <= (frame.bottom - frame.top) * 1.02) return 'whole';
    const x = Math.max(0, frame.left - left), y = Math.max(0, frame.top - top);
    const w = Math.min(width, frame.right - left) - x, h = Math.min(height, frame.bottom - top) - y;
    if (w <= 0 || h <= 0) return null;
    return [x / width, y / height, w / width, h / height].map((n) => n.toFixed(4)).join();
  }
  function follow() {
    if (!current || telling || playing) return;
    const now = photoIsOpen() && visiblePart();
    if (!now || now === view) return;
    view = now; telling = true;
    tell({ type: 'view', view: now, seq }).then(() => { telling = false; });
  }

  // Videos. Short silent ones are the moving part of a still photo.
  let playing = null, sending = false, lastSent = {};
  function film() {
    const video = photoIsOpen() ? [...document.querySelectorAll('video')].find((v) => v.readyState && isVisible(v)
      && area(v.getBoundingClientRect()) > innerWidth * innerHeight * 0.05 && !((v.muted || v.loop) && v.duration < 4)) : null;
    if (!video) {
      if (playing) tell({ type: 'film-end', seq });
      playing = null; return;
    }
    if (!current) { seq = Date.now(); current = 'video:' + id; }
    if (sending) return;
    const now = { seq, going: !video.paused && !video.ended, time: video.currentTime, at: Date.now() };
    const expected = lastSent.time + (lastSent.going ? (now.at - lastSent.at) / 1000 * video.playbackRate : 0);
    if (playing === video && now.seq === lastSent.seq && now.going === lastSent.going && Math.abs(now.time - expected) < 0.3 && now.at - lastSent.at < 500) return;
    playing = video; lastSent = now; sending = true;
    // The best copy that can be read in pieces: 1080p, or whatever the page itself plays, or less.
    const own = isGoogles(video.currentSrc) ? video.currentSrc : null, still = isGoogles(current) ? current : isGoogles(video.poster) ? video.poster : null;
    const from = own && /=m\d+/.test(own) ? own : still, size = (m) => from && identity(from) + '=' + m + (from.match(/\?.*$/)?.[0] ?? '');
    const srcs = [...new Set([size('m37'), own, size('m22'), size('m18')])].filter(Boolean);
    tell({ type: 'film', seq, srcs, time: now.time, playing: now.going, rate: video.playbackRate, silent: video.muted || !video.volume }).then(() => { sending = false; });
  }

  // Firefox and Zen keep a separate sign-in for each container tab, so there everything is fetched from this tab.
  if (api.runtime.getManifest().manifest_version === 2) {
    api.runtime.onMessage.addListener((message) => message.type === 'get' ? readPiece(message.src, message.range) : undefined);
  }

  const timers = [setInterval(look, 100), setInterval(follow, 50)];
  document.addEventListener('visibilitychange', look);
  addEventListener('pagehide', () => { if (current) tell({ type: 'clear', seq: Date.now() }); current = null; });
})();
