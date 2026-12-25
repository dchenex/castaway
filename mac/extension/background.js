// Fetches the open photo with your own Google sign-in and hands it to the Mac app. Nothing goes anywhere else.
const api = globalThis.browser ?? chrome;
const inTab = api.runtime.getManifest().manifest_version === 2; // Firefox and Zen; see watch.js
if (!inTab) importScripts('read.js');
const APP = 'http://127.0.0.1:47811';
let newest = 0, leaving;

const identity = (src) => src.split('?')[0].replace(/=[^=/]*$/, '');
const pause = (ms) => new Promise((r) => setTimeout(r, ms));

// Google's image addresses end in the size to send, such as =w1439-h959-s-no-gm
const resize = (src, size) => src.replace(/=([^=/?]*)(\?.*)?$/, (all, old, rest = '') => {
  const options = old.split('-');
  if (!options.some((o) => /^[wsh]\d+$/.test(o))) return all;
  return '=' + [size, ...options.filter((o) => !/^([wsh]\d+|s|c|cc|ci|p|pp|n|nu)$/.test(o))].join('-') + rest; // s stretches to exactly that size; c, p and n crop
});
const at4K = (src) => resize(src, 'w3840-h2160'), original = (src) => resize(src, 's0');

const toApp = (path, seq, body) => fetch(APP + path, { method: 'POST', headers: { 'X-Seq': String(seq), 'X-Version': api.runtime.getManifest().version }, body });

