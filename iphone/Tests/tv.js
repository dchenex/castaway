// Plays the stream in a real browser, the way the TV does. Run through Tests/run.sh.
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const assert = require('assert'), http = require('http'), path = require('path');
const [bin, page, a, b, shots] = process.argv.slice(2);
const get = (u) => new Promise((ok, no) => http.get(u, (r) => { ok(r.statusCode); r.destroy(); }).on('error', no));
(async () => {
  const srv = spawn(bin, [page, a, b], { stdio: ['ignore', 'pipe', 'inherit'] });
  let said = ''; srv.stdout.on('data', (d) => { said += d; });
  const port = +(await new Promise((r) => srv.stdout.once('data', (d) => r(String(d))))).split(' ')[1];
  const base = `http://127.0.0.1:${port}`, browser = await chromium.launch();
  try {
    const tv = await browser.newPage({ viewport: { width: 1280, height: 720 } }), errors = [];
    tv.on('pageerror', (e) => errors.push(e.message)); tv.on('console', (m) => errors.push(m.text()));
    await tv.goto(`${base}/4821`);
    await tv.evaluate(() => { // listen to what the page would send to the speakers
      const start = AudioBufferSourceNode.prototype.start;
      AudioBufferSourceNode.prototype.start = function (t) {
        if (!window.testTap) { const c = this.context, n = window.testTap = c.createAnalyser(); n.fftSize = 8192; n.connect(c.destination); }
        return start.call(this, t);
      };
    });
    await tv.click('#begin');
    await tv.waitForFunction(() => document.getElementById('panel').className === 'off', null, { timeout: 10000 });
    await tv.evaluate(() => { window.covered = []; let was = 0; setInterval(() => { const on = document.getElementById('still').style.display === 'block'; if (on && !was) was = Date.now(); if (!on && was) { covered.push(Date.now() - was); was = 0; } }, 20); });
    const sizes = new Set(); let worst = 0, frames = [], loud = 0;
    for (let i = 0; i < 36; i++) {
      await tv.waitForTimeout(500);
      const s = await tv.evaluate(() => {
        const v = document.getElementById('video'), q = v.getVideoPlaybackQuality();
        let hz = 0;
        if (window.testTap) { const d = new Float32Array(testTap.frequencyBinCount); testTap.getFloatFrequencyData(d); const m = d.indexOf(Math.max(...d)); if (d[m] > -40) hz = m * testTap.context.sampleRate / testTap.fftSize; }
        return { size: v.videoWidth + 'x' + v.videoHeight, behind: v.buffered.length ? v.buffered.end(v.buffered.length - 1) - v.currentTime : -1, frames: q.totalVideoFrames, dropped: q.droppedVideoFrames, hz };
      });
      sizes.add(s.size); if (i > 3) worst = Math.max(worst, s.behind); frames.push(s.frames); if (Math.abs(s.hz - 440) < 12) loud++;
      if (shots && (i === 6 || i === 22)) await tv.screenshot({ path: path.join(shots, `iphone-tv-${i}.png`) });
      if (i === 35) console.log(s, await tv.evaluate(() => stats));
    }
    console.log({ sizes: [...sizes], worstDelaySeconds: worst.toFixed(2), toneHeard: `${loud}/36`, frames: frames.at(-1), errors });
    assert(sizes.has('498x1080') && sizes.has('1920x886'), 'both orientations must play');
    assert(worst < 1.5, 'must stay near live'); assert(loud > 24, 'tone must be heard'); assert(frames.at(-1) > 200); assert.deepEqual(errors, []);
    const covered = await tv.evaluate(() => window.covered); console.log('a picture covered the video for', covered, said.match(/report.*/g));
    assert(covered.length >= 2 && covered.slice(0, 2).every((ms) => ms > 2300 && ms < 4200), 'a picture must stay until the video has caught up');
    assert(/still/.test(said), 'the TV must report it');
    // A photo is never replaced by video, not even after a while, and a TV that joins later gets it too.
    const covers = (page) => page.evaluate(() => { const s = document.getElementById('still'); return s.style.display === 'block' && s.naturalWidth === 1920 && document.elementFromPoint(300, 300) === s && document.getElementById('panel').className === 'off'; });
    while ((said.match(/"id"/g) || []).length < 3) await tv.waitForTimeout(100);
    const plays = () => tv.evaluate(() => document.getElementById('video').currentTime), before = await plays();
    for (let i = 0; i < 9; i++) { await tv.waitForTimeout(1000); assert(await covers(tv), 'a photo must stay'); }
    assert(await plays() > before + 7, 'the video must play on below it, against screen savers');
    const second = await browser.newPage(); await second.goto(`${base}/4821`); await second.waitForTimeout(1500);
    assert(await covers(second), 'a TV that joins late must get the photo'); await second.close();
    // The device falls asleep and wakes up: the TV must notice, wait, and carry on by itself.
    const panel = (off) => tv.waitForFunction((off) => (document.getElementById('panel').className === 'off') === off, off, { timeout: 25000 });
    srv.kill('SIGSTOP'); await panel(false); srv.kill('SIGCONT'); await panel(true); console.log('reconnected by itself');
    assert.equal(await get(`${base}/etc/passwd`), 404);
    for (let i = 0; i < 5; i++) assert.equal(await get(`${base}/stream?code=1111`), 403);
    assert.equal(await get(`${base}/stream?code=4821`), 429, 'guessing must lock out');
    const n = await tv.evaluate(() => document.getElementById('video').currentTime); await tv.waitForTimeout(1500);
    assert(await tv.evaluate(() => document.getElementById('video').currentTime) > n, 'the TV already watching is not cut off');
    srv.kill(); await tv.waitForFunction(() => /Waiting for the picture/.test(document.body.innerText) && document.getElementById('panel').className === '', null, { timeout: 8000 });
    console.log('PASS');
  } finally { await browser.close(); srv.kill(); }
})().catch((e) => { console.error('FAIL', e); process.exit(1); });
