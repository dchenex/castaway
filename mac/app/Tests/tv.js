// Watches the drawn phone screen as a TV would and checks every orientation arrives upright.
const playwright = require('playwright');
const { spawn } = require('child_process');
const assert = require('assert');
(async () => {
  const [bin, page, engine = 'chromium'] = process.argv.slice(2);
  const feed = spawn(bin, [page], { stdio: ['ignore', 'pipe', 'inherit'] });
  const port = String(await new Promise((r) => feed.stdout.once('data', r))).trim().split(' ')[1];
  const browser = await playwright[engine].launch();
  try {
    const tv = await browser.newPage(), seen = new Set(), errors = [];
    tv.on('pageerror', (e) => errors.push(e.message)); tv.on('console', (m) => errors.push(m.text()));
    if (engine === 'webkit') await tv.addInitScript(() => { // an iPhone has only the managed player
      if (!window.ManagedMediaSource) console.log('no ManagedMediaSource here'); else delete window.MediaSource;
    });
    await tv.goto(`http://127.0.0.1:${port}/4821`); await tv.click('#begin');
    await tv.waitForFunction(() => document.getElementById('panel').className === 'off', null, { timeout: 15000 });
    for (let i = 0; i < 90; i++) {
      await tv.waitForTimeout(200);
      seen.add(await tv.evaluate(() => {
        const v = document.getElementById('video'), c = document.createElement('canvas'); c.width = c.height = 40;
        const g = c.getContext('2d', { willReadFrequently: true }); g.drawImage(v, 0, 0, 40, 40);
        const red = (x, y) => { const d = g.getImageData(x, y, 1, 1).data; return d[0] > 180 && d[2] < 80; };
        const corner = [['top-left', 4, 4], ['top-right', 35, 4], ['bottom-left', 4, 35], ['bottom-right', 35, 35]].filter((k) => red(k[1], k[2])).map((k) => k[0]).join('+');
        return (v.videoWidth > v.videoHeight ? 'wide ' : 'tall ') + corner + ` ${v.videoWidth}x${v.videoHeight}`;
      }));
    }
    const stats = await tv.evaluate(() => window.stats);
    console.log([...seen], stats, errors);
    for (const want of ['tall top-left', 'wide top-right', 'wide bottom-left', 'tall bottom-right']) assert([...seen].some((s) => s.startsWith(want)), `missing: ${want}`);
    assert(stats.audioPlayed > 300, 'sound must play'); assert.deepEqual(errors, []);
    console.log('PASS');
  } finally { await browser.close(); feed.kill(); }
})().catch((e) => { console.error('FAIL', e); process.exit(1); });