const read = (src, tab, range) => inTab ? api.tabs.sendMessage(tab, { type: 'get', src, range }) : readPiece(src, range);
async function photo(src, tab) {
  const { blob } = await read(src, tab);
  if (!/^image\//.test(blob.type)) throw new Error(`not a photo: ${blob.type}`);
  return blob;
}

async function pass(blob, seq, step, kind = '') {
  const photo = await blob;
  if (seq !== newest) return;
  const answer = await toApp(`/photo?step=${step}${kind}`, seq, photo);
  if (kind && answer.status === 403) await toApp(`/photo?step=${step}`, seq, photo); // app 0.13 or older
}

// 4K copies of the photos around the open one, the latest used last.
const kept = new Map();
function sharp(src, id, tab) {
  const key = identity(src);
  let copy = kept.get(key);
  if (!copy) {
    copy = { photo: photo(at4K(src), tab) };
    copy.photo.then(() => { copy.done = true; }, () => { if (kept.get(key) === copy) kept.delete(key); });
  }
  copy.src = src;
  if (id) copy.id = id;
  kept.delete(key); kept.set(key, copy);
  if (kept.size > 8) kept.delete(kept.keys().next().value);
  return copy.photo;
}

// How long things took and what Google answered, for the details someone can copy. Never any addresses.
const notes = [];
const note = (text) => { notes.push(text); if (notes.length > 25) notes.shift(); };

let open = {};
async function show({ src, id, seq }, tab) {
  open = { src, seq };
  const began = Date.now(), since = (what) => note(`${what} after ${Date.now() - began} ms`);
  // The copy already on screen arrives at once; the 4K one replaces it a moment later.
  const ahead = kept.get(identity(src))?.done, quick = ahead || at4K(src) === src ? null : photo(src, tab).then((p) => pass(p, seq, 1)).then(() => since('small copy')).catch(() => {});
  await sharp(src, id, tab).then((p) => pass(p, seq, 2, ahead ? '&ahead' : '')).then(() => since(ahead ? '4K, loaded ahead,' : '4K')).catch((e) => note(`4K failed: ${e.message}`));
  await quick;
}

// The row of small photos, drawn into a picture as large as the TV, so that every kind of TV can show it.
// A phone makes it half as large, which is still what a TV's browser draws.
const half = globalThis.isPhone ? 0.5 : 1;
const small = new Map();
function tiny(src, tab) {
  const key = identity(src);
  let one = small.get(key);
  if (!one) {
    one = {};
    one.ready = photo(resize(src, `w${1360 * half}-h${340 * half}`), tab).then(createImageBitmap).then((image) => { one.image = image; }, () => { if (small.get(key) === one) small.delete(key); });
  }
  small.delete(key); small.set(key, one);
  if (small.size > 400) small.delete(small.keys().next().value);
  return one;
}
async function strip({ row, at, marked, seq }, tab) {
  const things = row.map(({ src, ratio }) => ({ ratio, one: tiny(src, tab) })), all = Promise.all(things.map((t) => t.one.ready));
  const W = 3840 * half, H = 2160 * half, tall = 340 * half, gap = 24 * half, top = H - tall - 70 * half;
  const draw = async (step) => {
    if (seq !== newest) return;
    const canvas = new OffscreenCanvas(W, H), g = canvas.getContext('2d'), wide = things.map(({ ratio, one }) => Math.round(tall * (one.image ? one.image.width / one.image.height : ratio)));
    g.fillRect(0, 0, W, H); g.imageSmoothingQuality = 'high';
    const total = wide.reduce((a, b) => a + b + gap, -gap), before = wide.slice(0, at).reduce((a, b) => a + b + gap, 0);
    let x = Math.round(total <= W - 2 * gap ? (W - total) / 2 : Math.min(gap, Math.max(W - gap - total, W / 2 - before - wide[at] / 2)));
    things.forEach(({ one }, i) => {
      if (x < W && x + wide[i] > 0) {
        g.fillStyle = '#1c1c1c';
        if (one.image) g.drawImage(one.image, x, top, wide[i], tall); else g.fillRect(x, top, wide[i], tall);
        if (marked && i === at) { g.strokeStyle = '#fff'; g.lineWidth = 10 * half; g.strokeRect(x - 5 * half, top - 5 * half, wide[i] + 10 * half, tall + 10 * half); }
      }
      x += wide[i] + gap;
    });
    await pass(canvas.convertToBlob({ type: 'image/jpeg', quality: 0.92 }), seq, step, '&row');
  };
  const slow = await Promise.race([all.then(() => false), pause(globalThis.isPhone ? 60 : 250).then(() => true)]);
  if (!slow) return draw(2);
  await draw(1); // with what is there, so that the row keeps up with the scrolling. The rest follows, unless it has moved on by then
  Promise.race([all, pause(5000)]).then(() => draw(2)).catch(() => {});
}

async function handle(message, tab) {
  const { type, seq } = message;
  if (type === 'show') {
    newest = seq; endFilm();
    await api.storage.session.set({ tab });
    await show(message, tab);
  } else if (type === 'strip') {
    await leaving;
    const answer = await (await toApp('/beat', seq)).text();
    if (answer === 'off' || answer === 'kept') return answer; // the TV keeps the last photo
    newest = seq; endFilm();
    await api.storage.session.set({ tab });
    await strip(message, tab);
  } else if (type === 'early') {
    const copy = [...kept.values()].find((c) => c.id === message.id);
    if (!copy?.done) return 'none';
    newest = seq; endFilm();
    open = { src: copy.src, seq };
    const began = Date.now();
    await pass(copy.photo, seq, 2, '&ahead'); note(`4K, before the page drew it, after ${Date.now() - began} ms`);
    return 'shown';
  } else if (type === 'opened') { // the one that 'early' has shown already
    if (open.seq === seq) open.src = message.src;
  } else if (type === 'likely') {
    if (await (await toApp('/beat', 0)).text() !== 'off') await sharp(message.src, message.id, tab);
  } else if (type === 'near') {
    if (await (await toApp('/beat', seq)).text() === 'off') return; // nobody is watching
    await kept.get(identity(open.src || ''))?.photo.catch(() => {}); // the open photo goes first
    if (seq === newest) await Promise.allSettled(message.near.map(({ src, id }) => sharp(src, id, tab)));
  } else if (type === 'view') {
    if (seq < newest) return; // another photo is open by now
    await toApp('/view', seq, message.view);
    if (message.view !== 'whole' && open.seq === seq && !open.whole) { // the first zoom needs more pixels
      const zoomed = open; zoomed.whole = true; // this may take long, and be too late then
      photo(original(zoomed.src), tab).then((p) => { if (open === zoomed) return pass(p, seq, 3); }).catch((e) => console.warn(e.message));
    }
  } else if (type === 'film') {
    newest = seq;
    await playFilm(message, tab);
  } else if (type === 'film-end') {
    endFilm();
    await toApp('/film-end', seq);
  } else if (type === 'clear') {
    endFilm();
    leaving = toApp('/clear', seq).then((r) => r.text()).then((answer) => { if (answer !== 'kept' && newest < seq) newest = seq; }).catch(() => {}); // a better copy of one that stays may still come. The app may be closed
    await leaving;
  } else if (type === 'details') {
    const p = await kept.get(identity(open.src || ''))?.photo.catch(() => null), size = p && await createImageBitmap(p).catch(() => null);
    return [`4K copy: ${p ? `${size?.width}x${size?.height}, ${Math.round(p.size / 1000)} kB, ${p.type}` : 'none'}`, `loaded ahead: ${[...kept.values()].filter((c) => c.done).length} of ${kept.size}`, ...notes].join('\n');
  } else if (type === 'beat') {
    if (!film) await hush(tab, false);
    return (await toApp('/beat', seq)).text();
  }
}

// Videos: the app asks for the pieces it needs, and gets them from Google through here.
let film = null;
async function playFilm({ seq, srcs, time, playing, rate, silent }, tab) {
  const key = seq + srcs.join();
  const before = film?.key === key ? film : null;
  // If none could be read, perhaps the network was gone for a moment. Try again, but less and less often.
  if (!before || (before.failed && Date.now() - before.failed > before.wait)) film = { key, seq, tab, wait: before ? Math.min(before.wait * 2, 60000) : 2000, ready: choose(srcs, tab) };
  const mine = film, best = await mine.ready;
  if (!best) { mine.failed ??= Date.now(); return; }
  if (film !== mine) return;
  const answer = await (await toApp('/film', seq, JSON.stringify({ source: identity(best.src), type: best.type, size: best.size, time, playing, rate, silent }))).text();
  if (film !== mine) return;
  if (!mine.feeding) { mine.feeding = true; feed(mine, best.src); }
  await hush(tab, answer === 'sound');
}
const sizeOf = (src) => src.match(/=(m\d+)(?:\?|$)/)?.[1] ?? 'as the page plays it';
async function choose(srcs, tab) {
  for (const src of srcs) {
    try {
      const { size, type } = await read(src, tab, [0, 1]);
      note(`video ${sizeOf(src)}: ${type}, ${size} bytes`);
      if (size > 0 && /^(video\/|application\/octet-stream)/.test(type)) return { src, size, type };
    } catch (e) { note(`video ${sizeOf(src)}: ${e.message}`); } // not offered in this size
  }
  return null;
}
async function feed(mine, src) {
  while (film === mine) {
    try {
      const wanted = await (await toApp('/want', mine.seq)).text();
      if (!wanted) { await pause(100); continue; }
      const [first, last] = wanted.split('-').map(Number);
      const { blob } = await read(src, mine.tab, [first, last]);
      if (film === mine) await toApp(`/bytes?from=${first}`, mine.seq, blob);
    } catch { await pause(500); } // asked for again
  }
}
function endFilm() { if (film) hush(film.tab, false); film = null; }

// The TV plays the sound, a moment later than the Mac would. Hearing both is an echo, so the tab is muted meanwhile.
let hushed = null;
async function hush(tab, on) {
  try {
    if (on && hushed === null) {
      hushed = tab;
      if ((await api.tabs.get(tab)).mutedInfo?.muted) return;
      await api.storage.session.set({ hushed: tab });
      await api.tabs.update(tab, { muted: true });
    } else if (!on) {
      hushed = null;
      const was = (await api.storage.session.get('hushed')).hushed;
      if (was === undefined) return;
      await api.storage.session.remove('hushed');
      await api.tabs.update(was, { muted: false });
    }
  } catch { /* the tab is gone */ }
}

api.runtime.onMessage.addListener((message, sender, reply) => {
  handle(message, sender.tab?.id).then(reply, () => reply(null)); // the app is probably not open
  return true;
});

api.tabs.onRemoved.addListener(async (id) => {
  const { tab } = await api.storage.session.get('tab');
  if (id === tab) { film = null; hushed = null; newest = Date.now(); toApp('/clear', newest).catch(() => {}); }
});
