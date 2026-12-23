// Checks that a full-size Mac screen reaches the TV pixel for pixel, and that a TV which cannot play 4K gets 1080p.
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const assert = require('assert');
(async () => {
  const [bin, page] = process.argv.slice(2);
  const feed = spawn(bin, [page, 'sharp'], { stdio: ['ignore', 'pipe', 'inherit'] });
  const port = String(await new Promise((r) => feed.stdout.once('data', r))).trim().split(' ')[1];
  const browser = await chromium.launch();
  const watch = async (setup) => {
    const tv = await browser.newPage(); if (setup) await tv.addInitScript(setup);
    await tv.goto(`http://127.0.0.1:${port}/4821`); await tv.click('#begin');
    await tv.waitForFunction(() => document.getElementById('panel').className === 'off', null, { timeout: 25000 });
    await tv.waitForTimeout(6000);
    const seen = await tv.evaluate(() => {
      const v = document.getElementById('video'), c = document.createElement('canvas'); c.width = 100; c.height = 1;
      const g = c.getContext('2d'); g.drawImage(v, 1700, 1300, 100, 1, 0, 0, 100, 1);
      const d = g.getImageData(0, 0, 100, 1).data; let sum = 0;
      for (let i = 0; i < 99; i++) sum += Math.abs(d[i * 4] - d[i * 4 + 4]);
      const q = v.getVideoPlaybackQuality();
      return { size: `${v.videoWidth}x${v.videoHeight}`, contrast: Math.round(sum / 99), frames: q.totalVideoFrames, dropped: q.droppedVideoFrames, stats: window.stats };
    });
    await tv.close(); return seen;
  };
  try {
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
