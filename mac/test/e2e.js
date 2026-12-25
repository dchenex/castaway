// End-to-end check: one browser plays the computer, another plays the TV over the LAN address.
// Needs Playwright (npm i -D playwright). Capture uses Chromium's built-in test picture.
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const os = require('os'), path = require('path'), http = require('http'), assert = require('assert');
const PORT = 8123, shots = process.env.SHOTS;
const lan = Object.values(os.networkInterfaces()).flat().find((a) => a.family === 'IPv4' && !a.internal).address;
const TV = `http://${lan}:${PORT}`, PC = `http://localhost:${PORT}`;
const status = (url, headers = {}, body) => new Promise((ok, no) => {
  const r = http.request(url, { headers, method: body ? 'POST' : 'GET' }, (x) => { ok(x.statusCode); x.destroy(); });
  r.on('error', no); r.end(body);
});
const snap = (p, n) => shots && p.screenshot({ path: path.join(shots, n) });
// Average brightness spread of the TV picture: proves real frames, not a black box.
const picture = (p) => p.evaluate(() => {
  const v = document.getElementById('video'), c = document.createElement('canvas');
  c.width = 64; c.height = 36; const g = c.getContext('2d'); g.drawImage(v, 0, 0, 64, 36);
  const d = g.getImageData(0, 0, 64, 36).data; let min = 255, max = 0;
  for (let i = 0; i < d.length; i += 4) { min = Math.min(min, d[i + 1]); max = Math.max(max, d[i + 1]); }
  return { w: v.videoWidth, h: v.videoHeight, t: v.currentTime, spread: max - min, muted: v.muted, audio: v.srcObject ? v.srcObject.getAudioTracks().length : 0 };
});
(async () => {
  const srv = spawn(process.execPath, [path.join(__dirname, '..', 'server.js')], { env: { ...process.env, PORT, NO_OPEN: '1' }, stdio: ['ignore', 'pipe', 'inherit'] });
  let browsers = [];
  try {
    await new Promise((r) => srv.stdout.once('data', r));
    const args = ['--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream'];
    const a = await chromium.launch({ args }), b = await chromium.launch(); browsers = [a, b];
    const pc = await a.newPage(), tv = await b.newPage({ viewport: { width: 1280, height: 720 } });
    const errors = []; for (const p of [pc, tv]) p.on('pageerror', (e) => errors.push(e.message));
    await pc.goto(PC); await tv.goto(TV);
    await tv.click('#begin');
    await tv.waitForSelector('#code:not(:empty)');
    const code = await tv.textContent('#code');
    await snap(tv, 'tv-waiting.png');
    const pick = pc.locator('#tvs button', { hasText: code });
    await pick.waitFor(); await snap(pc, 'computer.png');

    for (const round of [1, 2]) { // sharing again after stopping must work too
      await pick.click();
      await pc.waitForFunction(() => /^Live/.test(document.getElementById('status').textContent), null, { timeout: 20000 });
      await tv.waitForFunction(() => document.getElementById('video').videoWidth > 0 && document.getElementById('panel').hidden, null, { timeout: 20000 });
      await tv.waitForTimeout(3000); const one = await picture(tv);
      await tv.waitForTimeout(1000); const two = await picture(tv);
      assert(two.t > one.t, 'picture must keep moving'); assert(two.spread > 20, 'picture must not be blank');
      console.log(`round ${round}: TV shows`, two, '|', await pc.textContent('#stats'), '|', await pc.textContent('#status'));
      await snap(tv, `tv-live-${round}.png`); await snap(pc, `computer-live-${round}.png`);
      await pc.click('#stop');
      await tv.waitForFunction(() => !document.getElementById('panel').hidden);
    }
    // Other devices on the Wi-Fi must not be able to control sharing.
    assert.equal(await status(`${TV}/events?role=sender`), 403);
    assert.equal(await status(`${TV}/signal`, {}, JSON.stringify({ to: code, type: 'bye' })), 403);
    assert.equal(await status(`${PC}/signal`, { origin: 'http://evil.example' }, JSON.stringify({ to: code, type: 'bye' })), 403);
    assert.equal(await status(`${PC}/events?role=sender`, { host: 'evil.example' }), 403);
    assert.equal(await status(`${PC}/../server.js`), 404);
    // Nor may nonsense from them stop the app.
    assert.equal(await status(`${TV}//`), 400);
    const id = 'ab'.repeat(16), stay = http.get(`${TV}/events?role=tv&id=${id}`); stay.on('error', () => {});
    await new Promise((r) => stay.on('response', (x) => x.once('data', r)));
    for (const candidate of [{ candidate: 1 }, { candidate: {} }, 1, null]) assert.equal(await status(`${TV}/signal`, {}, JSON.stringify({ id, type: 'candidate', candidate })), 204);
    stay.destroy(); assert.equal(await status(`${TV}/`), 200, 'it must still be running');
    // A TV that leaves disappears from the list.
    await tv.close(); await pick.waitFor({ state: 'detached', timeout: 12000 });
    assert.deepEqual(errors, []);
    console.log('PASS');
  } finally { await Promise.all(browsers.map((x) => x.close())); srv.kill(); }
})().catch((e) => { console.error('FAIL', e); process.exit(1); });
