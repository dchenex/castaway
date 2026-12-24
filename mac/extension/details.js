const api = globalThis.browser ?? chrome, text = document.getElementById('text'), copy = document.getElementById('copy');
(async () => {
  const [tab] = await api.tabs.query({ active: true, currentWindow: true });
  const page = await api.tabs.sendMessage(tab.id, { type: 'details' }, { frameId: 0 }).catch(() => null);
  text.value = `Castaway add-on ${api.runtime.getManifest().version}\n${page ?? 'This tab is not Google Photos, or it needs reloading.'}\n${await api.runtime.sendMessage({ type: 'details' })}`;
})();
copy.onclick = async () => { await navigator.clipboard.writeText(text.value); copy.textContent = 'Copied'; };
