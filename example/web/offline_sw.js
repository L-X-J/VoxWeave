const scope = new URL(self.registration.scope);
const cacheName = `offline-asr-example-v1:${scope.pathname}`;

self.addEventListener("install", (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(cacheName);
    await cache.addAll([
      new URL(".", scope).href,
      new URL("flutter_bootstrap.js", scope).href,
      new URL("favicon.png", scope).href,
    ]);
    await self.skipWaiting();
  })());
});

self.addEventListener("activate", (event) => {
  event.waitUntil(self.clients.claim());
});

function isAppResource(url) {
  if (url.origin !== scope.origin || !url.pathname.startsWith(scope.pathname)) return false;
  const relative = url.pathname.slice(scope.pathname.length);
  return relative === "" ||
    ["assets/", "canvaskit/", "icons/"].some((prefix) => relative.startsWith(prefix)) ||
    /^(index\.html|flutter_bootstrap\.js|flutter\.js|main\.dart\.(js|mjs|wasm)|manifest\.json|version\.json|favicon\.png)$/.test(relative);
}

self.addEventListener("fetch", (event) => {
  const request = event.request;
  if (request.method !== "GET" || !isAppResource(new URL(request.url))) return;

  event.respondWith((async () => {
    const cache = await caches.open(cacheName);
    try {
      const response = await fetch(request);
      if (response.ok && response.type === "basic" && !response.redirected) {
        // Write the model cache while the worker reads the response. Waiting
        // here would buffer a second full copy of the enhanced model.
        event.waitUntil(cache.put(request, response.clone()).catch((error) => {
          console.warn("Could not cache an offline app resource.", error);
        }));
      }
      return response;
    } catch (error) {
      const cached = await cache.match(request);
      if (cached) return cached;
      throw error;
    }
  })());
});
