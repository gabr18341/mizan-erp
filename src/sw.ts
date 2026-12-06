// The service worker of the point of sale (TRD 04 §1). It controls /pos/ only and keeps the till working without the network:
// the build's scripts, styles and fonts are precached; the till's page is network-first and kept per path (any ?company= query is
// ignored), so a reload offline gets the last copy. Nothing else is cached: no API answer, no other page (the data lives in IndexedDB).
import { CacheFirst, ExpirationPlugin, NetworkFirst, Serwist } from "serwist";
import type { PrecacheEntry, SerwistGlobalConfig } from "serwist";

declare global {
  interface WorkerGlobalScope extends SerwistGlobalConfig {
    __SW_MANIFEST: (PrecacheEntry | string)[] | undefined;
  }
}

declare const self: ServiceWorkerGlobalScope;

const serwist = new Serwist({
  precacheEntries: (self.__SW_MANIFEST ?? []).filter((e) => {
    const url = typeof e === "string" ? e : e.url;
    return url.startsWith("/_next/static/");
  }),
  skipWaiting: true,
  clientsClaim: true,
  navigationPreload: false,
  runtimeCaching: [
    {
      matcher: ({ request, url, sameOrigin }) => sameOrigin && request.mode === "navigate" && url.pathname.startsWith("/pos/"),
      handler: new NetworkFirst({
        cacheName: "mizan-pos-pages",
        networkTimeoutSeconds: 4,
        matchOptions: { ignoreSearch: true },
        plugins: [{ cacheKeyWillBeUsed: async ({ request }) => new URL(request.url).pathname }],
      }),
    },
    {
      matcher: ({ url, sameOrigin }) => sameOrigin && url.pathname.startsWith("/_next/static/"),
      handler: new CacheFirst({ cacheName: "mizan-pos-static", plugins: [new ExpirationPlugin({ maxEntries: 400, maxAgeSeconds: 30 * 86_400 })] }),
    },
  ],
});

serwist.addEventListeners();
