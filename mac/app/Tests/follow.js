// Opens photos on a stand-in for Google Photos, in a real browser with the real extension and the
// real Mac app, and watches the TV page. The app must already be running, with the given code.
const { chromium } = require('playwright');
const { execSync } = require('child_process');
const https = require('https'), http = require('http'), fs = require('fs'), os = require('os'), path = require('path'), assert = require('assert');
const [extension, code, zen] = process.argv.slice(2); // zen: the browser's program, to test the add-on file there
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'follow-'));
execSync(`openssl req -x509 -newkey rsa:2048 -nodes -keyout ${dir}/k -out ${dir}/c -days 2 -subj /CN=photos.google.com`, { stdio: 'ignore' });

const site = `<!doctype html><style>body{margin:0;overflow:hidden}img{position:absolute;top:0;height:100vh;width:100vw;object-fit:contain}</style><div id=v></div><script>
const all = ['A', 'B', 'C'], url = (n, size = 'w1200-h675-s-no-gm') => 'https://photos.fife.usercontent.google.com/pw/' + n + '=' + size + '?authuser=0';
document.write('<div style="position:absolute;top:120vh">' + all.map((n) => '<a href="./photo/' + n + '"><div style="background-image:url(&quot;' + url(n, 'w256-h144-no') + '&quot;)"></div></a>').join('') + '</div>');
window.goSlowly = (n) => { history.pushState(0, '', '/photo/' + n); setTimeout(() => draw(n), 2500); }; // the address first, the picture later
window.zoom = (left, top) => { // twice as large, drawn as tiles over the photo
  document.querySelector('#zoom')?.remove();
  if (left === undefined) return;
  v.insertAdjacentHTML('beforeend', '<div id=zoom style="position:absolute;inset:0;overflow:hidden"><div class="XkWAb-GfpNfc" style="position:absolute;width:200vw;height:200vh;left:' + left + 'vw;top:' + top + 'vh"><img class="XkWAb-Iak2Lc" style="width:100%;height:100%" src="' + url('A', 'x0-y0-z0-no') + '"></div></div>');
};
window.film = () => { history.pushState(0, '', '/photo/V'); v.innerHTML = '<video style="width:100vw;height:100vh" src="' + url('V', 'm22') + '"></video>'; document.querySelector('video').play(); };
window.go = (n) => { history.pushState(0, '', n ? '/album/x/photo/' + n : '/'); draw(n); };
function draw(n) { // neighbours are loaded too: one off to the side, one see-through on top
  v.innerHTML = !n ? '<img style="width:200px;height:120px" src="' + url('B') + '">' : all.map((m, i) => '<img src="' + url(m) + '" style="' + (m === n ? '' : i % 2 ? 'left:100vw' : 'opacity:0') + '">').join('');
}
draw('');</script>`;
const asked = [];
let pictures = {}, slowly = false;
const google = https.createServer({ key: fs.readFileSync(`${dir}/k`), cert: fs.readFileSync(`${dir}/c`) }, (q, r) => {
  if (q.headers.host.startsWith('photos.google.com')) return r.writeHead(200, { 'Content-Type': 'text/html', 'Set-Cookie': 'SID=me; Domain=.google.com; Path=/; Secure; HttpOnly; SameSite=Lax' }).end(site);
  if (/SID=me/.test(q.headers.cookie || '') && q.url.startsWith('/pw/V=')) {
    const film = fs.readFileSync(path.join(__dirname, 'film.mp4')), part = (q.headers.range || '').match(/bytes=(\d+)-(\d*)/);
    if (!q.url.startsWith('/pw/V=m22?')) return r.writeHead(404).end();
    const first = part ? +part[1] : 0, last = Math.min(part?.[2] ? +part[2] : film.length - 1, film.length - 1);
    return r.writeHead(part ? 206 : 200, { 'Content-Type': 'video/mp4', 'Accept-Ranges': 'bytes', 'Content-Length': last - first + 1, ...(part && { 'Content-Range': `bytes ${first}-${last}/${film.length}` }) }).end(film.subarray(first, last + 1));
  }
  const m = q.url.match(/^\/pw\/([ABC])=(?:w(\d+)-h\d+(?:-s)?|s(0)|x0-y0-z(0))-no(?:-gm)?\?authuser=0$/);
  if (!m || !/SID=me/.test(q.headers.cookie || '')) { asked.push('REFUSED ' + q.url + ' ' + q.headers.cookie); return r.writeHead(403).end(); }
  const size = m[2] || (m[3] ? 'whole' : 'tile'); asked.push(m[1] + size);
  const send = () => r.writeHead(200, { 'Content-Type': 'image/png' }).end(pictures[m[1] + (size === '3840' ? '' : size === 'whole' ? 'whole' : 'small')]);
  setTimeout(send, size === '3840' ? 800 : size === 'whole' && slowly ? 2500 : 0); // Google takes a moment to make the large copy
});
const post = (headers) => new Promise((ok, no) => http.request({ host: '127.0.0.1', port: 47811, path: '/clear', method: 'POST', headers: { 'X-Seq': '9999999999999', ...headers } }, (r) => { r.resume(); ok(r.statusCode); }).on('error', no).end());

