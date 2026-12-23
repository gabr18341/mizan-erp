# The POS service worker (/serwist/sw.js)

The point of sale opens offline through a service worker, `src/sw.ts`, registered by `PosApp.tsx` at `/serwist/sw.js` with
scope `/pos/`. It precaches every file of the build under `/_next/static/` except the charts, and keeps the till page network-first
(TRD 04 §1).

## The charts are not in the precache

The owner's dashboard draws its charts with Recharts, one script of about 132 KB gzipped. No till page uses it, so
`build-sw.mjs` leaves it out: each till would otherwise download it again with every release that changes it. Its name is a hash
that says nothing of what it holds and changes whenever its content does, so it is found by its content (`recharts-`, the prefix of the
library's class names) and passed as `globIgnores`.
The build fails when it finds no such script or more than one. None means the charts were removed or renamed their classes: then
remove or change `CHART_MARK`. Several means the library was split, or was pulled into a file that a page loads: look at which
files are named before changing the rule.

## What went wrong (11–13 Dec 2026)

`GET /serwist/sw.js` failed 11 times for 6 users with
`Cannot find module '/var/task/node_modules/next/dist/server/config.js'`. A new device, or a browser whose data was cleared,
could not install the worker, so the POS did not open offline. Devices that already had a worker kept their old one and did
not update.

The worker used to be a Route Handler, `src/app/serwist/[path]/route.ts` (`createSerwistRoute` of `@serwist/turbopack`).
That route bundles `src/sw.ts` with esbuild the first time it runs, after loading the Next config through
`next/dist/server/config.js`. It only works while `next build` prerenders it to a static file:

- With `cacheComponents: true`, Next 16 ignores the route's `dynamic = "force-static"` and `revalidate`. The Next docs say
  they are removed under Cache Components (Route Segment Config, version history, v16.0.0).
- So the route was prerendered only when its esbuild work finished inside the prerender. Otherwise Next marked it dynamic (ƒ).
  Whether it finished came down to timing, which explains why 4 of the last 5 production builds printed `ƒ /serwist/[path]`
  for the same code. The build log of the 12 Dec deployment (PR #37) shows `ƒ /serwist/[path]`.
- A dynamic route runs Serwist on Vercel at request time. The function has no `next/dist/server/config.js`, no `src/sw.ts`
  and no esbuild, so the request fails.

## The fix

The worker is now a static file, generated at build time:

- `pnpm build` runs `node scripts/build-sw.mjs --clean && next build && node scripts/build-sw.mjs`.
- `scripts/build-sw.mjs` runs after `next build`, because the precache manifest lists the files in `.next/static`. It calls
  the same `createSerwistRoute` of `@serwist/turbopack` with the same options the route had. It writes
  `public/serwist/sw.js` and `public/serwist/sw.js.map`. The manifest, the url-hashed entries (`revision: null`), the esbuild
  options (minified ESM, browserslist target, source map) and the runtime caching of `src/sw.ts` are all unchanged. On the
  same build its output is byte-identical to what the route used to prerender.
- The route is deleted, and `withSerwist` is no longer needed in `next.config.ts`. The registration URL `/serwist/sw.js` and
  the scope `/pos/` are unchanged.
- `next.config.ts` headers (`src/lib/security-headers.ts`) add `Service-Worker-Allowed: /` on `/serwist/*`, the same value the
  route sent. Without it the browser refuses the `/pos/` scope for a script under `/serwist/`.
- `public/serwist/` is generated, so it is in `.gitignore` and the ESLint ignores.

### How Vercel picks it up

Vercel builds with `vercel build`, which runs `pnpm run build` under the Next adapter. After the build command exits,
`@vercel/next` copies `public/**` into the build output's `static/` folder, skipping files the adapter already copied. A file
written to `public/` after `next build`, inside `pnpm build`, is therefore served as a static file.
`build-sw.mjs --clean` runs first so that no stale copy is present when the adapter copies `public/` during `next build`.
`next start` (CI's e2e) serves `public/` from disk.

### The guard

`build-sw.mjs` fails the build (exit 1) if any of these is true:

- `sw.js` is missing, empty, or still holds `self.__SW_MANIFEST` (the manifest was not injected).
- The manifest leaves out any precacheable file of `.next/static` other than the charts, or lists a file that is not there.
- The charts are in the manifest, or the build does not hold exactly one chart script.
- A precache URL is not a site-relative path.
- `sw.js` contains `localhost`, `file://`, the build machine's project path or `/vercel/...`.
- The source map has an absolute source path.
- An app route serves `/serwist/*`, as the old route did. This check reads `.next/app-path-routes-manifest.json`.

`pnpm check:sw` re-runs these checks without rebuilding. Unit tests: `scripts/__tests__/build-sw.test.mjs`. When a build has
run, these tests also check the real output.

## Verify after a deploy

1. Open https://app.mizan-erp-sd.com/serwist/sw.js. You should get status 200, `Content-Type: application/javascript`, a
   `Service-Worker-Allowed: /` header, and minified JavaScript that starts with `var …=[{url:"/_next/static/…`.
   For example: `curl -sI https://app.mizan-erp-sd.com/serwist/sw.js`
2. Look at the Vercel build log. It shows `✓ (serwist) public/serwist/sw.js: N precache entries` (N was 163 on 17 Dec 2026)
   and no longer lists a `/serwist/[path]` route.
3. In Chrome DevTools → Application → Service workers on `/pos/…`, the worker `/serwist/sw.js` is activated for scope `/pos/`.
   Cache storage holds `serwist-precache-v2-…` with N entries.
4. The runtime logs of the deployment show no `/serwist/sw.js` invocations. The file is static and no longer a function.
