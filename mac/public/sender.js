'use strict';
const $ = (id) => document.getElementById(id);
let pc = null, stream = null, target = null, pending = [], statsTimer = null, failTimer = null, session = 0;

const say = (text) => { $('status').textContent = text; };

async function post(msg) {
  const r = await fetch('/signal', { method: 'POST', body: JSON.stringify({ ...msg, to: target, session }) });
  if (!r.ok) throw new Error('The TV is no longer connected.');
}

const events = new EventSource('/events?role=sender');
events.onmessage = async (e) => {
  const msg = JSON.parse(e.data);
  if (msg.type === 'addresses') {
    $('urls').textContent = msg.urls.join('   or   ') || 'No network found. Connect to Wi-Fi and restart the app.';
  } else if (msg.type === 'tvs') {
    showTvs(msg.tvs);
  } else if (msg.type === 'replaced') {
    events.close(); stop('Sharing moved to another tab on this computer.');
  } else if (pc && msg.from === target && msg.session === session) {
    try {
      if (msg.type === 'answer') {
        await pc.setRemoteDescription({ type: 'answer', sdp: stereo(msg.sdp) });
        for (const c of pending.splice(0)) await pc.addIceCandidate(c);
      } else if (pc.remoteDescription) await pc.addIceCandidate(msg.candidate);
      else pending.push(msg.candidate);
    } catch (err) { console.error(err); stop(`Could not connect: ${err.message}`); }
  }
};
events.onerror = () => { if (!pc) say('The app has stopped. Start it again to share.'); };
events.onopen = () => { if (!pc) say(''); };

function showTvs(tvs) {
  const box = $('tvs');
  box.textContent = tvs.length ? '' : 'Waiting for a TV…';
  for (const tv of tvs) {
    const b = document.createElement('button');
    b.textContent = `${tv.name} · ${tv.code}`;
    b.onclick = () => start(tv.code);
    box.append(b);
  }
}

// Chrome sends mono music unless the receiving side asks for stereo.
const stereo = (sdp) => sdp.replace(/(a=fmtp:\d+ [^\r\n]*useinbandfec=1)(?![^\r\n]*stereo)/g, '$1;stereo=1;maxaveragebitrate=192000');

async function start(code) {
  if (pc || stream) return;
  if (!navigator.mediaDevices || !navigator.mediaDevices.getDisplayMedia) return say('This browser cannot share the screen. Use Chrome or Edge on a computer.');
  try {
    stream = await navigator.mediaDevices.getDisplayMedia({
      video: { frameRate: { ideal: 60 }, width: { max: 1920 }, height: { max: 1080 } },
      audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false, suppressLocalAudioPlayback: true },
      systemAudio: 'include',
    });
  } catch (err) {
    return say(err.name === 'NotAllowedError'
      ? 'Nothing was shared. On a Mac, also allow your browser under System Settings > Privacy & Security > Screen Recording.'
      : `Could not capture the screen: ${err.message}`);
  }
  target = code; session = Date.now(); pending = [];
  try {
    const mode = $('mode').value;
    const me = pc = new RTCPeerConnection();
    const video = stream.getVideoTracks()[0];
    video.contentHint = mode;
    video.onended = () => stop('Sharing stopped.');
    for (const t of stream.getTracks()) pc.addTrack(t, stream);
    // TVs decode H.264 in hardware, so offer it first and leave the rest as backup.
    const tx = pc.getTransceivers().find((t) => t.sender.track.kind === 'video');
    const codecs = RTCRtpReceiver.getCapabilities('video').codecs;
    const h264 = (c) => c.mimeType === 'video/H264';
    if (tx.setCodecPreferences) tx.setCodecPreferences([...codecs.filter(h264), ...codecs.filter((c) => !h264(c))]);

    pc.onicecandidate = (e) => { if (e.candidate && me === pc) post({ type: 'candidate', candidate: e.candidate }).catch(() => {}); };
    pc.onconnectionstatechange = () => {
      if (me !== pc) return;
      if (pc.connectionState === 'connected') {
        clearTimeout(failTimer);
        say(stream.getAudioTracks().length ? 'Live on your TV.' : 'Live on your TV, without sound. To send sound, share again and tick the audio option.');
      }
      if (pc.connectionState === 'disconnected') say('Connection is weak, trying to recover…');
      if (pc.connectionState === 'failed') stop('Lost the connection to the TV.');
    };
    failTimer = setTimeout(() => stop('The TV did not connect. Check that both are on the same Wi-Fi, not a guest network.'), 20000);

    await pc.setLocalDescription(await pc.createOffer());
    await post({ type: 'offer', sdp: pc.localDescription.sdp });
    const p = tx.sender.getParameters();
    if (p.encodings && p.encodings.length) {
      p.encodings[0].maxBitrate = 12e6;
      p.degradationPreference = mode === 'motion' ? 'maintain-framerate' : 'maintain-resolution';
      await tx.sender.setParameters(p).catch(() => {});
    }
    if (me !== pc) return;
    $('preview').srcObject = stream;
    $('setup').hidden = true; $('live').hidden = false;
    if (pc.connectionState !== 'connected') say('Connecting to the TV…');
    watchStats();
  } catch (err) { stop(err.message); }
}

function watchStats() {
  let last = null;
  statsTimer = setInterval(async () => {
    if (!pc) return;
    for (const s of (await pc.getStats()).values()) {
      if (s.type !== 'outbound-rtp' || s.kind !== 'video') continue;
      if (last) {
        const mbps = (s.bytesSent - last.bytesSent) * 8 / (s.timestamp - last.timestamp) / 1000;
        $('stats').textContent = `${s.frameWidth || 0}×${s.frameHeight || 0} · ${Math.round(s.framesPerSecond || 0)} fps · ${mbps.toFixed(1)} Mbps`;
      }
      last = s;
    }
  }, 1000);
}

function stop(message) {
  clearInterval(statsTimer); clearTimeout(failTimer);
  if (target) post({ type: 'bye' }).catch(() => {});
  if (stream) stream.getTracks().forEach((t) => t.stop());
  if (pc) pc.close();
  pc = stream = target = null;
  $('preview').srcObject = null; $('stats').textContent = '';
  $('setup').hidden = false; $('live').hidden = true;
  say(message);
}
$('stop').onclick = () => stop('Sharing stopped.');
addEventListener('pagehide', () => {
  if (target) navigator.sendBeacon('/signal', JSON.stringify({ type: 'bye', to: target, session }));
});
