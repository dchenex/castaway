// Tests the browser add-on alone, without a Mac: a stand-in for Google Photos on one side, for the app on the other.
// node addon.js <extension folder> [firefox program]
const { execSync } = require('child_process');
const https = require('https'), http = require('http'), zlib = require('zlib'), fs = require('fs'), os = require('os'), path = require('path'), assert = require('assert');
const [folder, firefoxAt] = process.argv.slice(2);
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'addon-')), pause = (ms) => new Promise((r) => setTimeout(r, ms));
execSync(`openssl req -x509 -newkey rsa:2048 -nodes -keyout ${dir}/k -out ${dir}/c -days 2 -subj /CN=photos.google.com`, { stdio: 'ignore' });

// Real shapes: wide, tall, very wide, and a tall video. The page asks for them as Google Photos does.
const things = { A: [4000, 3000], P: [3000, 4000], W: [8000, 2000], V: [1080, 1920], B: [4000, 3000] };
const site = `<!doctype html><style>body{margin:0;overflow:hidden}#v img,#v iframe{position:absolute;top:0;border:0;height:100vh;width:100vw;object-fit:contain}</style><div id=v></div><script>
const things = ${JSON.stringify(things)}, base = (n) => 'https://photos.fife.usercontent.google.com/pw/' + n;
document.write('<div style="position:absolute;top:60vh">' + Object.keys(things).map((n) => '<a href="./photo/' + n + '"><div class=RY3tic style="width:90px;height:90px;display:inline-block;background-image:url(&quot;' + base(n) + '=w180-h180-p-no?authuser=0&quot;)"></div></a>').join('') + '</div>');
function url(n) { const [w, h] = things[n], k = Math.min(1439 / w, 959 / h); return base(n) + '=w' + Math.round(w * k) + '-h' + Math.round(h * k) + '-s-no-gm?authuser=0'; }
window.zoom = (left) => { document.querySelector('#zoom')?.remove(); v.insertAdjacentHTML('beforeend', '<div id=zoom style="position:absolute;inset:0;overflow:hidden"><div class="XkWAb-GfpNfc" style="position:absolute;width:200vw;height:200vh;left:' + left + 'vw;top:-50vh"></div></div>'); };
window.goLate = (n) => { history.pushState(0, '', '/photo/' + n); setTimeout(() => go(n), 2500); }; // meanwhile the page still shows the one before, zoomed
window.go = (n) => {
  history.pushState(0, '', n ? '/photo/' + n : '/');
  v.innerHTML = !n ? '' : Object.keys(things).map((m) => '<img src="' + url(m) + '" style="' + (m === n ? '' : 'left:100vw') + '">').join('');
  if (n === 'V') setTimeout(() => v.insertAdjacentHTML('beforeend', '<iframe allow="autoplay" src="https://youtube.googleapis.com/embed/?autohide=1&ps=picasaweb&enablejsapi=1&origin=https%3A%2F%2Fphotos.google.com&widgetid=1"></iframe>'), 300);
};
</script>`;
const player = `<!doctype html><style>body{margin:0;background:#000}</style><video class="video-stream html5-main-video" style="width:100vw;height:100vh" muted></video><script>
fetch('/film.webm').then((r) => r.blob()).then((b) => { const f = document.querySelector('video'); f.src = URL.createObjectURL(b); f.volume = 0.5; f.play(); });
addEventListener('message', (e) => { if (e.data === 'skip') document.querySelector('video').currentTime = 7; if (e.data === 'pause') document.querySelector('video').pause(); });</script>`;

