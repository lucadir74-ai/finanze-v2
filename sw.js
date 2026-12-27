// Service worker: fa aprire l'app anche senza connessione.
// - pagina: prima la rete (così gli aggiornamenti arrivano subito), se manca o è lenta la copia salvata
// - altri file dell'app: copia salvata subito, aggiornata in sottofondo
// - Supabase e ogni altro sito: mai toccati, i dati li gestisce index.html
// Se cambi l'elenco SHELL, cambia anche il numero di versione.
const CACHE = 'finanze-app-v1';
const SHELL = ['./', 'manifest.webmanifest', 'icon.svg', 'icon-180.png', 'icon-192.png', 'icon-512.png',
  'fonts/fonts.css', 'fonts/figtree-latin-3c512d8e.woff2', 'fonts/figtree-latin-ext-467cc915.woff2',
  'vendor/htm-preact-3.1.1.js', 'vendor/supabase-2.121.0.js'];
const NAV_TIMEOUT = 3000;

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL.map(u => new Request(u, { cache: 'reload' })))).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k.startsWith('finanze-app-') && k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});

const good = r => r && r.ok && !r.redirected && r.type === 'basic';
async function save(key, res) { if (good(res)) { const copy = res.clone(); await (await caches.open(CACHE)).put(key, copy); } }

self.addEventListener('fetch', e => {
  const req = e.request, url = new URL(req.url);
  if (req.method !== 'GET' || url.origin !== location.origin) return;
  const root = new URL('./', self.registration.scope);

  if (req.mode === 'navigate') {
    if (url.pathname !== root.pathname && url.pathname !== root.pathname + 'index.html') return;
    const net = fetch(req);
    // salvata sempre sotto './': i link di conferma e recupero password hanno parametri che non vanno conservati
    e.waitUntil(net.then(r => save(root.href, r.clone())).catch(() => {}));
    e.respondWith((async () => {
      const cached = await caches.match(root.href, { ignoreVary: true });
      if (!cached) return net;
      const slow = new Promise(ok => setTimeout(ok, NAV_TIMEOUT));
      const res = await Promise.race([net.catch(() => null), slow]);
      return res && res.status < 500 ? res : cached;
    })());
    return;
  }

  const net = fetch(req);
  e.waitUntil(net.then(r => save(req, r.clone())).catch(() => {}));
  e.respondWith(caches.match(req, { ignoreVary: true }).then(hit => hit || net));
});
