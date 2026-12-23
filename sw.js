// Shows SiteUnion alerts, even when the app is closed.
// It also keeps a copy of the app's own files (never anyone's data), so the app opens fast on poor signal.
// An alert can carry a link: "shift:<id>" opens that shift, "plan:<id>" opens that agency's plan.
const LINK = /^(shift|plan):[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

self.addEventListener('push', event => {
  let alert = {};
  try { alert = event.data.json(); } catch {}
  event.waitUntil(self.registration.showNotification(alert.title || 'SiteUnion', {
    body: alert.body || '',
    icon: 'icon-192.png?v=4',
    data: { link: LINK.test(alert.link || '') ? alert.link : null }
  }));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  const link = event.notification.data && event.notification.data.link;
  event.waitUntil((async () => {
    const open = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    const app = open.find(client => client.url.includes('app.html'));
    if (app) {
      if (link) app.postMessage({ type: 'open', link });
      return app.focus();
    }
    // Always mark it as opened from a notification, so the opening animation is skipped
    return self.clients.openWindow('app.html?open=' + encodeURIComponent(link || 'alert'));
  })());
});

// ---- A copy of the app on the phone ----
// Pages: ask the internet first, but if it takes more than 3 seconds, show the copy. Every good answer updates the copy.
// Everything else of ours (scripts, pictures): show the copy straight away and update it in the background.
// Never stored: version.txt, anything from Supabase or other websites, and anything that isn't a plain GET.
const CACHE = 'siteunion-app-v1';
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', event => event.waitUntil(self.clients.claim()));

async function keep(request, response) {
  if (response && response.ok && response.type === 'basic') {
    const cache = await caches.open(CACHE);
    await cache.put(request, response.clone());
  }
  return response;
}
self.addEventListener('fetch', event => {
  const request = event.request;
  if (request.method !== 'GET') return;
  const url = new URL(request.url);
  if (url.origin !== self.location.origin || url.pathname.endsWith('/version.txt') || url.pathname.endsWith('/sw.js')) return;
  if (request.mode === 'navigate') {
    // The address can carry sign-in links, so pages are stored by their path only
    const key = new Request(url.origin + url.pathname);
    event.respondWith((async () => {
      const network = fetch(request).then(r => keep(key, r));
      const late = new Promise(resolve => setTimeout(resolve, 3000));
      try {
        const first = await Promise.race([network, late]);
        if (first) return first;
        const copy = await caches.match(key);
        return copy || await network;
      } catch {
        const copy = await caches.match(key);
        if (copy) return copy;
        throw new Error('offline');
      }
    })());
    return;
  }
  event.respondWith((async () => {
    const copy = await caches.match(request);
    const network = fetch(request).then(r => keep(request, r)).catch(() => null);
    if (copy) { event.waitUntil(network); return copy; }
    const fresh = await network;
    return fresh || Response.error();
  })());
});
