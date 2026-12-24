// Makes StreamCore/OldAppNotice.swift: what projector apps from before version 3 show, as one video frame. They cannot show photos as
// pictures, only video. node old-app-notice.js (needs ffmpeg and Playwright)
const { chromium } = require('playwright'), { execFileSync } = require('child_process'), fs = require('fs'), os = require('os'), path = require('path');
(async () => {
  const at = fs.mkdtempSync(path.join(os.tmpdir(), 'notice')), browser = await chromium.launch(), page = await browser.newPage({ viewport: { width: 1920, height: 1080 } });
  await page.setContent(`<body style="margin:0;height:1080px;background:#11161d;color:#eef2f6;font:44px/1.45 system-ui,sans-serif;display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center">
    <div style="font-size:72px;font-weight:600;margin-bottom:36px">Castaway needs an update here</div>
    <div style="max-width:1500px;text-wrap:balance">Open Downloader on this projector and install Castaway again. The address is in the Mac app, under “Projector, Chromecast or Google TV”.</div>`);
  await page.screenshot({ path: `${at}/notice.png` }); await browser.close();
  const h264 = execFileSync('ffmpeg', ['-v', 'error', '-i', `${at}/notice.png`, '-vf', 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p', '-c:v', 'libx264', '-profile:v', 'main', '-level', '4.0',
    '-preset', 'veryslow', '-crf', '24', '-x264-params', 'aud=0:sei=0', '-f', 'h264', '-']);
  const units = []; let from = -1;
  for (let i = 0; i + 3 <= h264.length; i++) if (!h264[i] && !h264[i + 1] && h264[i + 2] === 1) { if (from >= 0) units.push(h264.subarray(from, h264[i - 1] ? i : i - 1)); from = i + 3; }
  units.push(h264.subarray(from));
  const kind = (n) => units.filter((u) => (u[0] & 31) === n), slices = kind(5).map((u) => { const size = Buffer.alloc(4); size.writeUInt32BE(u.length); return Buffer.concat([size, u]); });
  const text = (b) => `Data(base64Encoded: "${b.toString('base64')}")!`;
  fs.writeFileSync(path.join(__dirname, '../StreamCore/OldAppNotice.swift'), `import Foundation

/// "Castaway needs an update here", as one video frame. Made by Tools/old-app-notice.js.
enum OldAppNotice {
    static let parameters = FMP4Writer.Parameters(sps: Array(${text(kind(7)[0])}), pps: Array(${text(kind(8)[0])}), width: 1920, height: 1080)
    static let frame = ${text(Buffer.concat(slices))}
}
`);
  console.log(`${at}/notice.png`, slices.length, 'slices,', Buffer.concat(slices).length, 'bytes');
})();
