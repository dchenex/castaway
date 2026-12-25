'use strict';
// Castaway: serves the two pages and introduces the computer to the TV.
// The picture and sound go straight from browser to browser (WebRTC), not through here.
const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const FIRST_PORT = Number(process.env.PORT) || 8080;
const GRACE_MS = 8000; // how long a TV may drop off Wi-Fi before we forget it
const FILES = {
  '/sender.js': ['sender.js', 'text/javascript'],
  '/tv.js': ['tv.js', 'text/javascript'],
  '/style.css': ['style.css', 'text/css'],
};

const tvs = new Map(); // secret id -> { code, name, stream, ip, serverIp, timer }
let sender = null;

const plainIp = (ip) => (ip || '').replace(/^::ffff:/, '');
const isLoopback = (ip) => ip === '::1' || plainIp(ip).startsWith('127.');

// Only pages opened as localhost on this computer may control what is shared.
function isThisComputer(req) {
  const host = req.headers.host || '';
  return isLoopback(req.socket.remoteAddress) && /^(localhost|127\.0\.0\.1)(:\d+)?$/.test(host);
}
const sameOrigin = (req) => !req.headers.origin || req.headers.origin === `http://${req.headers.host}`;

function lanAddresses() {
  const virtual = /^(docker|br-|veth|vmnet|vbox|utun|tun|tap|vEthernet|VirtualBox|VMware|Tailscale)/i;
  const found = [];
  for (const [name, list] of Object.entries(os.networkInterfaces())) {
    for (const a of list) {
      if (a.family !== 'IPv4' || a.internal || a.address.startsWith('169.254.')) continue;
      const rank = virtual.test(name) ? 2 : a.address.startsWith('192.168.') ? 0 : 1;
      found.push({ address: a.address, rank });
    }
  }
  return found.sort((a, b) => a.rank - b.rank).map((a) => a.address);
}

function describeTv(ua = '') {
  if (/Tizen|SMART-TV.*Samsung/i.test(ua)) return 'Samsung TV';
  if (/Web0S|webOS/i.test(ua)) return 'LG TV';
  if (/AFT|Silk/.test(ua)) return 'Fire TV';
  if (/BRAVIA/i.test(ua)) return 'Sony TV';
  if (/Android/i.test(ua)) return 'Android device';
  return 'Screen';
}

function newCode() {
  const used = new Set([...tvs.values()].map((t) => t.code));
  let code;
  do code = String(1000 + Math.floor(Math.random() * 9000)); while (used.has(code));
  return code;
}

const send = (stream, msg) => { if (stream) stream.write(`data: ${JSON.stringify(msg)}\n\n`); };
const publishTvs = () => send(sender, {
  type: 'tvs',
  tvs: [...tvs.values()].map(({ code, name }) => ({ code, name })),
});

// Browsers hide their address behind a "something.local" name that many TVs cannot
// look up. We already know the real address, so swap it in.
function revealAddress(msg, ip) {
  if (!ip) return msg;
  const fix = (s) => s.replace(/[0-9a-f-]{36}\.local/gi, ip);
  if (msg.candidate && typeof msg.candidate.candidate === 'string') msg.candidate.candidate = fix(msg.candidate.candidate);
  if (typeof msg.sdp === 'string') msg.sdp = fix(msg.sdp);
  return msg;
}

function openStream(req, res) {
  res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store' });
  res.write('retry: 1500\n\n');
  const beat = setInterval(() => res.write(': ping\n\n'), 15000);
  res.on('close', () => clearInterval(beat));
}

