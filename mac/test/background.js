// Runs the browser add-on's background.js on its own, with a stand-in for the browser, the Mac app and Google. Needs only Node.
const fs = require('fs'), vm = require('vm'), path = require('path'), assert = require('assert');
let appIsOpen = true, isOnline = true, now = 1e12, listener;
const calls = [], stored = {};
const chrome = {
  runtime: { getManifest: () => ({ manifest_version: 3, version: 'test' }), onMessage: { addListener: (f) => { listener = f; } } },
  storage: { session: { set: async (o) => Object.assign(stored, o), get: async (k) => ({ [k]: stored[k] }), remove: async (k) => { delete stored[k]; } } },
  tabs: { onRemoved: { addListener() {} }, get: async () => ({}), update: async () => {} },
};
const pen = new Proxy({}, { get: () => () => {}, set: () => true });
class Clock extends Date { static now() { return now; } }
const world = vm.createContext({
  chrome, Blob, setTimeout, console, Date: Clock, importScripts() {}, createImageBitmap: async () => ({ width: 4, height: 3 }),
  OffscreenCanvas: class { getContext() { return pen; } async convertToBlob() { return new Blob(['x'], { type: 'image/jpeg' }); } },
  readPiece: async (src, range) => {
    calls.push('google'); if (!isOnline) throw new TypeError('Failed to fetch');
    return range ? { size: 1000, type: 'video/mp4' } : { blob: new Blob(['x'], { type: 'image/jpeg' }) };
  },
  fetch: async (url) => {
    if (!appIsOpen) throw new TypeError('Failed to fetch');
    calls.push(new URL(url).pathname); return { status: 200, text: async () => url.endsWith('/want') ? '' : 'ok' };
  },
});
vm.runInContext(fs.readFileSync(path.join(__dirname, '../extension/background.js'), 'utf8'), world);
const send = async (message) => { calls.length = 0; await new Promise((r) => listener(message, { tab: { id: 1 } }, r)); return [...calls]; };

(async () => {
  const src = 'https://a.googleusercontent.com/x=w100-h100', strip = (seq) => send({ type: 'strip', row: [{ src, id: 'a', ratio: 1 }], at: 0, marked: false, seq });
  assert((await strip(1)).includes('/photo'), 'the row of small photos goes to the app');
  appIsOpen = false; await send({ type: 'clear', seq: 2 }); appIsOpen = true;
  assert((await strip(3)).includes('/photo'), 'also once the app is open again after a photo was closed without it');

  const film = () => send({ type: 'film', seq: 4, srcs: [src], time: 0, playing: true, rate: 1, silent: false });
  isOnline = false; assert.deepEqual(await film(), ['google']);
  assert.deepEqual(await film(), [], 'a video that failed is not asked for again at once');
  now += 2500; assert.deepEqual(await film(), ['google'], 'but a little later');
  now += 2500; assert.deepEqual(await film(), [], 'then after a longer time');
  isOnline = true; now += 2500; const played = await film();
  assert(played.includes('google') && played.includes('/film'), 'and it plays once the network is back');
  console.log('PASS'); process.exit();
})().catch((e) => { console.error('FAIL', e); process.exit(1); });
