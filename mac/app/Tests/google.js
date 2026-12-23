// A stand-in for Google's sign-in and Photos Picker, strict about what the app sends.
const http = require('http'), crypto = require('crypto'), assert = require('assert'), { spawn } = require('child_process');
let challenge, redirect, polls = 0, listed = 0, deleted = false; const served = {};
const server = http.createServer((q, r) => {
  let body = ''; q.on('data', (c) => { body += c; }); q.on('end', () => {
    const u = new URL(q.url, base), p = u.searchParams, json = (o, s = 200) => r.writeHead(s, { 'Content-Type': 'application/json' }).end(JSON.stringify(o));
    try {
      if (u.pathname === '/auth') {
        assert.equal(p.get('client_id'), 'id+1'); assert.equal(p.get('code_challenge_method'), 'S256'); assert.equal(p.get('scope'), 'https://www.googleapis.com/auth/photospicker.mediaitems.readonly');
        challenge = p.get('code_challenge'); redirect = p.get('redirect_uri'); assert.match(redirect, /^http:\/\/127\.0\.0\.1:\d+$/);
        return r.writeHead(302, { Location: `${redirect}?state=${encodeURIComponent(p.get('state'))}&code=4%2Fabc` }).end();
      }
      if (u.pathname === '/token') {
        const f = new URLSearchParams(body); assert.equal(f.get('code'), '4/abc'); assert.equal(f.get('client_secret'), 's/2'); assert.equal(f.get('redirect_uri'), redirect);
        assert.equal(crypto.createHash('sha256').update(f.get('code_verifier')).digest('base64url'), challenge);
        return json({ access_token: 'T', expires_in: 3599 });
      }
      if (u.pathname === '/pick/autoclose') return r.end('picked');
      assert.equal(q.headers.authorization, 'Bearer T');
      if (q.method === 'POST' && u.pathname === '/v1/sessions') return json({ id: 's1', pickerUri: `${base}/pick`, pollingConfig: { pollInterval: '1s', timeoutIn: '60s' } });
      if (q.method === 'DELETE' && u.pathname === '/v1/sessions/s1') { deleted = true; return json({}); }
      if (u.pathname === '/v1/sessions/s1') return json({ id: 's1', mediaItemsSet: ++polls > 1 });
      if (u.pathname === '/v1/mediaItems') {
        assert.equal(p.get('sessionId'), 's1');
        const item = (id, type = 'PHOTO', link = `${base}/img/${id}`) => ({ id, type, mediaFile: { baseUrl: link } });
        if (!p.get('pageToken')) { listed++; return json({ mediaItems: [item('p1'), item('v1', 'VIDEO'), item('p2', 'PHOTO', `${base}/img/${listed > 1 ? 'p2' : 'old'}`)], nextPageToken: 'n+2' }); }
        assert.equal(p.get('pageToken'), 'n+2'); return json({ mediaItems: [item('p3')] });
      }
      if (u.pathname === '/img/p1=w400-h400') return r.end('small p1');
      const m = u.pathname.match(/^\/img\/(p\d)=w3840-h2160$/);
      if (m && !served[m[1]]) { served[m[1]] = 1; return r.end(`bytes of ${m[1]}`); }
      r.writeHead(403).end();
    } catch (e) { console.error(q.method, q.url, e.message); r.writeHead(400).end('{}'); }
  });
});
let base;
server.listen(0, '127.0.0.1', () => {
  base = `http://127.0.0.1:${server.address().port}`;
  const app = spawn(process.argv[2], [base], { stdio: 'inherit' });
  const late = setTimeout(() => app.kill(), 40000);
  app.on('exit', (code) => { clearTimeout(late); server.close(); server.closeAllConnections(); const ok = code === 0 && deleted; console.log(ok ? 'PASS' : `FAIL ${code} ${deleted}`); process.exit(ok ? 0 : 1); });
});
