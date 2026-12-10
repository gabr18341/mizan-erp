import { createSerwistRoute } from "@serwist/turbopack";

// The POS service worker (src/sw.ts), built by Serwist and served at /serwist/sw.js.
export const { dynamic, dynamicParams, revalidate, generateStaticParams, GET } = createSerwistRoute({
  swSrc: "src/sw.ts",
  useNativeEsbuild: true,
  additionalPrecacheEntries: [],
});
