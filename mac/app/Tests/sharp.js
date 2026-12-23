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
      const q = v.getVideoPlaybackQuality();
      // frame top edge, inside the current thumbnail, the one not loaded, far left
      c.width = c.height = 1;
      const strip = [[1920, 1892], [1800, 2100], [2224, 2010], [200, 2010]].map(([x, y]) => { g.drawImage(v, x, y, 1, 1, 0, 0, 1, 1); return [...g.getImageData(0, 0, 1, 1).data].slice(0, 3); });
      return { red, strip, size: `${v.videoWidth}x${v.videoHeight}`, contrast: Math.round(sum / 99), frames: q.totalVideoFrames, dropped: q.droppedVideoFrames, stats: window.stats };
    }, mode === 'photo' ? [1800, 850] : [1700, 1300]);
    await tv.close(); return seen;
  };
  try {
    if (mode === 'strip') { // the photo sits above a row of thumbnails, with a white frame around the current one
      const seen = await watch(); console.log('strip', seen.size, seen.strip);
      const [frame, thumb, empty, beside] = seen.strip;
      assert(Math.min(...frame) > 220, 'white frame'); assert(thumb[2] > 120 && thumb[0] < 90, 'blue thumbnail');
      assert(Math.max(...empty) < 70 && Math.max(...empty) > 20, 'grey while loading'); assert(Math.max(...beside) < 15, 'black elsewhere');
      return console.log('PASS');
    }
    if (mode === 'photo') { // the camera file lies on its side; the red corner must end up top right
      const seen = await watch(); console.log('photo', seen);
      assert.equal(seen.size, '3840x2160'); assert(seen.contrast > 150, 'one-pixel lines must survive'); assert.equal(seen.red, 'top-right');
      return console.log('PASS');
    }
    const full = await watch(); console.log('4K TV', full);
    assert.equal(full.size, '3024x1964'); assert(full.contrast > 180, 'one-pixel lines must survive');
    const plain = await watch(() => { const f = MediaSource.isTypeSupported; MediaSource.isTypeSupported = (t) => !/640033/.test(t) && f.call(MediaSource, t); });
    console.log('1080p TV', plain); assert.equal(plain.size, '1662x1080');
    const liar = await watch(() => { // says yes to 4K, then refuses the first big picture
      const add = MediaSource.prototype.addSourceBuffer; let n = 0;
      MediaSource.prototype.addSourceBuffer = function (t) { const b = add.call(this, t); if (!n++) b.appendBuffer = () => {}; return b; };
    });
    console.log('TV that fails at 4K', liar); assert.equal(liar.size, '1662x1080');
    console.log('PASS');
  } finally { await browser.close(); feed.kill(); }
})().catch((e) => { console.error('FAIL', e); process.exit(1); });