const crc = (b) => { let c = ~0; for (const x of b) { c ^= x; for (let i = 0; i < 8; i++) c = c >>> 1 ^ (c & 1 ? 0xEDB88320 : 0); } return ~c >>> 0; };
const cache = {};
function png(w, h) { // one bit for each dot, all white
  return cache[w + 'x' + h] ??= (() => {
    const row = Buffer.alloc(1 + Math.ceil(w / 8), 255); row[0] = 0;
    const part = (type, data) => { const b = Buffer.concat([Buffer.from(type), data]), n = Buffer.alloc(4), c = Buffer.alloc(4); n.writeUInt32BE(data.length); c.writeUInt32BE(crc(b)); return Buffer.concat([n, b, c]); };
    const head = Buffer.alloc(13); head.writeUInt32BE(w, 0); head.writeUInt32BE(h, 4); head[8] = 1;
    return Buffer.concat([Buffer.from('\x89PNG\r\n\x1a\n', 'latin1'), part('IHDR', head), part('IDAT', zlib.deflateSync(Buffer.concat(Array(h).fill(row)))), part('IEND', Buffer.alloc(0))]);
  })();
}
// What Google sends for an ending: it fits the photo inside the size, unless "s" stretches it or "p" or "c" crops it.
function sized([w, h], ending) {
  if (ending.startsWith('s0')) return [w, h];
  const [, maxW, maxH, flags] = ending.match(/^w(\d+)-h(\d+)(.*)$/);
  if (/-(s|p|c)(-|$)/.test(flags)) return [+maxW, +maxH];
  const k = Math.min(1, maxW / w, maxH / h);
  return [Math.round(w * k), Math.round(h * k)];
}
const film = fs.readFileSync(path.join(__dirname, 'film.mp4')), asked = [];
const google = https.createServer({ key: fs.readFileSync(`${dir}/k`), cert: fs.readFileSync(`${dir}/c`) }, (q, r) => {
  const host = q.headers.host, signedIn = /SID=me/.test(q.headers.cookie || '');
  if (host === 'photos.google.com') return r.writeHead(200, { 'Content-Type': 'text/html', 'Set-Cookie': 'SID=me; Domain=.google.com; Path=/; Secure; HttpOnly; SameSite=Lax' }).end(site);
  if (host === 'youtube.googleapis.com') return q.url === '/film.webm' ? r.writeHead(200, { 'Content-Type': 'video/webm' }).end(fs.readFileSync(process.env.WEBM)) : r.writeHead(200, { 'Content-Type': 'text/html' }).end(player);
  if (host.endsWith('.googlevideo.com')) {
    const [, first, last] = (q.headers.range || '').match(/bytes=(\d+)-(\d+)/) || [];
    if (!first) return r.writeHead(400).end();
    const end = Math.min(+last, film.length - 1); asked.push('piece');
    return r.writeHead(206, { 'Content-Type': 'video/mp4', 'Content-Range': `bytes ${first}-${end}/${film.length}` }).end(film.subarray(+first, end + 1));
  }
  const m = q.url.match(/^\/pw\/(\w)=([^?]*)\?authuser=0$/);
  if (!m || !signedIn) { asked.push('REFUSED ' + host + q.url); return r.writeHead(403).end(); }
  asked.push(m[1] + '=' + m[2]);
  if (/^m\d+$/.test(m[2])) return m[1] === 'V' && m[2] === 'm22' ? r.writeHead(302, { Location: 'https://rr3---sn-test.googlevideo.com/videoplayback?itag=22' }).end() : r.writeHead(404).end();
  const whole = m[2].startsWith('s0'), large = m[2].startsWith('w3840'), slow = m[1] === 'B' && m[2].startsWith('w1360'); // one small photo takes long
  setTimeout(() => r.writeHead(200, { 'Content-Type': 'image/png' }).end(png(...sized(things[m[1]], m[2]))), whole ? 1500 : large ? 800 : slow ? 3000 : 60);
});

