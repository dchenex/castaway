// Plays the stream in a real browser, the way the TV does. Run through Tests/run.sh.
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const assert = require('assert'), http = require('http'), path = require('path');
const [bin, page, a, b, shots] = process.argv.slice(2);
const get = (u, localAddress) => new Promise((ok, no) => http.get(u, { localAddress }, (r) => { ok(r.statusCode); r.destroy(); }).on('error', no));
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
    const sizes = new Set(); let worst = 0, frames = [], loud = 0, gone = 0;
    for (let i = 0; i < 36; i++) {
      await tv.waitForTimeout(500);
      const s = await tv.evaluate(() => {
        const v = document.getElementById('video'); if (!v) return null;
        const q = v.getVideoPlaybackQuality();
        let hz = 0;
        if (window.testTap) { const d = new Float32Array(testTap.frequencyBinCount); testTap.getFloatFrequencyData(d); const m = d.indexOf(Math.max(...d)); if (d[m] > -40) hz = m * testTap.context.sampleRate / testTap.fftSize; }
        return { size: v.videoWidth + 'x' + v.videoHeight, behind: v.buffered.length ? v.buffered.end(v.buffered.length - 1) - v.currentTime : -1, frames: q.totalVideoFrames, dropped: q.droppedVideoFrames, hz };
      });
      if (!s) { gone++; continue; }
      sizes.add(s.size); if (i > 3) worst = Math.max(worst, s.behind); frames.push(s.frames); if (Math.abs(s.hz - 440) < 12) loud++;
      if (shots && (i === 6 || i === 22)) await tv.screenshot({ path: path.join(shots, `iphone-tv-${i}.png`) });
      if (i === 35) console.log(s, await tv.evaluate(() => stats));
    }
    console.log({ sizes: [...sizes], worstDelaySeconds: worst.toFixed(2), toneHeard: `${loud}/${36 - gone}`, frames: frames.at(-1), errors });
    assert(sizes.has('498x1080') && sizes.has('1920x886'), 'both orientations must play');
    assert(worst < 1.5, 'must stay near live'); assert(loud > (36 - gone) * 0.7, 'tone must be heard'); assert(gone > 5, 'no video element while a photo is up'); assert(frames.reduce((n, f, i) => n + Math.max(0, f - (frames[i - 1] ?? 0)), 0) > 200); assert.deepEqual(errors, []);
    const covered = await tv.evaluate(() => window.covered); console.log('a picture covered the video for', covered, said.match(/report.*/g));
    assert(covered.length >= 2 && covered.slice(0, 2).every((ms) => ms > 2300 && ms < 4200), 'a picture must stay until the video has caught up');
    assert(/still/.test(said), 'the TV must report it');
    // A photo is never replaced by video, not even after a while, and a TV that joins later gets it too.
    const covers = (page) => page.evaluate(() => { const s = document.getElementById('still'); return s.style.display === 'block' && s.naturalWidth === 1920 && document.elementFromPoint(300, 300) === s && document.getElementById('panel').className === 'off'; });
    while ((said.match(/"id"/g) || []).length < 3) await tv.waitForTimeout(100);
    const noVideo = (page) => page.evaluate(() => !document.querySelector('video'));
    for (let i = 0; i < 9; i++) { await tv.waitForTimeout(1000); assert(await covers(tv), 'a photo must stay'); assert(await noVideo(tv), 'no video, not even a hidden one'); }
    const second = await browser.newPage(); await second.goto(`${base}/4821`); await second.waitForTimeout(1500);
    assert(await covers(second), 'a TV that joins late must get the photo'); assert(await noVideo(second)); await second.close();
    // On an LG, a small black clip that is always the same plays below the photo, against the screen saver.
    const lg = await browser.newPage({ userAgent: 'Mozilla/5.0 (Web0S; Linux/SmartTV) Chrome/79.0' }); await lg.goto(`${base}/4821`); await lg.waitForTimeout(1500);
    const clip = () => lg.evaluate(() => { const v = document.querySelectorAll('video'); return v.length === 1 && v[0].id === 'clip' && v[0].loop && !v[0].paused ? v[0].currentTime : -1; }), at = await clip();
    await lg.waitForTimeout(1500); assert(await covers(lg)); assert(at >= 0 && await clip() > at + 1, 'the clip must play below the photo'); await lg.close();
    // Pages from before 0.19 say no "px=". They would go to the video 6 seconds after a picture came, so they get it again and again.
    const gets = (headers, more = '') => new Promise((ok, no) => http.get(`${base}/stream?code=4821&max=2160${more}`, { headers }, (r) => {
      let buf = Buffer.alloc(0), all = []; r.on('error', () => {});
      r.on('data', (d) => { buf = Buffer.concat([buf, d]); while (buf.length >= 5 && buf.length >= 5 + buf.readUInt32BE(1)) { const end = 5 + buf.readUInt32BE(1); all.push([buf[0], buf.subarray(5, end)]); buf = buf.subarray(end); } });
      setTimeout(() => { r.destroy(); ok({ stills: all.filter((p) => p[0] === 6).length, frames: all.filter((p) => p[0] === 3).length, sound: all.filter((p) => p[0] === 4).length, pings: all.filter((p) => p[0] === 5).length, film: Buffer.concat(all.filter((p) => p[0] === 2 || p[0] === 3).map((p) => p[1])) }); }, 8000);
    }).on('error', no));
    await tv.waitForTimeout(3500); // until the app has noticed that the other pages are gone; it takes four at most
    const [old, app, oldApp] = await Promise.all([gets({ 'User-Agent': 'Mozilla/5.0 (Web0S; Linux/SmartTV)' }), gets({ 'User-Agent': 'Dalvik/2.1.0' }, '&px=1920'), gets({ 'User-Agent': 'Dalvik/2.1.0 (Linux; U; Android 14; Chromecast)' })]);
    await tv.waitForTimeout(3500); const nameless = await gets({});
    assert(nameless.stills && !nameless.frames, 'only the old projector app itself may get the note');
    const { film, ...rest } = oldApp; console.log('in 8 s with a photo up, an old page gets', old, 'the projector app', app, 'an old one', rest);
    assert(old.stills >= 3 && !old.frames, 'an old page must get it again');
    assert(app.stills <= 2 && !app.frames && !app.sound && app.pings >= 6, 'the projector app gets the photo, no video, and a sign of life');
    // Projector apps from before version 3 show only video. They get a note to update, and no photo.
    assert(!rest.stills && !rest.sound && rest.frames > 20, 'an old projector app must get the note');
    const note = path.join(require('os').tmpdir(), `note-${process.pid}`); require('fs').writeFileSync(note + '.mp4', film);
    require('child_process').execFileSync('ffmpeg', ['-v', 'error', '-xerror', '-y', '-i', note + '.mp4', '-frames:v', '1', (process.env.NOTE || note + '.png')], { stdio: 'inherit' });
    // The device falls asleep and wakes up: the TV must notice, wait, and carry on by itself.
    const panel = (off) => tv.waitForFunction((off) => (document.getElementById('panel').className === 'off') === off, off, { timeout: 30000 });
    srv.kill('SIGSTOP'); // for a moment, long enough for the page to connect again: the photo must not blink
    for (const from = Date.now(); Date.now() - from < 11000;) { await tv.waitForTimeout(100); assert(await covers(tv), 'a photo must stay up while the connection is gone for a moment'); }
    srv.kill('SIGCONT'); for (let i = 0; i < 50; i++) { await tv.waitForTimeout(100); assert(await covers(tv), 'and when it is back'); }
    srv.kill('SIGSTOP'); await panel(false); srv.kill('SIGCONT'); await panel(true); console.log('reconnected by itself');
    assert.equal(await get(`${base}/etc/passwd`), 404);
    if (process.platform === 'linux') { // where this computer has more than one address of its own
      const other = '127.0.0.2'; // someone guesses, while a TV keeps saying the right code
      for (let i = 0; i < 5; i++) { assert.equal(await get(`${base}/stream?code=1111`, other), 403); assert.equal(await get(`${base}/report?code=4821`), 204); }
      assert.equal(await get(`${base}/stream?code=4821`, other), 429, 'the TV must not help the one who guesses');
      assert.equal(await get(`${base}/report?code=4821`), 204, 'and must not be locked out for it');
      // The same from ever more addresses.
      const answers = []; for (let i = 0; i < 60; i++) answers.push(await get(`${base}/stream?code=1111`, `127.0.1.${i + 1}`));
      assert(answers[0] === 403 && answers.at(-1) === 429, 'new addresses must not give more guesses for ever');
      assert.equal(await get(`${base}/report?code=4821`), 204, 'a TV that is known stays welcome'); console.log('guessing locks out only the one who guesses');
    }
    for (let i = 0; i < 5; i++) assert.equal(await get(`${base}/stream?code=1111`), 403);
    assert.equal(await get(`${base}/stream?code=4821`), 429, 'guessing must lock out');
    await tv.waitForTimeout(1500); assert(await covers(tv), 'the TV already watching is not cut off');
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
