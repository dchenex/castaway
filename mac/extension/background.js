// Fetches the open photo with your own Google sign-in and hands it to the Mac app. Nothing goes anywhere else.
const api = globalThis.browser ?? chrome;
const inTab = api.runtime.getManifest().manifest_version === 2; // Firefox and Zen; see watch.js
const APP = 'http://127.0.0.1:47811';
let newest = 0;

// Google's image addresses end in the size to send, such as =w1439-h959-s-no-gm
const at4K = (src) => src.replace(/=([^=/?]*)(\?.*)?$/, (all, size, rest = '') =>
  /(^|-)[wh]\d+/.test(size) ? `=${size.replace(/(^|-)w\d+/, '$1w3840').replace(/(^|-)h\d+/, '$1h2160')}${rest}`
    : /(^|-)s\d+/.test(size) ? `=${size.replace(/(^|-)s\d+/, '$1s3840')}${rest}` : all);

const toApp = (path, seq, body) => fetch(APP + path, { method: 'POST', headers: { 'X-Seq': String(seq), 'X-Version': api.runtime.getManifest().version }, body });

async function get(src, tab) {
  if (inTab) return api.tabs.sendMessage(tab, { type: 'get', src });
  const r = await fetch(src, { credentials: 'include' });
  if (!r.ok) throw new Error(`photo: ${r.status}`);
  return r.blob();
}

async function pass(src, seq, step, tab) {
  const photo = await get(src, tab);
  if (!/^image\//.test(photo.type)) throw new Error(`not a photo: ${photo.type}`);
  if (seq === newest) await toApp(`/photo?step=${step}`, seq, photo);
}

async function show(src, seq, tab) {
  // The copy already on screen arrives at once; the 4K one replaces it a moment later.
  const sharp = at4K(src), quick = sharp === src ? Promise.resolve() : pass(src, seq, 1, tab).catch(() => {});
  await pass(sharp, seq, 2, tab).catch(async (e) => { console.warn(e.message); await quick; });
  await quick;
}

async function handle(message, tab) {
  if (message.type === 'show') {
    newest = message.seq;
    await api.storage.session.set({ tab });
    await show(message.src, message.seq, tab);
  } else if (message.type === 'clear') {
    newest = message.seq;
    await toApp('/clear', message.seq);
  } else if (message.type === 'beat') {
    return (await toApp('/beat', message.seq)).text();
  }
}

api.runtime.onMessage.addListener((message, sender, reply) => {
  handle(message, sender.tab?.id).then(reply, () => reply(null)); // the app is probably not open
  return true;
});

api.tabs.onRemoved.addListener(async (id) => {
  const { tab } = await api.storage.session.get('tab');
  if (id === tab) { newest = Date.now(); toApp('/clear', newest).catch(() => {}); }
});