// The app. Older ones (0.13 and before) do not know "&ahead" or "&row" and refuse them.
const got = []; let wanted = '', newer = false, hold = 'old';
const app = http.createServer((q, r) => {
  const parts = []; q.on('data', (d) => parts.push(d)).on('end', async () => {
    const body = Buffer.concat(parts), seq = +q.headers['x-seq'];
    if (/&(ahead|row)$/.test(q.url) && !newer) return r.writeHead(403).end();
    if (q.url === '/hold') {
      if (hold === 'old') return r.writeHead(403).end();
      if (body.length) hold = String(body) === 'on' ? 'held' : 'free';
      return r.end(hold);
    }
    if (q.url.startsWith('/photo') && body[0] === 0xff) { got.push({ what: 'strip', seq, at: Date.now() }); if (process.env.STRIP) fs.writeFileSync(process.env.STRIP, body); }
    else if (q.url.startsWith('/photo')) got.push({ what: 'photo', step: +q.url.match(/step=(\d)/)[1], w: body.readUInt32BE(16), h: body.readUInt32BE(20), seq, at: Date.now() });
    else if (q.url === '/film') got.push({ what: 'film', seq, at: Date.now(), ...JSON.parse(body) });
    else if (q.url.startsWith('/bytes')) got.push({ what: 'bytes', length: body.length, from: +q.url.split('=')[1] });
    else if (!['/want', '/beat'].includes(q.url)) got.push({ what: q.url.slice(1), seq, text: String(body) });
    if (q.url === '/want' && !wanted) await pause(300);
    r.end(q.url === '/want' ? wanted : q.url === '/beat' ? 'on' : q.url === '/film' ? 'sound' : 'ok'); if (q.url === '/want') wanted = '';
  });
});

async function startChrome(at) {
  const { chromium } = require('playwright'), x = path.resolve(folder);
  const chrome = await chromium.launchPersistentContext(path.join(dir, 'profile'), { channel: 'chromium', ignoreHTTPSErrors: true, args: [`--disable-extensions-except=${x}`, `--load-extension=${x}`, '--ignore-certificate-errors', '--autoplay-policy=no-user-gesture-required', '--no-proxy-server',
    `--host-resolver-rules=${['photos.google.com', '*.usercontent.google.com', 'youtube.googleapis.com', '*.googlevideo.com'].map((h) => `MAP ${h} 127.0.0.1:${at}`).join()}`] });
  const page = await chrome.newPage(); await page.goto('https://photos.google.com/');
  return { run: (js) => page.evaluate(`(${js})()`), quit: () => chrome.close(), shot: (to) => page.screenshot({ path: to }),
    details: async () => {
      const popup = await chrome.newPage(), id = chrome.serviceWorkers()[0].url().split('/')[2];
      await popup.addInitScript(() => { const q = chrome.tabs.query; chrome.tabs.query = async () => q({ url: 'https://photos.google.com/*' }); });
      await popup.goto(`chrome-extension://${id}/details.html`); await popup.waitForFunction(() => document.getElementById('text').value !== 'Looking…');
      const text = await popup.evaluate(() => document.getElementById('text').value); await popup.close(); await page.bringToFront(); return text;
    } };
}
async function startFirefox(at) {
  const { Builder } = require('selenium-webdriver'), firefox = require('selenium-webdriver/firefox');
  const proxy = http.createServer().on('connect', (q, socket, head) => {
    if (!/^(photos\.google\.com|youtube\.googleapis\.com|[\w.-]+\.(usercontent\.google|googlevideo)\.com):443$/.test(q.url)) return socket.destroy();
    const to = require('net').connect(at, '127.0.0.1', () => { socket.write('HTTP/1.1 200 OK\r\n\r\n'); to.write(head); to.pipe(socket).pipe(to); });
    to.on('error', () => socket.destroy()); socket.on('error', () => to.destroy());
  });
  await new Promise((r) => proxy.listen(0, '127.0.0.1', r));
  const x = path.join(dir, 'x'); fs.cpSync(folder, x, { recursive: true }); fs.renameSync(path.join(x, 'manifest-firefox.json'), path.join(x, 'manifest.json'));
  execSync('zip -qr ../x.xpi .', { cwd: x });
  const o = new firefox.Options().setBinary(firefoxAt).addArguments('-headless'); o.setAcceptInsecureCerts(true);
  for (const [k, v] of Object.entries({ 'media.autoplay.default': 0, 'media.autoplay.blocking_policy': 0, 'network.proxy.type': 1, 'network.proxy.ssl': '127.0.0.1', 'network.proxy.ssl_port': proxy.address().port,
    'network.stricttransportsecurity.preloadlist': false, 'security.cert_pinning.enforcement_level': 0 })) o.setPreference(k, v);
  const service = new firefox.ServiceBuilder(process.env.GECKODRIVER).addArguments('--allow-system-access');
  const driver = await new Builder().forBrowser('firefox').setFirefoxOptions(o).setFirefoxService(service).build();
  await driver.installAddon(path.join(dir, 'x.xpi'), true);
  await driver.get('https://photos.google.com/');
  return { run: (js) => driver.executeScript(`return (${js})()`), quit: () => driver.quit(), shot: async (to) => fs.writeFileSync(to, await driver.takeScreenshot(), 'base64') };
}

