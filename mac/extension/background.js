// Fetches the open photo with your own Google sign-in and hands it to the Mac app. Nothing goes anywhere else.
const api = globalThis.browser ?? chrome;
const inTab = api.runtime.getManifest().manifest_version === 2; // Firefox and Zen; see watch.js
if (!inTab) importScripts('read.js');
const APP = 'http://127.0.0.1:47811';
let newest = 0;

const identity = (src) => src.split('?')[0].replace(/=[^=/]*$/, '');
const pause = (ms) => new Promise((r) => setTimeout(r, ms));

// Google's image addresses end in the size to send, such as =w1439-h959-s-no-gm
const resize = (src, size) => src.replace(/=([^=/?]*)(\?.*)?$/, (all, old, rest = '') => {
  const options = old.split('-');
  if (!options.some((o) => /^[wsh]\d+$/.test(o))) return all;
  return '=' + [size, ...options.filter((o) => !/^([wsh]\d+|c|cc|ci|p|pp|n|nu)$/.test(o))].join('-') + rest; // c, p and n crop
});
const at4K = (src) => resize(src, 'w3840-h2160'), original = (src) => resize(src, 's0').replace('=s0-s-', '=s0-');

const toApp = (path, seq, body) => fetch(APP + path, { method: 'POST', headers: { 'X-Seq': String(seq), 'X-Version': api.runtime.getManifest().version }, body });

const read = (src, tab, range) => inTab ? api.tabs.sendMessage(tab, { type: 'get', src, range }) : readPiece(src, range);
async function photo(src, tab) {
  const { blob } = await read(src, tab);
  if (!/^image\//.test(blob.type)) throw new Error(`not a photo: ${blob.type}`);
  return blob;
}

async function pass(blob, seq, step, ahead) {
  const photo = await blob;
  if (seq === newest) await toApp(`/photo?step=${step}${ahead ? '&ahead' : ''}`, seq, photo);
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
  if (id) copy.id = id;
  kept.delete(key); kept.set(key, copy);
  if (kept.size > 8) kept.delete(kept.keys().next().value);
  return copy.photo;
}

let open = {};
async function show({ src, id, seq }, tab) {
  open = { src, seq };
  // The copy already on screen arrives at once; the 4K one replaces it a moment later.
  const ahead = kept.get(identity(src))?.done, quick = ahead || at4K(src) === src ? null : photo(src, tab).then((p) => pass(p, seq, 1)).catch(() => {});
  await sharp(src, id, tab).then((p) => pass(p, seq, 2, ahead)).catch((e) => console.warn(e.message));
  await quick;
}

async function handle(message, tab) {
  const { type, seq } = message;
  if (type === 'show') {
    newest = seq; endFilm();
    await api.storage.session.set({ tab });
    await show(message, tab);
  } else if (type === 'early') {
    const copy = [...kept.values()].find((c) => c.id === message.id);
    if (!copy?.done) return 'none';
    newest = seq; endFilm();
    await pass(copy.photo, seq, 2, true);
    return 'shown';
  } else if (type === 'opened') { // the one that 'early' has shown already
    open = { src: message.src, seq };
  } else if (type === 'likely') {
    if (await (await toApp('/beat', 0)).text() !== 'off') await sharp(message.src, message.id, tab);
  } else if (type === 'near') {
    if (await (await toApp('/beat', seq)).text() === 'off') return; // nobody is watching
    await kept.get(identity(open.src || ''))?.photo.catch(() => {}); // the open photo goes first
    if (seq === newest) await Promise.allSettled(message.near.map(({ src, id }) => sharp(src, id, tab)));
  } else if (type === 'view') {
    await toApp('/view', seq, message.view);
    if (message.view !== 'whole' && open.seq <= seq && !open.whole) { // the first zoom needs more pixels
      const zoomed = open; zoomed.whole = true;
      photo(original(zoomed.src), tab).then((p) => { if (open === zoomed) return pass(p, seq, 3); }).catch((e) => console.warn(e.message));
    }
  } else if (type === 'film') {
    newest = seq;
    await playFilm(message, tab);
  } else if (type === 'film-end') {
    endFilm();
    await toApp('/film-end', seq);
  } else if (type === 'clear') {
    newest = seq; endFilm();
    await toApp('/clear', seq);
  } else if (type === 'beat') {
    if (!film) await hush(tab, false);
    return (await toApp('/beat', seq)).text();
  }
}

// Videos: the app asks for the pieces it needs, and gets them from Google through here.
let film = null;
async function playFilm({ seq, srcs, time, playing, rate, silent }, tab) {
  const key = seq + srcs.join();
  if (film?.key !== key) film = { key, seq, tab, ready: choose(srcs, tab) };
  const mine = film, best = await mine.ready;
  if (!best || film !== mine) return;
  const answer = await (await toApp('/film', seq, JSON.stringify({ source: identity(best.src), type: best.type, size: best.size, time, playing, rate, silent }))).text();
  if (film !== mine) return;
  if (!mine.feeding) { mine.feeding = true; feed(mine, best.src); }
  await hush(tab, answer === 'sound');
}
async function choose(srcs, tab) {
  for (const src of srcs) {
    try {
      const { size, type } = await read(src, tab, [0, 1]);
      if (size > 0 && /^(video\/|application\/octet-stream)/.test(type)) return { src, size, type };
    } catch { /* not offered in this size */ }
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
  if (id === tab) { newest = Date.now(); film = null; hushed = null; toApp('/clear', newest).catch(() => {}); }
});
