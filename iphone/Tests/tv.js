// Plays the stream in a real browser, the way the TV does. Run through Tests/run.sh.
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const assert = require('assert'), http = require('http'), path = require('path');
const [bin, page, a, b, shots] = process.argv.slice(2);
const get = (u) => new Promise((ok, no) => http.get(u, (r) => { ok(r.statusCode); r.destroy(); }).on('error', no));
(async () => {
  const srv = spawn(bin, [page, a, b], { stdio: ['ignore', 'pipe', 'inherit'] });
  let said = ''; srv.stdout.on('data', (d) => { said += d; });
  const portOf = (feed) => new Promise((r) => { let all = ''; feed.stdout.on('data', (d) => { all += d; const m = all.match(/port (\d+)\n/); if (m) r(+m[1]); }); });
  const port = await portOf(srv);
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
    // Pages from before 0.19 say no "px=". They would go to the video 6 seconds after a picture came, so they get it again and again.
    const stills = (headers) => new Promise((ok, no) => http.get(`${base}/stream?code=4821&max=2160`, { headers }, (r) => {
      let buf = Buffer.alloc(0), n = 0; r.on('error', () => {});
      r.on('data', (d) => { buf = Buffer.concat([buf, d]); while (buf.length >= 5 && buf.length >= 5 + buf.readUInt32BE(1)) { if (buf[0] === 6) n++; buf = buf.subarray(5 + buf.readUInt32BE(1)); } });
      setTimeout(() => { r.destroy(); ok(n); }, 8000);
    }).on('error', no));
    const [old, app] = await Promise.all([stills({ 'User-Agent': 'Mozilla/5.0 (Web0S; Linux/SmartTV)' }), stills({ 'User-Agent': 'Dalvik/2.1.0' })]);
    console.log('the kept picture in 8 s, for an old page and for the projector app:', old, app); assert(old >= app + 2, 'an old page must get it again');
    // The device falls asleep and wakes up: the TV must notice, wait, and carry on by itself.
    const panel = (off) => tv.waitForFunction((off) => (document.getElementById('panel').className === 'off') === off, off, { timeout: 30000 });
    srv.kill('SIGSTOP'); // for a moment, long enough for the page to connect again: the photo must not blink
    for (const from = Date.now(); Date.now() - from < 11000;) { await tv.waitForTimeout(100); assert(await covers(tv), 'a photo must stay up while the connection is gone for a moment'); }
    srv.kill('SIGCONT'); for (let i = 0; i < 50; i++) { await tv.waitForTimeout(100); assert(await covers(tv), 'and when it is back'); }
    srv.kill('SIGSTOP'); await panel(false); srv.kill('SIGCONT'); await panel(true); console.log('reconnected by itself');
    assert.equal(await get(`${base}/etc/passwd`), 404);
    for (let i = 0; i < 5; i++) assert.equal(await get(`${base}/stream?code=1111`), 403);
    assert.equal(await get(`${base}/stream?code=4821`), 429, 'guessing must lock out');
    const n = await tv.evaluate(() => document.getElementById('video').currentTime); await tv.waitForTimeout(1500);
    assert(await tv.evaluate(() => document.getElementById('video').currentTime) > n, 'the TV already watching is not cut off');
    srv.kill(); await tv.waitForFunction(() => /Waiting for the picture/.test(document.body.innerText) && document.getElementById('panel').className === '', null, { timeout: 22000 });
    // An updated app has another page. One left open on a TV must fetch it by itself, once.
    const newer = path.join(require('os').tmpdir(), `newer-${process.pid}.html`);
    require('fs').writeFileSync(newer, require('fs').readFileSync(page, 'utf8').replace('<title>', '<title>Newer '));
    let loads = 0; tv.on('load', () => loads++);
    const updated = spawn(bin, [newer, a, b], { stdio: ['ignore', 'pipe', 'inherit'] });
    try {
      assert.equal(await portOf(updated), port);
      await tv.waitForFunction(() => /Newer/.test(document.title) && document.getElementById('panel').className === 'off', null, { timeout: 20000 });
      await tv.waitForTimeout(3000); assert.equal(loads, 1, 'it must load the new page once'); console.log('an open page updated itself');
    } finally { updated.kill(); require('fs').unlinkSync(newer); }
    console.log('PASS');
  } finally { await browser.close(); srv.kill(); }
})().catch((e) => { console.error('FAIL', e); process.exit(1); });
