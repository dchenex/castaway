// Run as root: macOS asks everyone else for permission to use the local network, and on a build machine nobody answers.
// A stand-in LG TV: answers the search, asks once, and opens the page it is sent. The app must be running.
const dgram = require('dgram'), https = require('https'), fs = require('fs'), os = require('os'), path = require('path'), assert = require('assert');
const { execFileSync, spawn } = require('child_process'), { WebSocketServer } = require('ws'), { chromium } = require('playwright');
const [bin, code] = process.argv.slice(2), ST = 'urn:lge-com:service:webos-second-screen:1';
(async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'lg'));
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', dir + '/k', '-out', dir + '/c', '-subj', '/CN=tv', '-days', '2'], { stdio: 'ignore' });
  const mine = Object.values(os.networkInterfaces()).flat().filter((a) => a.family === 'IPv4' && !a.internal).map((a) => a.address);
  const radio = dgram.createSocket({ type: 'udp4', reuseAddr: true });
  await new Promise((r) => radio.bind(1900, r)); for (const a of mine) radio.addMembership('239.255.255.250', a);
  radio.on('message', (m, from) => { if (String(m).startsWith('M-SEARCH') && String(m).includes(ST)) radio.send(`HTTP/1.1 200 OK\r\nST: ${ST}\r\nUSN: uuid:stand-in::${ST}\r\nDLNADeviceName.lge.com: %5bLG%5d%20webOS%20TV%20TEST\r\n\r\n`, from.port, from.address); });
  const web = https.createServer({ key: fs.readFileSync(dir + '/k'), cert: fs.readFileSync(dir + '/c') }), opened = []; let asked = 0;
  new WebSocketServer({ server: web }).on('connection', (s) => {
    let allowed = false; const say = (m) => s.send(JSON.stringify(m));
    s.on('message', (raw) => {
      const m = JSON.parse(raw);
      const welcome = () => { allowed = true; say({ type: 'registered', id: m.id, payload: { 'client-key': 'secret' } }); };
      if (m.type === 'register') {
        if (m.payload.manifest.signatures || m.payload.manifest.signed) return say({ type: 'error', id: m.id, error: '403 Pairing rejected: blacklisted certificate detected' }); // as TVs from 2026 do
        if (m.payload['client-key'] === 'secret') return welcome();
        asked++; say({ type: 'response', id: m.id, payload: { pairingType: 'PROMPT', returnValue: true } }); setTimeout(welcome, 1500);
      } else if (allowed && m.uri === 'ssap://system.launcher/open' && !opened.length) { opened.push(m.payload.target); say({ type: 'response', id: m.id, payload: { returnValue: true } }); }
      else if (allowed && m.uri === 'ssap://com.webos.applicationManager/launch' && m.payload.id === 'com.webos.app.browser') { opened.push(m.payload.params.target); say({ type: 'response', id: m.id, payload: { returnValue: true } }); }
      else say({ type: 'error', id: m.id, error: '401 insufficient permissions' });
    });
  });
  await new Promise((r) => web.listen(3001, r));
  const run = (how) => new Promise((r) => spawn(bin, [how, `:8080/${code}`], { stdio: 'inherit' }).on('exit', r));
  assert.equal(await run('fresh'), 0); assert.equal(await run('again'), 0);
  assert.equal(asked, 1, 'the TV must ask only once'); assert.equal(opened.length, 2); console.log(opened);
  assert(mine.some((a) => opened[0] === `http://${a}:8080/${code}`), 'must send an address that others can reach');
  const browser = await chromium.launch(), tv = await browser.newPage(); await tv.goto(opened[0]); // nobody presses anything
  await tv.waitForFunction(() => document.getElementById('panel').className === 'off', null, { timeout: 20000 });
  console.log('the picture started by itself'); await browser.close();
  console.log('PASS');
})().then(() => process.exit(0), (e) => { console.error('FAIL', e); process.exit(1); });
