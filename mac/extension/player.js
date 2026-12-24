// Runs inside the YouTube player that Google Photos shows its videos in, and tells watch.js how far the video is.
if (/photos\.google\.com|picasaweb/.test(decodeURIComponent(location.search) + document.referrer)) setInterval(() => {
  const v = document.querySelector('video');
  if (v) parent.postMessage({ castaway: { ready: v.readyState > 0, going: !v.paused && !v.ended, time: v.currentTime, rate: v.playbackRate, muted: v.muted,
    silent: v.muted || !v.volume, loop: v.loop, length: v.duration, src: v.currentSrc } }, 'https://photos.google.com');
}, 100);
