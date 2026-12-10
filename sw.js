/* Fresh Fries LUXE v38.31 — safe PWA shell & generic Web Push receiver.
   NEVER cache Supabase responses, authenticated data, order screens or credentials.
   Web Push delivery requires a separately configured VAPID sender on the server. */
'use strict';
const SHELL_CACHE = 'ff-luxe-static-brand-v1.1-indexed-20261204';
const STATIC_ASSETS = [
  './offline.html', './manifest.webmanifest',
  './assets/ff-icon-192.png', './assets/ff-icon-512.png'
];
self.addEventListener('install', event => {
  event.waitUntil((async () => {
    const cache = await caches.open(SHELL_CACHE);
    await cache.addAll(STATIC_ASSETS);
    await self.skipWaiting();
  })());
});
self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys.filter(key => key.startsWith('ff-luxe-static-') && key !== SHELL_CACHE)
      .map(key => caches.delete(key)));
    await self.clients.claim();
  })());
});
self.addEventListener('fetch', event => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  // Application shell must remain network-only; never show stale order data offline.
  if (req.mode === 'navigate') {
    event.respondWith(fetch(req, { cache: 'no-store' }).catch(() => caches.match('./offline.html')));
    return;
  }
  if (STATIC_ASSETS.some(path => url.href === new URL(path, self.registration.scope).href)) {
    event.respondWith(caches.match(req).then(hit => hit || fetch(req)));
  }
});
self.addEventListener('push', event => {
  let payload={};
  try { payload=event.data?.json() || {}; } catch {
    payload={};
  }
  // Only non-sensitive metadata appears on the lock screen.
  const kinds=new Set(['new','assigned','driver_assigned','offer','ready','cancelled','late','message','employee_notice','addition']);
  const kind=kinds.has(payload.kind)?payload.kind:payload.type==='test'?'test':'general';
  // Never display sender-provided text (even for old clients or older server jobs).
  // Event category alone determines the public lock-screen wording.
  const title=kind==='message'?'✉️ رسالة داخلية جديدة':kind==='test'?'🔔 اختبار إشعارات فريش فرايز':'🍟 فريش فرايز — تنبيه جديد';
  const body=kind==='message'?'افتح نظام فريش فرايز للاطلاع على الرسالة.':kind==='test'?'تم الاتصال بخادم إشعارات المطعم بنجاح.':'افتح تطبيق فريش فرايز للاطلاع على التفاصيل.';
  // Keep the existing server-generated numeric job tags for deduplication.
  const tag=typeof payload.tag==='string'&&/^ff-luxe-push-[0-9]{1,20}$/.test(payload.tag)
    ?payload.tag:kind==='test'?'ff-luxe-test':'fresh-fries-luxe-alert';
  event.waitUntil((async()=>{
    await self.registration.showNotification(title,{
      body,
      icon:new URL('./assets/ff-icon-192.png',self.registration.scope).href,
      badge:new URL('./assets/ff-icon-192.png',self.registration.scope).href,
      tag,renotify:true,
      // Browser/OS chooses the audible alert. Custom audio cannot be played inside a SW.
      vibrate:kind==='cancelled'||kind==='late'?[220,110,220]:[140,70,140],
      requireInteraction:kind==='cancelled'||kind==='late',
      data:{path:new URL('./index.html',self.registration.scope).href,kind}
    });
    const clients=await self.clients.matchAll({type:'window',includeUncontrolled:true});
    for(const client of clients){
      client.postMessage({type:'FF_LUXE_PUSH_RECEIVED',kind});
    }
  })());
});
self.addEventListener('pushsubscriptionchange',event=>{
 event.waitUntil((async()=>{
  const clients=await self.clients.matchAll({type:'window',includeUncontrolled:true});
  for(const client of clients)client.postMessage({type:'FF_LUXE_PUSH_SUBSCRIPTION_CHANGED'});
 })());
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil((async () => {
    const windows = await self.clients.matchAll({type:'window',includeUncontrolled:true});
    const existing = windows.find(c => c.url.startsWith(self.registration.scope));
    if (existing) {
      // Background ringtone must stop when the user opens the notification,
      // without requiring a second "accept order" tap after returning to the app.
      if (existing.visibilityState !== 'visible' && !['message','test'].includes(event.notification.data?.kind)) {
        existing.postMessage({type:'FF_LUXE_NOTIFICATION_OPENED'});
      }
      return existing.focus();
    }
    const target=new URL('./index.html',self.registration.scope);
    if(!['message','test'].includes(event.notification.data?.kind))target.searchParams.set('ff_push_opened','1');
    return self.clients.openWindow(target.href);
  })());
});