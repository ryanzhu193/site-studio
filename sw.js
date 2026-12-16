// Lets Site Studio open quickly and look like an app. It always tries the
// network first, so updates to the app arrive straight away, and only falls
// back to the saved copy when offline. It never touches GitHub or AI requests.
const CACHE = "site-studio-v2";
const SHELL = ["./", "index.html", "app.css?v=2", "app.js?v=2", "ai.js", "github.js", "prompt.js", "edits.js", "anthropic-sdk.js", "gemini-sdk.js", "manifest.webmanifest", "icon-192.png", "apple-touch-icon.png"];

self.addEventListener("install", (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener("activate", (e) => {
  e.waitUntil(caches.keys().then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k)))).then(() => self.clients.claim()));
});

self.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET" || url.origin !== self.location.origin) return;
  e.respondWith(
    fetch(e.request)
      .then((res) => {
        if (res.ok) caches.open(CACHE).then((c) => c.put(e.request, res.clone()));
        return res;
      })
      .catch(() => caches.match(e.request).then((r) => r || caches.match("index.html")))
  );
});
