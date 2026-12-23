// Reads a photo, or a piece of a video, with your own Google sign-in. `range` is the first and last byte.
async function readPiece(src, range) {
  const stop = new AbortController();
  const r = await fetch(src, { credentials: 'include', signal: stop.signal, ...(range && { headers: { Range: `bytes=${range[0]}-${range[1]}` }, cache: 'no-store' }) });
  if (range ? r.status !== 206 : !r.ok) { stop.abort(); throw new Error(`Google answered ${r.status}`); }
  const size = Number(r.headers.get('content-range')?.split('/')[1]);
  return { blob: await r.blob(), type: r.headers.get('content-type') || '', size };
}
