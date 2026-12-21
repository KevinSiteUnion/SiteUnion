// Shows SiteUnion alerts, even when the app is closed. It doesn't store any pages.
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
