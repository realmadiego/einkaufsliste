// Startet die App auch ohne Empfang und zeigt Mitteilungen an
const CACHE = 'einkauf-1', FILES = ['./', 'config.js', 'logo.svg', 'icon.png', 'jspdf.umd.min.js'];
addEventListener('install', e => { skipWaiting(); e.waitUntil(caches.open(CACHE).then(c => c.addAll(FILES.map(f => new Request(f, { cache: 'reload' }))))); });
addEventListener('activate', e => e.waitUntil(caches.keys().then(k => Promise.all(k.filter(n => n !== CACHE).map(n => caches.delete(n)))).then(() => clients.claim())));
addEventListener('fetch', e => {
  const r = e.request, u = new URL(r.url);
  if (r.method !== 'GET') return;
  const font = /^fonts\.(googleapis|gstatic)\.com$/.test(u.hostname);
  if (!font && u.origin !== location.origin) return;
  const key = font ? r.url : u.origin + u.pathname;
  // Seite immer beim Server prüfen, sonst bleibt sie bis zu 10 Minuten alt
  const net = fetch(r.mode === 'navigate' ? new Request(r.url, { cache: 'no-cache' }) : r).then(async x => { if (x.ok || x.type === 'opaque') { const y = x.clone(); await caches.open(CACHE).then(c => c.put(key, y)).catch(() => {}); } return x; });
  // Erst Netz, nach 3 Sekunden oder bei Fehler die gespeicherte Version. Schriften kommen direkt aus dem Speicher.
  e.waitUntil(net.catch(() => {}));
  e.respondWith((async () => {
    const old = await caches.match(key);
    if (font && old) return old;
    if (!old) return net;
    return Promise.race([net.then(x => x.ok ? x : old, () => old), new Promise(f => setTimeout(() => f(old), 3000))]);
  })());
});
// Schreibweise auch dann richtig, wenn auf dem Server noch der ältere Text liegt
const todo = s => s?.replace(/To-do-Liste/g, 'To-Do-Liste');
addEventListener('push', e => {
  let d = {}; try { d = e.data.json(); } catch {}
  e.waitUntil(registration.showNotification(todo(d.title) || 'DiLa', { body: todo(d.body) || 'Es gibt etwas Neues.', icon: 'icon.png', lang: 'de', data: { page: d.page } }));
});
addEventListener('notificationclick', e => {
  e.notification.close();
  const page = e.notification.data?.page || 'einkauf';
  e.waitUntil(clients.matchAll({ type: 'window', includeUncontrolled: true }).then(w => {
    if (!w[0]) return clients.openWindow('./#seite=' + page);
    w[0].postMessage({ page }); return w[0].focus();
  }));
});