async function startChrome(at) {
  const chrome = await chromium.launchPersistentContext(path.join(dir, 'profile'), {
    channel: 'chromium', ignoreHTTPSErrors: true,
    args: [`--disable-extensions-except=${path.resolve(extension)}`, `--load-extension=${path.resolve(extension)}`, '--ignore-certificate-errors',
      `--host-resolver-rules=MAP photos.google.com 127.0.0.1:${at},MAP *.usercontent.google.com 127.0.0.1:${at}`],
  });
  let page;
  return {
    open: async (url) => { page = await chrome.newPage(); await page.goto(url); },
    muted: () => chrome.serviceWorkers()[0].evaluate(async () => (await chrome.tabs.query({ url: 'https://photos.google.com/*' }))[0].mutedInfo.muted),
    run: (js) => page.evaluate(js), closeTab: () => page.close(), quit: () => chrome.close(),
  };
}

// Adds the add-on the way the app tells people to, restarts Zen, and carries on with what survived.
async function startZen(at) {
  const { Builder } = require('selenium-webdriver'), firefox = require('selenium-webdriver/firefox');
  const proxy = http.createServer().on('connect', (q, socket, head) => { // sends Google's names to the stand-in, and nothing else anywhere
    if (!/^(photos\.google\.com|[\w.-]+\.usercontent\.google\.com):443$/.test(q.url)) return socket.destroy();
    const to = require('net').connect(at, '127.0.0.1', () => { socket.write('HTTP/1.1 200 OK\r\n\r\n'); to.write(head); to.pipe(socket).pipe(to); });
    to.on('error', () => socket.destroy()); socket.on('error', () => to.destroy());
  });
  await new Promise((r) => proxy.listen(0, '127.0.0.1', r));
  const profile = path.join(dir, 'zen'); fs.mkdirSync(profile);
  const start = () => {
    const o = new firefox.Options().setBinary(zen).addArguments('-headless', '-profile', profile);
    o.setAcceptInsecureCerts(true);
    for (const [k, v] of Object.entries({ 'media.autoplay.default': 0, 'media.autoplay.blocking_policy': 0, 'network.proxy.type': 1, 'network.proxy.ssl': '127.0.0.1', 'network.proxy.ssl_port': proxy.address().port,
      'network.stricttransportsecurity.preloadlist': false, 'security.cert_pinning.enforcement_level': 0 })) o.setPreference(k, v);
    return new Builder().forBrowser('firefox').setFirefoxOptions(o).setFirefoxService(new firefox.ServiceBuilder().addArguments('--allow-system-access')).build();
  };
  let driver = await start();
  // Opens the file as the app does, and says what Zen answers.
  const openFile = async () => {
    await driver.executeScript(`for (const n of [...PopupNotifications.panel.children]) n.notification?.remove();
      openTrustedLinkIn(arguments[0], 'tab')`, require('url').pathToFileURL(path.resolve(extension)).href);
    return driver.wait(() => driver.executeScript(`const n = PopupNotifications.panel.firstElementChild;
      return PopupNotifications.panel.state === 'open' && n && !/progress/.test(n.id) ? n.id + ': ' + n.textContent.replace(/\\s+/g, ' ').trim().slice(0, 200) : null`), 20000);
  };
  await driver.setContext('chrome');
  console.log('browser', (await driver.getCapabilities()).get('browserVersion'), 'signatures required:', await driver.executeScript("return Services.prefs.getBoolPref('xpinstall.signatures.required')"));
  console.log('before changing the setting |', await openFile());
  await driver.executeScript("Services.prefs.setBoolPref('xpinstall.signatures.required', false)"); // what about:config does
  const asked = await openFile(); console.log('after |', asked);
  assert(/^addon-webext-permissions/.test(asked), asked);
  await driver.sleep(1500); // the button ignores very early clicks
  await driver.executeScript("PopupNotifications.panel.firstElementChild.button.click()");
  await driver.wait(() => driver.executeAsyncScript(`const done = arguments[0];
    ChromeUtils.importESModule('resource://gre/modules/AddonManager.sys.mjs').AddonManager.getAddonByID('photos@wifi-screen-share').then((a) => done(!!a?.isActive))`), 20000);
  console.log('added; restarting');
  await driver.quit(); driver = await start();
  return {
    open: async (url) => { await driver.switchTo().newWindow('tab'); await driver.get(url); },
    run: (js) => driver.executeScript(`return (${js})()`),
    closeTab: async () => { await driver.close(); await driver.switchTo().window((await driver.getAllWindowHandles())[0]); },
    quit: () => driver.quit(),
  };
}

