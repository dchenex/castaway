// Tests the panel in Safari and the script that answers it, as plain pages, with a stand-in for the browser and the app.
const { chromium } = require('playwright'), fs = require('fs'), path = require('path'), assert = require('assert');
const dir = process.argv[2], manifest = JSON.parse(fs.readFileSync(path.join(dir, 'manifest.json')));
(async () => {
  const browser = await chromium.launch(), page = await browser.newPage(), errors = [];
  page.on('pageerror', (e) => errors.push(e.message));
  await page.route('**/*', (route) => {
    const { pathname, port } = new URL(route.request().url());
    if (port === '47813') return route.fulfill({ body: pathname === '/beat' ? 'ok' : '', headers: { 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': '*' } });
    if (pathname === '/background') return route.fulfill({ contentType: 'text/html', body: `<script src="${manifest.background.service_worker}"></script>` });
    route.fulfill({ path: path.join(dir, pathname) });
  });
  await page.addInitScript((manifest) => {
    const event = () => { const all = []; return { all, addListener: (f) => all.push(f) }; };
    window.importScripts = (...files) => files.forEach((f) => { const r = new XMLHttpRequest(); r.open('GET', f, false); r.send(); (0, eval)(r.responseText); });
    window.chrome = { runtime: { getManifest: () => manifest, onMessage: event(), onConnect: event(), sendNativeMessage: async () => { throw new Error('none'); },
      connect: () => ({ onMessage: { addListener: (f) => setTimeout(() => f({ text: 'ok' }), 50) }, onDisconnect: { addListener() {} }, disconnect() {} }) },
      tabs: { onRemoved: event(), sendMessage: async () => null }, storage: { session: { get: async () => ({}), set: async () => {}, remove: async () => {} } },
      permissions: { contains: async () => window.allowed === true, request: async () => { window.allowed = true; return true; } } };
  }, manifest);
  await page.goto('http://extension.test/background');
  assert.deepEqual(errors, []);
  const said = await page.evaluate(async () => ({
    answer: await new Promise((done) => chrome.runtime.onConnect.all[0]({ postMessage: done })), beat: await handle({ type: 'beat', seq: 0 }, 1) }));
  assert.deepEqual(said, { answer: { text: 'ok' }, beat: 'ok' });
  await page.goto('http://extension.test/status.html');
  await page.waitForFunction(() => /Reaches/.test(document.getElementById('app').textContent));
  assert(/Not allowed/.test(await page.textContent('#sites')));
  await page.click('#allow'); await page.waitForFunction(() => /^✓ Allowed/.test(document.getElementById('sites').textContent));
  assert.deepEqual(errors, []); assert(await page.isHidden('#allow'));
  console.log('panel: PASS'); await browser.close();
})().catch((e) => { console.error('FAIL', e); process.exit(1); });
