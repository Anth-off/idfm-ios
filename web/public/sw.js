// Service worker de Mon Réseau IDF : l'app s'ouvre même sans réseau (dernière version chargée), et les
// alertes du guidage s'affichent écran verrouillé. Les données (API) ne sont jamais mises en cache ici.
const CACHE = 'mon-reseau-idf-v2';
// La page de l'app sous son vrai nom (« / » répond en JSON aux outils qui ne demandent pas de HTML).
const PAGE = '/index.html';
const SHELL = [PAGE, '/manifest.webmanifest', '/icons/icon-192.png', '/fonts/barlow-condensed-800.woff2'];

self.addEventListener('install', (event) => {
  event.waitUntil(caches.open(CACHE).then((cache) => cache.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  );
});

self.addEventListener('fetch', (event) => {
  const request = event.request;
  if (request.method !== 'GET') return;
  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return;
  if (/^\/(api|share|s|v1)\//.test(url.pathname) || url.pathname === '/health') return;

  // Pages de l'app : le réseau d'abord (toujours la dernière version), la copie si hors ligne.
  if (request.mode === 'navigate') {
    event.respondWith(
      fetch(request)
        .then((response) => {
          const copy = response.clone();
          if (response.ok && (response.headers.get('content-type') ?? '').includes('text/html')) {
            caches.open(CACHE).then((cache) => cache.put(PAGE, copy));
          }
          return response;
        })
        .catch(() => caches.match(PAGE)),
    );
    return;
  }

  // Scripts, styles, polices, icônes (noms versionnés) : la copie d'abord.
  if (url.pathname.startsWith('/assets/') || url.pathname.startsWith('/fonts/') || url.pathname.startsWith('/icons/')) {
    event.respondWith(
      caches.match(request).then((cached) => cached ?? fetch(request).then((response) => {
        if (response.ok) {
          const copy = response.clone();
          caches.open(CACHE).then((cache) => cache.put(request, copy));
        }
        return response;
      })),
    );
  }
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clients) => {
      const open = clients.find((c) => new URL(c.url).origin === self.location.origin);
      if (open) return open.focus();
      return self.clients.openWindow('/guidage');
    }),
  );
});
