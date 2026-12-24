#!/bin/bash
# Tests the Safari extension's scripts in Chromium, with stand-ins for Google Photos and the app. Safari itself may differ.
#   safari.sh            the extension reaches the app directly
#   safari.sh apple      it may not, so everything goes through Apple's messages
set -euo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d); TEST=mac/app/Tests/addon-phone.tmp.js; trap 'rm -rf "$T" "$TEST"' EXIT
mkdir "$T/x"; cp -R iphone/SafariLink/*.{js,json,html} mac/extension/{background,read,watch,hold,player}.js mac/extension/icons "$T/x/"
node iphone/Tests/panel.js "$T/x"
if [ "${1:-}" = apple ]; then
  { cat <<'JS'
chrome.runtime.sendNativeMessage = async (_, { path, seq, body }) => {
  const r = await app('http://127.0.0.1:47813' + path, { method: 'POST', headers: { 'X-Seq': seq }, body: Uint8Array.from(atob(body), (c) => c.charCodeAt(0)) });
  return { status: r.status, text: await r.text() };
};
const app = fetch.bind(globalThis);
JS
    sed 's/127.0.0.1:47813/127.0.0.1:47999/' iphone/SafariLink/worker.js; } > "$T/x/worker.js"
fi
ffmpeg -v error -i mac/app/Tests/film.mp4 -c:v libvpx -deadline realtime -an "$T/film.webm"
sed -e 's/47811/47813/' -e 's/w1360/w680/' -e 's/if (browser.details).*//' -e "s/newer = true; await/await/; s/newer = false/newer = true/" \
  -e "s/    console.log('PASS');/    await pause(4500); console.log(got.filter((g) => g.what === 'note').map((g) => g.text).join('\\\\n')); console.log('PASS');/" mac/app/Tests/addon.js > "$TEST"
WEBM="$T/film.webm" node "$TEST" "$T/x"