(async () => {
  await new Promise((r) => google.listen(0, '127.0.0.1', r));
  const plain = await chromium.launch(), tv = await plain.newPage({ viewport: { width: 1920, height: 1080 }, deviceScaleFactor: 2 }); // draws pages in 4K
  const colours = { A: '#c00000', B: '#00a000', C: '#0000c0' };
  for (const [n, colour] of Object.entries(colours)) for (const [w, h, tag] of [[3840, 2160, ''], [1200, 675, 'small'], ...(n === 'C' ? [[7680, 4320, 'whole']] : [])]) {
    pictures[n + tag] = Buffer.from(await tv.evaluate(([w, h, colour]) => { // one-pixel lines in the middle show which copy arrived
      const c = document.createElement('canvas'); c.width = w; c.height = h; const g = c.getContext('2d'); g.fillStyle = colour; g.fillRect(0, 0, w, h);
      if (w >= 3840) for (let x = w / 2 - 100; x < w / 2 + 100; x++) { g.fillStyle = x % 2 ? '#fff' : '#000'; g.fillRect(x, h / 2 - 100, 1, 200); }
      g.fillStyle = '#fff'; g.fillRect(0, 0, w / 20, h / 20); // gone from the TV when zoomed in on the middle
      return c.toDataURL('image/png').split(',')[1];
    }, [w, h, colour]), 'base64');
  }
  const at = google.address().port;
  const session = zen ? await startZen(at) : await startChrome(at);
  try {
    await tv.goto(`http://127.0.0.1:8080/${code}`); await tv.click('#begin');
    await tv.waitForFunction(() => document.getElementById('panel').className === 'off', null, { timeout: 20000 });
    const seen = () => tv.evaluate(() => {
      const s = document.getElementById('still'), v = s.style.display === 'block' ? s : document.getElementById('video') || s, c = document.createElement('canvas'); c.width = 40; c.height = 1; const g = c.getContext('2d', { willReadFrequently: true });
      g.drawImage(v, 400, 400, 1, 1, 0, 0, 1, 1); const p = [...g.getImageData(0, 0, 1, 1).data];
      g.drawImage(v, 30, 30, 1, 1, 0, 0, 1, 1); const corner = g.getImageData(0, 0, 1, 1).data[1] > 200;
      g.drawImage(v, 1900, 1080, 40, 1, 0, 0, 40, 1); const d = g.getImageData(0, 0, 40, 1).data; let lines = 0;
      for (let i = 0; i < 39; i++) lines += Math.abs(d[i * 4] - d[i * 4 + 4]) / 39;
      const colour = Math.max(p[0], p[1], p[2]) < 25 ? 'black' : 'ABC'[p.indexOf(Math.max(p[0], p[1], p[2]))];
      return colour + (lines > 150 ? ' sharp' : '') + (colour === 'black' || corner ? '' : ' zoomed');
    });
    const state = () => tv.evaluate(() => { // where the picture got stuck
      const v = document.getElementById('video') || document.createElement('video'), b = v.buffered, parts = []; for (let i = 0; i < b.length; i++) parts.push(b.start(i).toFixed(2) + '-' + b.end(i).toFixed(2));
      return JSON.stringify({ ...stats, now: v.currentTime, parts, seeking: v.seeking, ready: v.readyState, size: v.videoWidth + 'x' + v.videoHeight, error: v.error?.message, frames: v.getVideoPlaybackQuality().totalVideoFrames, still: document.getElementById('still').style.display, panel: document.getElementById('status').textContent });
    });
    const expect = async (want, what, limit = 12000) => {
      const from = Date.now(); let now;
      while ((now = await seen()) !== want) { if (Date.now() - from > limit) assert.fail(`${what}: wanted ${want}, TV shows ${now}. Asked: ${asked}. TV: ${await state()}`); await tv.waitForTimeout(50); }
      console.log(`${what}: ${want}, ${Date.now() - from} ms`); return Date.now() - from;
    };
    await expect('black', 'before anything is open');
    await session.open('https://photos.google.com/');
    const page = { evaluate: session.run, waitForTimeout: (ms) => tv.waitForTimeout(ms), close: session.closeTab };
    await page.waitForTimeout(2500); assert.equal(await seen(), 'black', 'the photo grid must not be sent');
    const isPicture = () => tv.evaluate(() => document.getElementById('still').style.display === 'block' && !document.querySelector('video'));
    await page.evaluate(() => go('A')); await expect('A sharp', 'open a photo'); assert(await isPicture());
    for (let i = 0; !asked.includes('B3840'); i++) { assert(i < 50, 'the next photo must be loaded ahead'); await page.waitForTimeout(100); }
    await page.waitForTimeout(500);
    await page.evaluate(() => go('B')); await expect('B sharp', 'next photo, loaded ahead');
    await page.waitForTimeout(1500); assert.equal(asked.filter((a) => a === 'B3840').length, 1, 'loaded once');
    await page.evaluate(() => goSlowly('C')); assert(await expect('C sharp', 'next photo, before the page draws it') < 2400); await page.waitForTimeout(2500);
    await page.evaluate(() => zoom(-50, -50)); await expect('C sharp zoomed', 'zoom in on the middle, from the original');
    await page.evaluate(() => zoom(0, 0)); await expect('C', 'move to the corner');
    await page.evaluate(() => zoom()); await expect('C sharp', 'zoom out');
    // The original of a zoomed photo takes long, and another one is open by the time it comes.
    slowly = true; await page.evaluate(() => { go('A'); }); await expect('A sharp', 'back to the first'); await page.evaluate(() => go('C')); await expect('C sharp', 'and to the last'); await page.waitForTimeout(500);
    const before = asked.length; await page.evaluate(() => zoom(-50, -50)); await expect('C zoomed', 'zoom in, without the original yet'); assert(asked.slice(before).includes('Cwhole'));
    await page.evaluate(() => goSlowly('B')); await expect('B sharp', 'the next photo');
    for (const from = Date.now(); Date.now() - from < 5000;) { assert.equal(await seen(), 'B sharp', 'nothing of the zoomed one may come back'); await tv.waitForTimeout(30); }
    slowly = false; await page.evaluate(() => go('C')); await expect('C sharp', 'and back');
    await tv.evaluate(() => { const start = AudioBufferSourceNode.prototype.start; AudioBufferSourceNode.prototype.start = function (t) { for (const x of this.buffer.getChannelData(0)) window.loudest = Math.max(window.loudest || 0, Math.abs(x)); return start.call(this, t); }; });
    await page.evaluate(() => film()); await expect('A', 'open a video');
    await page.evaluate(() => { document.querySelector('video').currentTime = 5; }); await expect('B', 'skip ahead in it'); assert(!await isPicture(), 'videos play as video');
    await page.waitForTimeout(1000); const loud = await tv.evaluate(() => window.loudest); console.log('sound, loudest', loud); assert(loud > 0.2, 'the video must be heard');
    if (session.muted) assert.equal(await session.muted(), true, 'no echo from the Mac');
    await expect('C', 'it plays on'); await page.evaluate(() => { const f = document.querySelector('video'); f.pause(); f.currentTime = 1; }); await expect('A', 'paused, and moved back');
    await page.evaluate(() => go('B')); await expect('B sharp', 'a photo after the video');
    if (session.muted) assert.equal(await session.muted(), false, 'the Mac has its sound back');
    await page.evaluate(() => { go('C'); setTimeout(() => go('A'), 350); setTimeout(() => go('B'), 700); }); await page.waitForTimeout(1500); await expect('B sharp', 'flip quickly, end on B');
    await page.waitForTimeout(9000); assert.equal(await seen(), 'B sharp', 'a photo must stay while it is open'); assert(await isPicture(), 'no video may replace a photo');
    assert.equal(await post({}), 403); assert.equal(await post({ Origin: 'https://evil.example' }), 403); assert.equal(await seen(), 'B sharp', 'websites cannot control the TV');
    await page.evaluate(() => go(''));
    for (const from = Date.now(); Date.now() - from < 10000;) { assert.equal(await seen(), 'B sharp', 'back to the grid: the last photo stays'); assert(await isPicture()); await tv.waitForTimeout(100); } console.log('back to the grid: the last photo stays');
    await page.evaluate(() => go('C')); await expect('C sharp', 'open another');
    await page.waitForTimeout(500); await page.evaluate(() => go('')); await page.waitForTimeout(500);
    const late = await plain.newPage(); await late.goto(`http://127.0.0.1:8080/${code}`); await late.waitForFunction(() => document.getElementById('still').style.display === 'block', null, { timeout: 5000 });
    const colour = await late.evaluate(() => { const c = document.createElement('canvas'); c.width = c.height = 1; const g = c.getContext('2d'); g.drawImage(document.getElementById('still'), 400, 400, 1, 1, 0, 0, 1, 1); return [...g.getImageData(0, 0, 1, 1).data]; });
    assert(colour[2] > 150 && colour[0] < 50, `a page opened meanwhile must show the last photo, not ${colour}`); await late.close(); console.log('a page opened meanwhile shows the last photo');
    await page.evaluate(() => go('A')); await expect('A sharp', 'another one takes its place');
    if (process.env.BUTTONS) { // only for the test copy that release.sh makes, where signals press the buttons; they would close any other app
      const press = (name) => execSync(`pkill -${name} -x CastawayTest`), stays = async (want, what, ms = 6000) => { for (const from = Date.now(); Date.now() - from < ms;) { assert.equal(await seen(), want, what); await tv.waitForTimeout(50); } console.log(`${what}: ${want} for ${ms / 1000} s`); };
      const clear = () => press('USR1'), stopOrFollow = () => press('USR2');
      clear(); await expect('black', 'clear: a photo that is open'); await stays('black', 'clear: it stays off while still open');
      await page.evaluate(() => zoom(-50, -50)); await stays('black', 'clear: also when zoomed', 2500); await page.evaluate(() => zoom()); await stays('black', 'clear: and zoomed out', 1500);
      await page.evaluate(() => go('')); await stays('black', 'clear: back to the grid', 5000);
      await page.evaluate(() => go('A')); await expect('A sharp', 'clear: the same photo opened again');
      await page.evaluate(() => go('')); await stays('A sharp', 'clear: the grid keeps it', 4500); clear(); await expect('black', 'clear: a photo that was kept'); await stays('black', 'clear: it stays off in the grid', 5000);
      await page.evaluate(() => go('C')); await expect('C sharp', 'clear: the next photo opened');
      clear(); await expect('black', 'clear: again'); await page.evaluate(() => go('B')); await expect('B sharp', 'clear: swiping on from the cleared one');
      await page.evaluate(() => film()); await expect('A', 'clear: a video starts'); clear(); await expect('black', 'clear: a video that plays'); await stays('black', 'clear: the video stays off');
      if (session.muted) assert.equal(await session.muted(), false, 'clear: the Mac plays the sound of a cleared video');
      await page.evaluate(() => go('C')); await expect('C sharp', 'clear: a photo after the cleared video');
      stopOrFollow(); await expect('black', 'stop: a photo that is open'); await page.evaluate(() => go('B')); await stays('black', 'stop: another photo opened');
      stopOrFollow(); await expect('B sharp', 'stop: following again shows what is open');
      await page.evaluate(() => film()); await expect('A', 'stop: a video starts'); stopOrFollow(); await expect('black', 'stop: a video that plays'); await stays('black', 'stop: the video stays off');
      stopOrFollow(); await page.evaluate(() => go('A')); await expect('A sharp', 'stop: a photo after following again');
    }
    if (session.muted) { // with sound switched off; the TV page comes back by itself after the app restarts
      const restart = (sound) => execSync(`pkill -x WiFiScreenShare; sleep 2; defaults write com.example.wifiscreenshare sendsSound -bool ${sound}; open /tmp/try/Castaway.app`);
      const again = tv.waitForRequest(/\/stream\?/, { timeout: 15000 }); await page.evaluate(() => setTimeout(() => go('B'), 1000)); restart(false); await again; // the page keeps its photo up meanwhile, but another is open by now
      await expect('B sharp', 'the app restarted', 25000);
      await page.evaluate(() => film()); await expect('A', 'a video without sound');
      await tv.evaluate(() => { window.loudest = 0; }); await page.waitForTimeout(2000);
      assert.equal(await tv.evaluate(() => window.loudest), 0, 'the TV must be silent'); assert.equal(await session.muted(), false, 'the Mac plays the sound itself');
      restart(true); await page.waitForTimeout(3000);
    }
    await page.evaluate(() => go('C')); await expect('C sharp', 'a photo at the end', 25000); await page.waitForTimeout(1000); await page.close();
    for (const from = Date.now(); Date.now() - from < 12000;) { assert.equal(await seen(), 'C sharp', 'close the tab: the last photo stays'); await tv.waitForTimeout(100); } console.log('close the tab: the last photo stays');
    assert(!asked.some((a) => a.startsWith('REFUSED')), asked.join());
    console.log('PASS');
  } finally { await session.quit(); await plain.close(); google.close(); google.closeAllConnections(); }
})().then(() => process.exit(0), (e) => { console.error('FAIL', e); process.exit(1); });
