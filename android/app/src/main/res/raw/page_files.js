// Runs before the page in the cashier app only. A WebView ignores <a download> on in-memory files,
// so the page's own report downloads are handed to the app, which opens Android's save screen.
(() => {
  if (window.top !== window) return;
  const blobs = new Map(), create = URL.createObjectURL, revoke = URL.revokeObjectURL;
  URL.createObjectURL = function (o) { const url = create.call(URL, o); if (o instanceof Blob) blobs.set(url, o); return url; };
  URL.revokeObjectURL = function (url) { blobs.delete(String(url)); return revoke.call(URL, url); };
  const save = a => {
    const blob = a.hasAttribute('download') && blobs.get(a.href), name = a.download;
    if (!blob || !window.FF360NativeFiles) return false;
    const reader = new FileReader();
    reader.onload = () => { const at = reader.result.indexOf(','); FF360NativeFiles.postMessage(JSON.stringify({ v: 1, name, data: at < 0 ? '' : reader.result.slice(at + 1) })); };
    reader.onerror = () => FF360NativeFiles.postMessage('');
    reader.readAsDataURL(blob);
    return true;
  };
  HTMLAnchorElement.prototype.click = function () { if (!save(this)) HTMLElement.prototype.click.call(this); };
  document.addEventListener('click', e => {
    const a = e.target instanceof Element && e.target.closest('a[download]');
    if (a && save(a)) e.preventDefault();
  }, true);
})();