(async () => {
  await new Promise((r) => google.listen(0, '127.0.0.1', r)); await new Promise((r) => app.listen(47811, '127.0.0.1', r));
  const browser = await (firefoxAt ? startFirefox : startChrome)(google.address().port);
  const until = async (what, check, limit = 8000) => { const from = Date.now(); for (;;) { const hit = check(); if (hit) { console.log(`${what}: ${Date.now() - from} ms`); return hit; } if (Date.now() - from > limit) assert.fail(`${what}. Got ${JSON.stringify(got.slice(-6))}. Asked ${asked.slice(-12)}`); await pause(20); } };
  const shapes = (from) => { for (const p of got.slice(from).filter((g) => g.what === 'photo')) assert(Object.values(things).some(([w, h]) => Math.abs(p.w / p.h / (w / h) - 1) < 0.01), `the shape changed: ${p.w}x${p.h}`); };
  const open = async (n, size, what, limit) => {
    const from = got.length; await browser.run(`() => go('${n}')`);
    const hit = await until(what, () => got.slice(from).find((g) => g.what === 'photo' && `${g.w}x${g.h}` === size), limit);
    await pause(300); shapes(from); assert(!got.slice(from).some((g) => g.what === 'strip' && g.seq > hit.seq), 'no small photos over a photo'); return hit;
  };
  try {
    await until('small photos while browsing', () => got.find((g) => g.what === 'strip'));
    const before = got.length;
    await browser.run(`() => document.dispatchEvent(new MouseEvent('mousemove', { clientX: 150, clientY: innerHeight * 0.6 + 40, bubbles: true }))`);
    const moved = await until('the row moves on without waiting for a slow one', () => got.slice(before).find((g) => g.what === 'strip' && g.seq > got.find((s) => s.what === 'strip').seq), 1200);
    await until('which is filled in later', () => got.filter((g) => g.what === 'strip' && g.seq === moved.seq).length === 2);
    await pause(1500); assert(!got.some((g) => g.what === 'photo'), 'the grid is not a photo');
    const strips = got.filter((g) => g.what === 'strip').length; assert(strips >= 2 && strips <= 4, `drawn only when something changes, not ${strips} times`);
    await open('A', '2880x2160', 'a wide photo');
    // The button that holds the photo on the TV: only if the app knows it, and gone when the mouse rests.
    const button = () => browser.run(`() => { const h = document.querySelector('castaway-hold'); return !h || h.style.display === 'none' ? '' : h.shadowRoot.querySelector('button').textContent; }`);
    const move = `document.dispatchEvent(new MouseEvent('mousemove', { bubbles: true }))`, click = `document.querySelector('castaway-hold').shadowRoot.querySelector('button').click()`;
    const says = async (text, what) => { for (let i = 0; await button() !== text; i++) { assert(i < 60, `${what}: the button says "${await button()}"`); await pause(100); } console.log(what); };
    await browser.run(`() => { ${move} }`); await pause(1300); assert.equal(await button(), '', 'no button with an app that cannot hold');
    hold = 'free'; await pause(1200); await browser.run(`() => { ${move} }`); await says('Hold on TV', 'the hold button is there');
    if (process.env.HOLD) await browser.shot(process.env.HOLD);
    await says('', 'it goes away when the mouse rests');
    await browser.run(`() => { ${click} }`); await says('Held on TV · Let go', 'held, and says so'); assert.equal(hold, 'held');
    await pause(3500); assert.equal(await button(), 'Held on TV · Let go', 'it stays in sight while held');
    if (process.env.HELD) await browser.shot(process.env.HELD);
    await browser.run(`() => { ${click}; ${move} }`); await says('Hold on TV', 'let go'); assert.equal(hold, 'free');
    hold = 'held'; await says('Held on TV · Let go', 'held from the app'); hold = 'none'; await says('', 'nothing to hold');
    await until('the next one is loaded ahead', () => asked.some((a) => a.startsWith('P=w3840'))); await pause(1200);
    await open('P', '1620x2160', 'a tall photo keeps its shape', 600); await pause(1200);
    await open('W', '3840x960', 'a very wide photo keeps its shape', 600); await pause(1200);
    let from = got.length; await browser.run(`() => go('V')`);
    const first = await until('a video plays', () => got.slice(from).find((g) => g.what === 'film' && g.playing)); assert.equal(first.size, film.length); shapes(from);
    wanted = '1000-60999'; const piece = await until('a piece of the video', () => got.find((g) => g.what === 'bytes')); assert.equal(piece.length, 60000); assert.equal(piece.from, 1000);
    if (process.env.SHOT) await browser.shot(process.env.SHOT);
    from = got.length; await browser.run(`() => document.querySelector('iframe').contentWindow.postMessage('skip', '*')`);
    await until('skipping in the video', () => got.slice(from).find((g) => g.what === 'film' && g.time >= 7));
    if (browser.details) console.log(await browser.details());
    from = got.length; await browser.run(`() => document.querySelector('iframe').contentWindow.postMessage('pause', '*')`);
    await until('pausing it', () => got.slice(from).find((g) => g.what === 'film' && !g.playing));
    await open('B', '2880x2160', 'a photo after the video');
    from = got.length; await browser.run(`() => go('')`); await until('back to the grid', () => got.slice(from).find((g) => g.what === 'clear')); await until('small photos again', () => got.slice(from).find((g) => g.what === 'strip'));
    newer = true; await open('P', '1620x2160', 'a photo again, with the newer app', 600);
    // Zooming in fetches the original, which takes long. By then another photo is open, and neither it nor the zoom may land on that one.
    const zoomed = (from, seq) => got.slice(from).filter((g) => g.seq >= seq && (g.step === 3 || (g.what === 'view' && g.text !== 'whole')));
    await open('A', '2880x2160', 'back to the wide photo'); await pause(1000);
    from = got.length; await browser.run(`() => zoom(-50)`); await until('zooming in', () => got.slice(from).find((g) => g.what === 'view')); await until('asks for the original', () => asked.some((a) => a.startsWith('A=s0')));
    from = got.length; await browser.run(`() => goLate('P')`);
    const early = await until('the next photo, before the page draws it', () => got.slice(from).find((g) => g.what === 'photo' && g.h === 2160 && g.w === 1620), 700);
    await pause(4500);
    assert.deepEqual(zoomed(from, early.seq), [], 'nothing of the photo before may come for the one that is open'); assert(!got.slice(from).some((g) => g.what === 'photo' && g.w > g.h), 'nor may the photo before come back'); console.log('nothing late');
    from = got.length; await browser.run(`() => zoom(-50)`); await until('zooming in on the new one', () => got.slice(from).find((g) => g.what === 'view'));
    const whole = await until('from its own original', () => got.slice(from).find((g) => g.step === 3)); assert.equal(`${whole.w}x${whole.h}`, '3000x4000');
    assert(!asked.some((a) => a.startsWith('REFUSED')), asked.join()); assert(!asked.some((a) => /^\w=w3840-h2160-.*\bs\b/.test(a)), asked.join());
    console.log('PASS');
  } finally { await browser.quit(); }
})().then(() => process.exit(0), (e) => { console.error('FAIL', e); process.exit(1); });
