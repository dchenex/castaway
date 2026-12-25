// Checks that a full-size Mac screen reaches the TV pixel for pixel, and that a TV which cannot play 4K gets 1080p.
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const assert = require('assert');
(async () => {
  const [bin, page, mode = 'sharp'] = process.argv.slice(2);
  const feed = spawn(bin, [page, mode], { stdio: ['ignore', 'pipe', 'inherit'] });
  const port = String(await new Promise((r) => feed.stdout.once('data', r))).trim().split(' ')[1];
  const browser = await chromium.launch();
  const watch = async (setup) => {
    const tv = await browser.newPage(); if (setup) await tv.addInitScript(setup);
    await tv.goto(`http://127.0.0.1:${port}/4821`); await tv.click('#begin');
    await tv.waitForFunction(() => document.getElementById('panel').className === 'off', null, { timeout: 25000 });
    await tv.waitForTimeout(6000);
    const seen = await tv.evaluate((at) => {
      const v = document.getElementById('video'), c = document.createElement('canvas'); c.width = 100; c.height = 1;
      const g = c.getContext('2d'); g.drawImage(v, ...at, 100, 1, 0, 0, 100, 1);
      const d = g.getImageData(0, 0, 100, 1).data; let sum = 0;
      for (let i = 0; i < 99; i++) sum += Math.abs(d[i * 4] - d[i * 4 + 4]);
      c.width = 40; c.height = 40; g.drawImage(v, 0, 0, 40, 40);
      const red = [['top-left', 3, 3], ['top-right', 36, 3], ['bottom-left', 3, 36], ['bottom-right', 36, 36]].filter((k) => { const p = g.getImageData(k[1], k[2], 1, 1).data; return p[0] > 180 && p[2] < 80; }).map((k) => k[0]).join();
      // The red part is a third of the screen each way. How many dots wide and tall is it here?
      c.width = v.videoWidth; c.height = v.videoHeight; g.drawImage(v, 0, 0);
      const reds = (x, y, w, h) => { const d = g.getImageData(x, y, w, h).data; let n = 0; for (let i = 0; i < d.length; i += 4) if (d[i] > 140 && d[i + 2] < 90) n++; return n; };
      const shape = [reds(0, 100, c.width, 1), reds(Math.round(c.width * 0.2), 0, 1, c.height)];
      const q = v.getVideoPlaybackQuality();
      return { red, shape, size: `${v.videoWidth}x${v.videoHeight}`, contrast: Math.round(sum / 99), frames: q.totalVideoFrames, dropped: q.droppedVideoFrames, stats: window.stats };
    }, mode === 'photo' ? [1800, 850] : [1934, 1300]);
    await tv.close(); return seen;
  };
  try {
    if (mode === 'photo') { // the camera file lies on its side; the red corner must end up top right
      const tv = await browser.newPage(); await tv.goto(`http://127.0.0.1:${port}/4821`);
      await tv.waitForFunction(() => document.getElementById('still').naturalWidth, null, { timeout: 25000 });
      const seen = await tv.evaluate(() => {
        const s = document.getElementById('still'), c = document.createElement('canvas'); c.width = 100; c.height = 40; const g = c.getContext('2d');
        g.drawImage(s, 1800, 850, 100, 1, 0, 0, 100, 1); const d = g.getImageData(0, 0, 100, 1).data; let sum = 0;
        for (let i = 0; i < 99; i++) sum += Math.abs(d[i * 4] - d[i * 4 + 4]);
        g.drawImage(s, 0, 0, 40, 40);
        const red = [['top-left', 3, 3], ['top-right', 36, 3], ['bottom-left', 3, 36], ['bottom-right', 36, 36]].filter((k) => { const p = g.getImageData(k[1], k[2], 1, 1).data; return p[0] > 180 && p[2] < 80; }).map((k) => k[0]).join();
        return { red, size: `${s.naturalWidth}x${s.naturalHeight}`, contrast: Math.round(sum / 99), video: !!document.querySelector('video') };
      });
      console.log('photo', seen); assert(!seen.video, 'a photo is never video'); assert.equal(seen.size, '3840x2160'); assert(seen.contrast > 150, 'one-pixel lines must survive'); assert.equal(seen.red, 'top-right');
      return console.log('PASS');
    }
    const full = await watch(); console.log('4K TV', full);
    assert.equal(full.size, '3492x1964'); assert.deepEqual(full.shape, [1008, 654], 'nothing may be stretched'); assert(full.contrast > 180, 'one-pixel lines must survive');
    const plain = await watch(() => { const f = MediaSource.isTypeSupported; MediaSource.isTypeSupported = (t) => !/640033/.test(t) && f.call(MediaSource, t); });
    console.log('1080p TV', plain); assert.equal(plain.size, '1920x1080'); assert(Math.abs(plain.shape[0] / plain.shape[1] - 1008 / 654) < 0.02, 'nothing may be stretched');
    const liar = await watch(() => { // says yes to 4K, then refuses the first big picture
      const add = MediaSource.prototype.addSourceBuffer; let n = 0;
      MediaSource.prototype.addSourceBuffer = function (t) { const b = add.call(this, t); if (!n++) b.appendBuffer = () => {}; return b; };
    });
    console.log('TV that fails at 4K', liar); assert.equal(liar.size, '1920x1080');
    console.log('PASS');
  } finally { await browser.close(); feed.kill(); }
})().catch((e) => { console.error('FAIL', e); process.exit(1); });
