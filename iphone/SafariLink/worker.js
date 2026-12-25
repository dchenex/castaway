// The Mac extension's own script, with two detours that Safari on an iPhone may need. It reports which ones did.
const MAC = 'http://127.0.0.1:47811', PHONE = 'http://127.0.0.1:47813';
const web = globalThis.fetch.bind(globalThis), ext = globalThis.browser ?? chrome;
let way = null, page = null;

const said = new Set();
function report(text, always = false) { // each thing once
  if (!always && said.has(text)) return;
  said.add(text);
  toCastaway('/note', { method: 'POST', headers: { 'X-Seq': '0' }, body: text }).catch(() => {});
}
const within = (ms, promise) => Promise.race([promise, new Promise((_, no) => setTimeout(() => no(new Error(`no answer in ${ms} ms`)), ms))]);
async function base64(body) {
  const bytes = new Uint8Array(await new Response(body ?? '').arrayBuffer()), parts = [];
  for (let i = 0; i < bytes.length; i += 32766) parts.push(btoa(String.fromCharCode(...bytes.subarray(i, i + 32766))));
  return parts.join('');
}

const directly = (path, options) => within(4000, web(PHONE + path, options)).then((r) => { if (!r.ok) throw new Error(`answered ${r.status}`); return r; });
async function throughApple(path, options) {
  const answer = await ext.runtime.sendNativeMessage('castaway', { path, seq: options.headers['X-Seq'], body: await base64(options.body) });
  if (answer?.status !== 200) throw new Error(answer?.error ?? `answered ${answer?.status}`);
  return new Response(answer.text);
}
/** To the app: straight to its address, or, if Safari does not allow that, handed over by Apple's messenger. */
async function toCastaway(path, options) {
  if (way) return way(path, options);
  let why;
  try { const r = await directly(path, options); way = directly; report('To the app: directly'); return r; } catch (e) { why = e.message; }
  const r = await throughApple(path, options);
  way = throughApple; report(`To the app: through Apple's messages, because directly: ${why}`);
  return r;
}

/** From Google: from here, or, if that is refused, from inside the page. */
async function fromGoogle(url, options) {
  let why;
  try {
    const r = await web(url, options);
    if (r.ok) { report('From Google: from the extension'); return r; }
    why = `answered ${r.status}`;
  } catch (e) { why = e.message; }
  const got = page !== null && await ext.tabs.sendMessage(page, { type: 'phone-get', url, range: options?.headers?.Range }).catch((e) => ({ error: e.message }));
  if (!got?.data) { report(`From Google: failed. Extension: ${why}. Page: ${got?.error ?? 'did not answer'}`); throw new Error(why); }
  report(`From Google: from the page, because extension: ${why}`);
  const bytes = Uint8Array.from(atob(got.data), (c) => c.charCodeAt(0));
  return new Response(bytes, { status: got.status, headers: { 'Content-Type': got.type, ...(got.part && { 'Content-Range': got.part }) } });
}

globalThis.fetch = (url, options) => String(url).startsWith(MAC) ? toCastaway(String(url).slice(MAC.length), options)
  : /^https:\/\/[^/]+\.(googleusercontent\.com|usercontent\.google\.com|googlevideo\.com)\//.test(url) ? fromGoogle(url, options) : web(url, options);

// For the panel in Safari.
ext.runtime.onConnect.addListener((panel) => {
  report('The panel in Safari was opened', true);
  toCastaway('/beat', { method: 'POST', headers: { 'X-Seq': '0' } }).then((r) => r.text())
    .then((text) => panel.postMessage({ text }), (e) => panel.postMessage({ error: e.message }));
});

ext.runtime.onMessage.addListener((message, sender) => {
  if (sender.tab) page = sender.tab.id;
  if (message.type !== 'phone-page') return;
  report(message.text, true);
  setTimeout(async () => { // once the photo has had time to go through
    report('page: ' + await ext.tabs.sendMessage(page, { type: 'details' }).catch((e) => e.message), true);
    report('extension: ' + await handle({ type: 'details' }), true);
  }, 4000);
});

globalThis.isPhone = true;
importScripts('background.js');
