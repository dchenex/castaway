const { chromium } = require('playwright'), fs = require('fs'), assert = require('assert');
const [what, one, two] = process.argv.slice(2);
(async () => {
  const browser = await chromium.launch(), page = await browser.newPage({ viewport: { width: 1920, height: 1080 }, deviceScaleFactor: 2 }); // a TV that draws in 4K
  try {
    if (what === 'make') { // a 4K picture with lines one pixel wide in the middle
      const png = await page.evaluate((colour) => {
        const c = document.createElement('canvas'); c.width = 3840; c.height = 2160; const g = c.getContext('2d'); g.fillStyle = colour; g.fillRect(0, 0, 3840, 2160);
        for (let x = 1800; x < 2000; x++) { g.fillStyle = x % 2 ? '#fff' : '#000'; g.fillRect(x, 1000, 1, 200); }
        return c.toDataURL('image/png').split(',')[1];
      }, two);
      return fs.writeFileSync(one, Buffer.from(png, 'base64'));
    }
    const from = Date.now();
    while (true) { try { await page.goto('http://127.0.0.1:8080/4821'); break; } catch (e) { if (Date.now() - from > 40000) throw e; await page.waitForTimeout(500); } }
    await page.click('#begin');
    let seen;
    while (Date.now() - from < 70000) {
      seen = await page.evaluate(() => {
        if (document.getElementById('video')) return 'a video, but a photo must never be one';
        const v = document.getElementById('still'); if (!v.naturalWidth) return document.getElementById('status').textContent;
        const c = document.createElement('canvas'); c.width = 40; c.height = 1; const g = c.getContext('2d', { willReadFrequently: true });
        g.drawImage(v, 400, 400, 1, 1, 0, 0, 1, 1); const p = [...g.getImageData(0, 0, 1, 1).data];
        g.drawImage(v, 1880, 1100, 40, 1, 0, 0, 40, 1); const d = g.getImageData(0, 0, 40, 1).data; let lines = 0;
        for (let i = 0; i < 39; i++) lines += Math.abs(d[i * 4] - d[i * 4 + 4]) / 39;
        return `${'ABC'[p.indexOf(Math.max(p[0], p[1], p[2]))]} ${v.naturalWidth}x${v.naturalHeight} ${lines > 150 ? 'sharp' : 'soft'}`;
      });
      if (seen === `${one} 3840x2160 sharp`) { console.log('TV shows', seen, 'PASS'); return; }
      await page.waitForTimeout(200);
    }
    assert.fail(`wanted ${one}, TV shows ${seen}`);
  } finally { await browser.close(); }
})().catch((e) => { console.error('FAIL', e.message); process.exit(1); });
