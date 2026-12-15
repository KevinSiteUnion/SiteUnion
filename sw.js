// Shows SiteUnion alerts, even when the app is closed. It doesn't store any pages.
self.addEventListener('push', event => {
  let alert = {};
  try { alert = event.data.json(); } catch {}
  event.waitUntil(self.registration.showNotification(alert.title || 'SiteUnion', {
    body: alert.body || '',
    icon: 'icon-192.png?v=4'
  }));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil((async () => {
    const open = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    const app = open.find(client => client.url.includes('app.html'));
    if (app) return app.focus();
    return self.clients.openWindow('app.html');
  })());
});
