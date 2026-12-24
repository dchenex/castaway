const { chromium } = require('playwright'), fs = require('fs'), { execFileSync } = require('child_process'), assert = require('assert');
const [what, one, two] = process.argv.slice(2);
const colours = ['#c00', '#0c0', '#00c', '#cc0', '#c0c', '#0cc', '#ccc', '#600', '#060', '#006', '#660', '#606'];
(async () => {
  const browser = await chromium.launch(), page = await browser.newPage();
  try {
    if (what === 'make') { // a 4K picture with lines two pixels wide in the middle
      const png = await page.evaluate((colour) => {
        const c = document.createElement('canvas'); c.width = 3840; c.height = 2160; const g = c.getContext('2d'); g.fillStyle = colour; g.fillRect(0, 0, 3840, 2160);
        for (let x = 1800; x < 2000; x++) { g.fillStyle = (x >> 1) % 2 ? '#fff' : '#000'; g.fillRect(x, 1000, 1, 200); }
        return c.toDataURL('image/png').split(',')[1];
      }, two);
      return fs.writeFileSync(one, Buffer.from(png, 'base64'));
    }
    if (what === 'photos') { // as large and as detailed as an iPhone's, each with its own colour in the middle
      for (const [i, colour] of colours.entries()) {
        const jpg = await page.evaluate((colour) => {
          const c = document.createElement('canvas'); c.width = 4032; c.height = 3024; const g = c.getContext('2d'), d = g.createImageData(4032, 3024);
          for (let i = 0; i < d.data.length; i++) d.data[i] = i % 4 === 3 ? 255 : 90 + Math.random() * 70;
          g.putImageData(d, 0, 0); g.fillStyle = colour; g.fillRect(1500, 1000, 1000, 1000);
          return c.toDataURL('image/jpeg', 0.8).split(',')[1];
        }, colour);
        fs.writeFileSync(`${one}/${String(i + 1).padStart(2, '0')}.jpg`, Buffer.from(jpg, 'base64'));
      }
      return;
    }
    const from = Date.now();
    while (true) { try { await page.goto('http://127.0.0.1:8095/4821'); break; } catch (e) { if (Date.now() - from > 40000) throw e; await page.waitForTimeout(500); } }
    await page.click('#begin');
    if (what === 'swipe') { // writes down which photo the TV shows, and when
      await page.evaluate((colours) => {
        window.shown = []; const still = document.getElementById('still'), c = document.createElement('canvas'); c.width = c.height = 1; const g = c.getContext('2d', { willReadFrequently: true });
        const known = colours.map((s) => [1, 2, 3].map((i) => parseInt(s[i], 16) * 17));
        still.addEventListener('load', () => {
          g.drawImage(still, still.naturalWidth / 2, still.naturalHeight * 0.4, 1, 1, 0, 0, 1, 1); const p = g.getImageData(0, 0, 1, 1).data;
          shown.push({ photo: known.findIndex((k) => k.every((v, i) => Math.abs(v - p[i]) < 20)) + 1, wide: still.naturalWidth, at: Date.now() });
        });
      }, colours);
      const seen = () => page.evaluate(() => shown);
      while (!(await seen()).some((s) => s.photo === 12 && s.wide === 1920) && Date.now() - from < 70000) await page.waitForTimeout(200);
      const all = await seen(), first = all[0]?.at;
      console.log('The TV showed', all.map((s) => `${s.photo}${s.wide === 960 ? ' small' : ''} at ${((s.at - first) / 1000).toFixed(2)}`).join(', '));
      const photos = all.map((s) => s.photo).filter(Boolean), three = all.find((s) => s.photo > 2);
      assert(photos.at(-1) === 12 && all.at(-1).wide === 1920, 'the TV must end at the last photo, not small');
      assert(photos.every((p, i) => !i || p >= photos[i - 1]), 'the TV must never go back');
      assert(three.at - all.find((s) => s.photo === 2).at > 3000, 'the TV must change halfway through a swipe, not after it');
      assert(new Set(photos).size >= 8, 'the TV must follow a fast swipe, not only its end');
      console.log('Swiping PASS');
      // Holding: the app holds photo 12, goes back to photo 9, lets go 4 seconds later, and holds photo 9 after 2 more.
      const last = async () => (await seen()).at(-1), until = async (photo, why) => {
        for (const from = Date.now(); ; await page.waitForTimeout(100)) {
          const now = await last(); if (now.photo === photo && now.wide === 1920) return now;
          assert(Date.now() - from < 15000, `${why}: the TV shows ${now.photo}`);
        }
      };
      await until(9, 'letting go must show photo 9'); const later = (await seen()).slice(all.length);
      assert(later.every((s) => s.photo === 12 || s.photo === 9), `nothing else may show while photo 12 is held, not ${later.map((s) => s.photo)}`);
      assert(later.find((s) => s.photo === 9).at - all.at(-1).at > 6000, 'photo 12 must stay while it is held');
      console.log('Holding in the app PASS');
      const post = (path, ...more) => execFileSync('curl', ['-sf', '-m', '10', '-X', 'POST', '-H', 'Origin: null', ...more, 'http://127.0.0.1:47813' + path], { encoding: 'utf8' });
      const hold = (body) => post('/hold', '-H', 'X-Seq: 0', '--data-binary', body), photo = (file) => post('/photo?step=2', '-H', `X-Seq: ${Date.now()}`, '--data-binary', '@' + file);
      const stays = async (photo, why) => { const from = (await seen()).length; await page.waitForTimeout(4000); const after = (await seen()).slice(from); assert(after.every((s) => s.photo === photo) && (await last()).photo === photo, `${why}: the TV showed ${after.map((s) => s.photo)}`); };
      await page.waitForTimeout(4000); execFileSync('xcrun', ['simctl', 'io', one, 'screenshot', 'build-sim/swiped.png'], { stdio: 'ignore' });
      execFileSync('xcrun', ['simctl', 'openurl', one, 'https://example.com']); await page.waitForTimeout(5000);
      photo('build-sim/red.png'); await stays(9, "Safari's photo must not replace one held in the app");
      assert.equal(hold(''), 'held', 'Safari must know about it'); hold('off'); await until(1, "letting go in Safari must show Safari's red photo");
      assert.equal(hold('on'), 'held', 'holding in Safari'); photo('build-sim/blue.png'); await stays(1, "the red photo must stay while it is held");
      hold('off'); await until(3, 'letting go must show the blue photo');
      return console.log('Holding in Safari PASS');
    }
    let seen;
    while (Date.now() - from < 70000) {
      seen = await page.evaluate(() => {
        const v = document.getElementById('still');
        if (v.style.display !== 'block' || document.elementFromPoint(300, 300) !== v) return document.getElementById('status').textContent;
        const c = document.createElement('canvas'); c.width = 40; c.height = 1; const g = c.getContext('2d', { willReadFrequently: true });
        g.drawImage(v, 200, 200, 1, 1, 0, 0, 1, 1); const p = [...g.getImageData(0, 0, 1, 1).data];
        g.drawImage(v, 940, 550, 40, 1, 0, 0, 40, 1); const d = g.getImageData(0, 0, 40, 1).data; let lines = 0;
        for (let i = 0; i < 39; i++) lines += Math.abs(d[i * 4] - d[i * 4 + 4]) / 39;
        return `${'ABC'[p.indexOf(Math.max(p[0], p[1], p[2]))]} ${v.naturalWidth}x${v.naturalHeight} ${lines > 150 ? 'sharp' : 'soft'}`;
      });
      if (seen === `${one} 1920x1080 sharp`) { console.log('TV shows', seen, 'PASS'); await page.waitForTimeout(8000); assert(await page.evaluate(() => document.getElementById('still').style.display === 'block'), 'the picture must stay'); return; }
      await page.waitForTimeout(200);
    }
    assert.fail(`wanted ${one}, TV shows ${seen}`);
  } finally { await browser.close(); }
})().catch((e) => { console.error('FAIL', e.message); process.exit(1); });
