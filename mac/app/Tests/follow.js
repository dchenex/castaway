// Opens photos on a stand-in for Google Photos, in a real browser with the real extension and the
// real Mac app, and watches the TV page. The app must already be running, with the given code.
const { chromium } = require('playwright');
const { execSync } = require('child_process');
const https = require('https'), http = require('http'), fs = require('fs'), os = require('os'), path = require('path'), assert = require('assert');
const [extension, code, zen] = process.argv.slice(2); // zen: the browser's program, to test the add-on file there
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'follow-'));
execSync(`openssl req -x509 -newkey rsa:2048 -nodes -keyout ${dir}/k -out ${dir}/c -days 2 -subj /CN=photos.google.com`, { stdio: 'ignore' });

const site = `<!doctype html><style>body{margin:0;overflow:hidden}img{position:absolute;top:0;height:100vh;width:100vw;object-fit:contain}</style><div id=v></div><script>
const all = ['A', 'B', 'C'], url = (n) => 'https://photos.fife.usercontent.google.com/pw/' + n + '=w1200-h675-s-no-gm?authuser=0';
window.go = (n) => { history.pushState(0, '', n ? '/album/x/photo/' + n : '/'); draw(n); };
function draw(n) { // neighbours are loaded too: one off to the side, one see-through on top
  v.innerHTML = !n ? '<img style="width:200px;height:120px" src="' + url('B') + '">' : all.map((m, i) => '<img src="' + url(m) + '" style="' + (m === n ? '' : i % 2 ? 'left:100vw' : 'opacity:0') + '">').join('');
}
draw('');</script>`;
const asked = [];
let pictures = {};
const google = https.createServer({ key: fs.readFileSync(`${dir}/k`), cert: fs.readFileSync(`${dir}/c`) }, (q, r) => {
  if (q.headers.host.startsWith('photos.google.com')) return r.writeHead(200, { 'Content-Type': 'text/html', 'Set-Cookie': 'SID=me; Domain=.google.com; Path=/; Secure; HttpOnly; SameSite=Lax' }).end(site);
  const m = q.url.match(/^\/pw\/([ABC])=w(\d+)-h(\d+)-s-no-gm\?authuser=0$/);
  if (!m || !/SID=me/.test(q.headers.cookie || '')) { asked.push('REFUSED ' + q.url + ' ' + q.headers.cookie); return r.writeHead(403).end(); }
  asked.push(m[1] + m[2]);
  r.writeHead(200, { 'Content-Type': 'image/png' }).end(pictures[m[1] + (m[2] === '3840' ? '' : 'small')]);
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
    for (const [k, v] of Object.entries({ 'network.proxy.type': 1, 'network.proxy.ssl': '127.0.0.1', 'network.proxy.ssl_port': proxy.address().port,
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
  const plain = await chromium.launch(), tv = await plain.newPage();
  const colours = { A: '#c00000', B: '#00a000', C: '#0000c0' };
  for (const [n, colour] of Object.entries(colours)) for (const [w, h, tag] of [[3840, 2160, ''], [1200, 675, 'small']]) {
    pictures[n + tag] = Buffer.from(await tv.evaluate(([w, h, colour]) => { // one-pixel lines in the middle show which copy arrived
      const c = document.createElement('canvas'); c.width = w; c.height = h; const g = c.getContext('2d'); g.fillStyle = colour; g.fillRect(0, 0, w, h);
      if (w === 3840) for (let x = 1800; x < 2000; x++) { g.fillStyle = x % 2 ? '#fff' : '#000'; g.fillRect(x, 1000, 1, 200); }
      return c.toDataURL('image/png').split(',')[1];
    }, [w, h, colour]), 'base64');
  }
  const at = google.address().port;
  const session = zen ? await startZen(at) : await startChrome(at);
  try {
    await tv.goto(`http://127.0.0.1:8080/${code}`); await tv.click('#begin');
    await tv.waitForFunction(() => document.getElementById('panel').className === 'off', null, { timeout: 20000 });
    const seen = () => tv.evaluate(() => {
      const v = document.getElementById('video'), c = document.createElement('canvas'); c.width = 40; c.height = 1; const g = c.getContext('2d', { willReadFrequently: true });
      g.drawImage(v, 400, 400, 1, 1, 0, 0, 1, 1); const p = [...g.getImageData(0, 0, 1, 1).data];
      g.drawImage(v, 1880, 1100, 40, 1, 0, 0, 40, 1); const d = g.getImageData(0, 0, 40, 1).data; let lines = 0;
      for (let i = 0; i < 39; i++) lines += Math.abs(d[i * 4] - d[i * 4 + 4]) / 39;
      const colour = Math.max(p[0], p[1], p[2]) < 25 ? 'black' : 'ABC'[p.indexOf(Math.max(p[0], p[1], p[2]))];
      return colour + (lines > 150 ? ' sharp' : '');
    });
    const expect = async (want, what) => {
      const from = Date.now(); let now;
      while ((now = await seen()) !== want) { if (Date.now() - from > 12000) assert.fail(`${what}: wanted ${want}, TV shows ${now}. Asked: ${asked}`); await tv.waitForTimeout(50); }
      console.log(`${what}: ${want}, ${Date.now() - from} ms`);
    };
    await expect('black', 'before anything is open');
    await session.open('https://photos.google.com/');
    const page = { evaluate: session.run, waitForTimeout: (ms) => tv.waitForTimeout(ms), close: session.closeTab };
    await page.waitForTimeout(2500); assert.equal(await seen(), 'black', 'the photo grid must not be sent');
    await page.evaluate(() => go('A')); await expect('A sharp', 'open a photo');
    await page.evaluate(() => go('B')); await expect('B sharp', 'next photo');
    await page.evaluate(() => { go('C'); setTimeout(() => go('A'), 350); setTimeout(() => go('B'), 700); }); await page.waitForTimeout(1500); await expect('B sharp', 'flip quickly, end on B');
    await page.waitForTimeout(9000); assert.equal(await seen(), 'B sharp', 'a photo must stay while it is open');
    assert.equal(await post({}), 403); assert.equal(await post({ Origin: 'https://evil.example' }), 403); assert.equal(await seen(), 'B sharp', 'websites cannot control the TV');
    await page.evaluate(() => go('')); await expect('black', 'back to the grid');
    await page.evaluate(() => go('C')); await expect('C sharp', 'open another');
    await page.close(); await expect('black', 'close the tab');
    assert(!asked.some((a) => a.startsWith('REFUSED')), asked.join());
    console.log('PASS');
  } finally { await session.quit(); await plain.close(); google.close(); google.closeAllConnections(); }
})().then(() => process.exit(0), (e) => { console.error('FAIL', e); process.exit(1); });
