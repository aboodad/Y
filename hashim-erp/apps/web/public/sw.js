/* عامل الخدمة: يجعل واجهة النظام تُفتح دون اتصال (نقطة البيع).
 * - التنقل: الشبكة أولاً ثم آخر index.html محفوظ.
 * - ملفات /assets (أسماؤها تتغير مع كل نشر): من الذاكرة أولاً ثم الشبكة وتُحفظ.
 * - طلبات Supabase وأي نطاق آخر لا تمر من هنا إطلاقاً (البيانات يديرها التطبيق في IndexedDB). */
const CACHE = 'hashim-shell-v1'

self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(['/', '/index.html', '/manifest.webmanifest']).catch(() => {})))
  self.skipWaiting()
})

self.addEventListener('activate', (e) => {
  e.waitUntil(caches.keys().then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k)))).then(() => self.clients.claim()))
})

self.addEventListener('fetch', (e) => {
  const req = e.request
  if (req.method !== 'GET') return
  const url = new URL(req.url)
  if (url.origin !== self.location.origin) return

  if (req.mode === 'navigate') {
    e.respondWith(
      fetch(req).then((res) => {
        const copy = res.clone()
        caches.open(CACHE).then((c) => c.put('/index.html', copy))
        return res
      }).catch(() => caches.match('/index.html').then((r) => r || caches.match('/')))
    )
    return
  }

  if (url.pathname.startsWith('/assets/') || /\.(woff2?|png|svg|ico|webmanifest)$/.test(url.pathname)) {
    e.respondWith(
      caches.match(req).then((hit) => hit || fetch(req).then((res) => {
        if (res.ok) { const copy = res.clone(); caches.open(CACHE).then((c) => c.put(req, copy)) }
        return res
      }))
    )
  }
})