function handleEvents(req, res, url) {
  if (url.searchParams.get('role') === 'sender') {
    if (!isThisComputer(req)) return fail(res, 403);
    openStream(req, res);
    if (sender) { send(sender, { type: 'replaced' }); sender.end(); }
    sender = res;
    res.on('close', () => { if (sender === res) sender = null; });
    send(res, { type: 'addresses', urls: lanAddresses().map((a) => `http://${a}:${server.address().port}`) });
    return publishTvs();
  }
  const id = url.searchParams.get('id') || '';
  if (!/^[0-9a-f]{32}$/.test(id)) return fail(res, 400);
  if (!tvs.has(id) && tvs.size >= 20) return fail(res, 503);
  openStream(req, res);
  const tv = tvs.get(id) || { code: newCode(), name: describeTv(req.headers['user-agent']) };
  clearTimeout(tv.timer);
  if (tv.stream) tv.stream.end();
  tv.stream = res;
  tv.ip = plainIp(req.socket.remoteAddress);
  tv.serverIp = plainIp(req.socket.localAddress);
  tvs.set(id, tv);
  res.on('close', () => {
    if (tv.stream !== res) return;
    tv.stream = null;
    tv.timer = setTimeout(() => { tvs.delete(id); publishTvs(); }, GRACE_MS);
  });
  send(res, { type: 'hello', code: tv.code });
  publishTvs();
}

function handleSignal(req, res) {
  if (!sameOrigin(req)) return fail(res, 403);
  let body = '';
  req.setEncoding('utf8');
  req.on('data', (c) => { body += c; if (body.length > 200000) req.destroy(); });
  req.on('end', () => {
    let msg;
    try { msg = JSON.parse(body); } catch { return fail(res, 400); }
    if (!msg || typeof msg !== 'object') return fail(res, 400);
    if (msg.to) { // computer -> TV
      if (!isThisComputer(req)) return fail(res, 403);
      const tv = [...tvs.values()].find((t) => t.code === msg.to);
      if (!tv || !tv.stream) return fail(res, 404);
      send(tv.stream, revealAddress(msg, tv.serverIp));
    } else { // TV -> computer
      const tv = tvs.get(msg.id);
      if (!tv) return fail(res, 403);
      delete msg.id;
      if (!['answer', 'candidate'].includes(msg.type)) return fail(res, 400);
      send(sender, { ...revealAddress(msg, tv.ip), from: tv.code });
    }
    res.writeHead(204).end();
  });
}

function fail(res, status) { res.writeHead(status, { 'Content-Type': 'text/plain' }).end(http.STATUS_CODES[status]); }

function sendFile(res, name, type) {
  res.writeHead(200, { 'Content-Type': `${type}; charset=utf-8`, 'Cache-Control': 'no-store', 'X-Frame-Options': 'DENY' });
  fs.createReadStream(path.join(__dirname, 'public', name)).pipe(res);
}

const server = http.createServer((req, res) => {
  let url;
  try { url = new URL(req.url, 'http://x'); } catch { return fail(res, 400); } // such as "//"
  if (req.method === 'POST' && url.pathname === '/signal') return handleSignal(req, res);
  if (req.method !== 'GET') return fail(res, 405);
  if (url.pathname === '/events') return handleEvents(req, res, url);
  if (url.pathname === '/') return sendFile(res, isThisComputer(req) ? 'sender.html' : 'tv.html', 'text/html');
  if (url.pathname === '/tv') return sendFile(res, 'tv.html', 'text/html');
  if (FILES[url.pathname]) return sendFile(res, ...FILES[url.pathname]);
  fail(res, 404);
});

// The Mac app holds our input open. When the app goes away, so do we.
if (process.env.EXIT_WITH_PARENT) process.stdin.on('end', () => process.exit()).resume();

let port = FIRST_PORT;
server.on('error', (e) => {
  if (e.code === 'EADDRINUSE' && port < FIRST_PORT + 10) return server.listen(++port);
  console.error(`Could not start: ${e.message}`);
  process.exit(1);
});
server.on('listening', () => {
  const here = `http://localhost:${port}`;
  const lan = lanAddresses();
  console.log(`\nCastaway is running.\n\n  On this computer:  ${here}`);
  console.log(lan.length ? `  On your TV:        ${lan.map((a) => `http://${a}:${port}`).join('  or  ')}` : '  No Wi-Fi or network connection found.');
  console.log('\nKeep this window open while sharing. Press Ctrl+C to stop.\n');
  if (!process.env.NO_OPEN) openBrowser(here);
});
server.listen(port);

function openBrowser(link) {
  const [cmd, args] = process.platform === 'darwin' ? ['open', [link]]
    : process.platform === 'win32' ? ['cmd', ['/c', 'start', '', link]] : ['xdg-open', [link]];
  spawn(cmd, args, { stdio: 'ignore', detached: true }).on('error', () => {}).unref();
}
