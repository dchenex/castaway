// TV browsers are often years old, so this file sticks to older JavaScript.
(function () {
  'use strict';
  function $(id) { return document.getElementById(id); }
  var video = $('video'), pc = null, session = null, pending = [];
  var bytes = crypto.getRandomValues(new Uint8Array(16)), id = '';
  for (var i = 0; i < bytes.length; i++) id += ('0' + bytes[i].toString(16)).slice(-2);

  function say(text) { $('status').textContent = text; }
  function post(msg) {
    msg.id = id; msg.session = session;
    var x = new XMLHttpRequest();
    x.open('POST', '/signal'); x.send(JSON.stringify(msg));
  }
  function reset(text) {
    if (pc) pc.close();
    pc = null; session = null; pending = [];
    video.srcObject = null;
    $('sound').hidden = true; $('panel').hidden = false;
    say(text || '');
  }
  function play() {
    video.muted = false;
    var p = video.play();
    if (p) p.catch(function () { // sound blocked until a button press: show the picture anyway
      video.muted = true; video.play().catch(function () {});
      $('sound').hidden = false; $('sound').focus();
    });
  }
  $('sound').onclick = function () { $('sound').hidden = true; video.muted = false; video.play(); };

  function onOffer(msg) {
    reset('Connecting…');
    session = msg.session;
    var me = pc = new RTCPeerConnection();
    me.ontrack = function (e) {
      if (video.srcObject !== e.streams[0]) { video.srcObject = e.streams[0]; play(); }
    };
    me.onicecandidate = function (e) { if (e.candidate && me === pc) post({ type: 'candidate', candidate: e.candidate }); };
    me.oniceconnectionstatechange = function () {
      if (me !== pc) return;
      var s = me.iceConnectionState;
      if (s === 'connected' || s === 'completed') $('panel').hidden = true;
      if (s === 'failed') reset('Connection lost. Share again from your computer.');
    };
    me.setRemoteDescription({ type: 'offer', sdp: msg.sdp })
      .then(function () { return me.createAnswer(); })
      .then(function (a) { return me.setLocalDescription(a); })
      .then(function () {
        if (me !== pc) return;
        post({ type: 'answer', sdp: me.localDescription.sdp });
        pending.splice(0).forEach(add);
      })
      .catch(function (err) { if (me === pc) reset('Could not start: ' + err.message); });
  }
  function add(c) { pc.addIceCandidate(c).catch(function (e) { console.log('candidate', e.message); }); }

  $('begin').onclick = function () {
    if (!window.RTCPeerConnection || !window.EventSource) {
      return say('This TV\'s browser is too old to receive the stream. Try the browser on a streaming stick or game console.');
    }
    $('begin').hidden = true;
    var root = document.documentElement, full = root.requestFullscreen || root.webkitRequestFullscreen;
    if (full) { try { var f = full.call(root); if (f && f.catch) f.catch(function () {}); } catch (e) {} }
    var events = new EventSource('/events?role=tv&id=' + id);
    events.onmessage = function (e) {
      var msg = JSON.parse(e.data);
      if (msg.type === 'hello') { $('code').textContent = msg.code; $('waiting').hidden = false; if (!pc) say(''); }
      else if (msg.type === 'offer') onOffer(msg);
      else if (msg.session !== session) return;
      else if (msg.type === 'candidate') { if (pc && pc.localDescription && pc.localDescription.type) add(msg.candidate); else pending.push(msg.candidate); }
      else if (msg.type === 'bye') reset('Sharing ended.');
    };
    events.onerror = function () { if (!pc) say('Trying to reach your computer…'); };
  };
})();
