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

  let id = null, shown = null, shownAt = 0, left = ''; // `shown`: the photo that went to the TV before the page drew it; `left`: the zoom of the one before
  function look() {
    const img = openPhoto(), src = img && address(img), now = openId();
    if (src && current && now === shown && identity(src) !== identity(current)) { // it is on the TV already
      current = src; shown = null;
      tell({ type: 'opened', src, id, seq });
    } else if (src ? !current || identity(src) !== identity(current) : current && !photoIsOpen()) {
      current = src; seq = Date.now(); lastBeat = seq; id = now; view = 'whole'; shown = null;
      tell(src ? { type: 'show', src, id, seq } : { type: 'clear', seq });
    } else if (now && now !== id) { // the address changes before the picture does; it may be here already
      id = now; shown = null;
      const early = Date.now();
      tell({ type: 'early', id, seq: early }).then((answer) => { if (answer === 'shown' && early > seq) { seq = early; left = view; view = 'whole'; shown = now; shownAt = early; current ??= 'early'; } });
    } else if (document.visibilityState === 'visible' && Date.now() - lastBeat > 2000) {
      lastBeat = Date.now();
      const asked = seq;
      tell({ type: 'beat', seq: current ? seq : stripSeq }).then((answer) => {
        if (answer === 'resend' && !current) stripKey = '';
        if ((answer === 'resend' || answer === 'kept') && current && asked === seq) { view = 'whole'; told = ''; tell({ type: 'show', src: current, id, seq }); }
      });
    }
    neighbours(img);
    film();
    strip();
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

  // Until a photo has been opened, the TV has a row of small photos along its bottom while you browse the grid: those around the mouse, or in the middle.
  let mouse = null, stripKey = '', stripSeq = 0, stripAt = 0, stripOff = 0, drawing = false;
  document.addEventListener('mousemove', (e) => { mouse = [e.clientX, e.clientY]; }, { passive: true });
  // A finger scrolls faster than a mouse, so there the TV gets a shorter row, more often.
  const isTouched = matchMedia('(pointer: coarse)').matches;
  function strip() {
    if (photoIsOpen()) { stripKey = ''; stripSeq = stripOff = 0; return; } // the photo takes its place
    if (document.visibilityState === 'visible' && (drawing || Date.now() < stripOff || Date.now() - stripAt < (isTouched ? 90 : 250))) return;
    stripAt = Date.now();
    const tiles = new Map();
    if (document.visibilityState === 'visible') for (const a of document.querySelectorAll('a[href*="/photo/"]')) {
      const src = thumbnail(a), box = src && a.querySelector('[style*="background-image"], [data-latest-bg], img').getBoundingClientRect();
      if (box?.width && box.height) tiles.set(idOf(a), { src, id: idOf(a), box, ratio: box.width / box.height });
    }
    const all = [...tiles.values()].sort((a, b) => Math.round(a.box.top - b.box.top) || a.box.left - b.box.left), seen = all.filter((t) => area(t.box));
    if (!seen.length) {
      if (stripSeq) tell({ type: 'clear', seq: Date.now() });
      stripKey = ''; stripSeq = 0; return;
    }
    const under = mouse && seen.find(({ box }) => mouse[0] >= box.left && mouse[0] <= box.right && mouse[1] >= box.top && mouse[1] <= box.bottom);
    const off = ({ box }) => Math.hypot((box.left + box.right - innerWidth) / 2, (box.top + box.bottom - innerHeight) / 2);
    const at = all.indexOf(under ?? seen.reduce((a, b) => off(b) < off(a) ? b : a)), around = isTouched ? 8 : 14, first = Math.max(0, at - around);
    const row = all.slice(first, at + around + 1).map(({ src, id, ratio }) => ({ src, id, ratio })), key = row.map((t) => t.id).join() + at + !!under;
    if (key === stripKey) return;
    stripKey = key; stripSeq = Date.now(); drawing = true;
    tell({ type: 'strip', row, at: at - first, marked: !!under, seq: stripSeq }).then((answer) => {
      drawing = false;
      if (answer === 'kept') { stripOff = Date.now() + 3000; stripKey = ''; } // the last photo is on the TV; ask again now and then
    });
  }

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
    // The TV may be ahead of the page, or the page of what the TV was told. A zoom belongs to neither of the other photos.
    const img = openPhoto();
    if (img && !shown && current !== 'early' && !current.startsWith('video:') && identity(address(img)) !== identity(current)) return;
    const now = photoIsOpen() && visiblePart();
    if (!now || now === view || (shown && (now === left || Date.now() - shownAt < 1500))) return;
    view = now; telling = true;
    tell({ type: 'view', view: now, seq }).then(() => { telling = false; });
  }

  // Google Photos plays videos in a YouTube player, a page within the page. player.js tells from there how far it is.
  const players = new WeakMap();
  addEventListener('message', (e) => {
    if (e.origin !== 'https://youtube.googleapis.com' || !e.data?.castaway) return;
    const frame = [...document.querySelectorAll('iframe')].find((f) => f.contentWindow === e.source);
    if (frame) players.set(frame, { ...e.data.castaway, at: Date.now() });
  });
  const inPage = (v) => ({ ready: v.readyState > 0, going: !v.paused && !v.ended, time: v.currentTime, rate: v.playbackRate, muted: v.muted, silent: v.muted || !v.volume, loop: v.loop, length: v.duration, src: v.currentSrc, poster: v.poster, at: Date.now() });

  // Videos. Short silent ones are the moving part of a still photo.
  let playing = null, sending = false, lastSent = {};
  function openVideo() {
    if (!photoIsOpen()) return null;
    let best = null, most = innerWidth * innerHeight * 0.05;
    for (const e of document.querySelectorAll('video, iframe')) {
      const v = e.localName === 'video' ? inPage(e) : players.get(e), size = v?.ready ? area(e.getBoundingClientRect()) : 0;
      if (size > most && isVisible(e) && !((v.muted || v.loop) && v.length < 4)) { most = size; best = { ...v, e }; }
    }
    return best;
  }
  function film() {
    const video = openVideo();
    if (!video) {
      if (playing) tell({ type: 'film-end', seq });
      playing = null; return;
    }
    if (!current) { seq = Date.now(); current = 'video:' + id; }
    if (sending) return;
    const now = { seq, going: video.going, time: video.time + (video.going ? (Date.now() - video.at) / 1000 * video.rate : 0), at: Date.now() };
    const expected = lastSent.time + (lastSent.going ? (now.at - lastSent.at) / 1000 * video.rate : 0);
    if (playing === video.e && now.seq === lastSent.seq && now.going === lastSent.going && Math.abs(now.time - expected) < 0.3 && now.at - lastSent.at < 500) return;
    playing = video.e; lastSent = now; sending = true;
    // The best copy that can be read in pieces: 1080p, or whatever the page itself plays, or less.
    // A video has the same address as its still picture, with another ending.
    const own = /^https:/.test(video.src) ? video.src : null, tile = [...document.querySelectorAll('a[href*="/photo/"]')].find((a) => idOf(a) === openId());
    const from = [own && /=m\d+/.test(own) ? own : null, thumbnail(tile), current, video.poster].find((s) => s && isGoogles(s));
    const size = (m) => from && identity(from) + '=' + m + (from.match(/\?.*$/)?.[0] ?? '');
    const srcs = [...new Set([size('m37'), own, size('m22'), size('m18')])].filter(Boolean);
    tell({ type: 'film', seq, srcs, time: now.time, playing: now.going, rate: video.rate, silent: video.silent }).then(() => { sending = false; });
  }

  // Firefox and Zen keep a separate sign-in for each container tab, so there everything is fetched from this tab.
  const inTab = api.runtime.getManifest().manifest_version === 2;
  api.runtime.onMessage.addListener((message, sender, reply) => {
    if (message.type === 'details') reply(details());
    if (message.type === 'get' && inTab) return readPiece(message.src, message.range);
  });

  // What this page looks like to the add-on, without any addresses: only their endings, such as "=w1439-h959-no".
  function details() {
    const ending = (src) => src.startsWith('blob:') ? 'blob' : (src.match(/^https:\/\/[^/]*?([\w-]+\.\w+)\//)?.[1] ?? '') + ' ' + (src.match(/=[^=/?]*(?=\?|$)/)?.[0].slice(0, 40) ?? '');
    const box = (e) => { const r = e.getBoundingClientRect(); return `${Math.round(r.width)}x${Math.round(r.height)} at ${Math.round(r.left)},${Math.round(r.top)}${isVisible(e) ? '' : ' unseen'}`; };
    const about = (v) => v ? `${v.ready ? 'ready' : 'not ready'} ${v.going ? 'playing' : 'still'} at ${v.time.toFixed(1)} of ${v.length?.toFixed?.(1)} s, from ${ending(v.src)}` : 'says nothing';
    const img = openPhoto(), grid = [...document.querySelectorAll('a[href*="/photo/"]')];
    return [`window ${innerWidth}x${innerHeight} x${devicePixelRatio}, a photo is ${photoIsOpen() ? '' : 'not '}open`,
      `open photo: ${img ? `${img.naturalWidth}x${img.naturalHeight}, ${box(img)}, ${ending(address(img))}` : 'none'}; view ${view}; seen as ${playing ? 'a video' : current ? 'a photo' : 'nothing'}`,
      `grid: ${grid.length}, with addresses ${grid.filter(thumbnail).length}, this one ${grid.findIndex((a) => idOf(a) === openId())}, ${ending(thumbnail(grid.find(thumbnail)) ?? '')}`,
      ...photos().filter((p) => p !== img && p.naturalWidth > 500).slice(0, 6).map((p) => `other photo: ${p.naturalWidth}x${p.naturalHeight}, ${box(p)}, ${ending(address(p))}`),
      ...[...document.querySelectorAll('video')].map((v) => `video: ${box(v)}, ${about(inPage(v))}`),
      ...[...document.querySelectorAll('iframe')].filter((f) => area(f.getBoundingClientRect())).map((f) => `frame: ${ending(f.src).split(' ')[0]}, ${box(f)}, ${about(players.get(f))}`)].join('\n');
  }

  const timers = [setInterval(look, 100), setInterval(follow, 50)];
  document.addEventListener('visibilitychange', look);
  addEventListener('pagehide', () => { if (current || stripSeq) tell({ type: 'clear', seq: Date.now() }); current = null; stripSeq = 0; });
})();
