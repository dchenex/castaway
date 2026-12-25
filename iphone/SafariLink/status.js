// The panel that opens from Safari's page menu: whether Castaway may work here, and whether it reaches the app.
const ext = globalThis.browser ?? chrome, $ = (id) => document.getElementById(id);
const origins = ext.runtime.getManifest().host_permissions;

async function look() {
  const allowed = await ext.permissions.contains({ origins }).catch(() => false);
  $('sites').textContent = allowed ? '✓ Allowed on Google Photos.' : '✗ Not allowed on all of Google Photos yet. Choose Always Allow on Every Website.';
  $('allow').hidden = allowed;
  const answer = await new Promise((done) => {
    const line = ext.runtime.connect();
    line.onMessage.addListener((m) => { done(m); line.disconnect(); });
    line.onDisconnect.addListener(() => done(null));
    setTimeout(done, 15000);
  });
  $('app').textContent = answer?.text === 'off' ? '✗ In the Castaway app, turn on "Show photos I open in Safari".'
    : answer?.text !== undefined ? `✓ Reaches the Castaway app.${allowed ? ' Reload this page once, then open a photo.' : ''}`
    : `✗ Can't reach the Castaway app. Open it and leave it open. (${answer?.error ?? 'no answer'})`;
}
$('allow').addEventListener('click', () => ext.permissions.request({ origins }).catch(() => false).then(look));
look();
