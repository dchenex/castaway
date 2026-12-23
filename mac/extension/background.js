// Fetches the open photo with your own Google sign-in and hands it to the Mac app. Nothing goes anywhere else.
const APP = 'http://127.0.0.1:47811';
let newest = 0;

// Google's image addresses end in the size to send, such as =w1439-h959-s-no-gm
const at4K = (src) => src.replace(/=([^=/?]*)(\?.*)?$/, (all, size, rest = '') =>
  /(^|-)[wh]\d+/.test(size) ? `=${size.replace(/(^|-)w\d+/, '$1w3840').replace(/(^|-)h\d+/, '$1h2160')}${rest}`
    : /(^|-)s\d+/.test(size) ? `=${size.replace(/(^|-)s\d+/, '$1s3840')}${rest}` : all);

const toApp = (path, seq, body) => fetch(APP + path, { method: 'POST', headers: { 'X-Seq': String(seq) }, body });

async function pass(src, seq, step) {
  const r = await fetch(src, { credentials: 'include' });
  if (!r.ok || !/^image\//.test(r.headers.get('content-type') || '')) throw new Error(`photo: ${r.status}`);
  const photo = await r.blob();
  if (seq === newest) await toApp(`/photo?step=${step}`, seq, photo);
}

async function show(src, seq) {
  // The copy already on screen arrives at once; the 4K one replaces it a moment later.
  const sharp = at4K(src), quick = sharp === src ? Promise.resolve() : pass(src, seq, 1).catch(() => {});
  await pass(sharp, seq, 2).catch(async (e) => { console.warn(e.message); await quick; });
  await quick;
}

async function handle(message, tab) {
  if (message.type === 'show') {
    newest = message.seq;
    await chrome.storage.session.set({ tab });
    await show(message.src, message.seq);
  } else if (message.type === 'clear') {
    newest = message.seq;
    await toApp('/clear', message.seq);
  } else if (message.type === 'beat') {
    return (await toApp('/beat', message.seq)).text();
  }
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  handle(message, sender.tab?.id).then(reply, () => reply(null)); // the app is probably not open
  return true;
});

chrome.tabs.onRemoved.addListener(async (id) => {
  const { tab } = await chrome.storage.session.get('tab');
  if (id === tab) { newest = Date.now(); toApp('/clear', newest).catch(() => {}); }
});
