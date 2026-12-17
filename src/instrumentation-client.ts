// Runs before hydration, before any client module builds a schema (Next instrumentation-client).
//
// zod v4 probes `new Function("")` the first time a z.object() is built, to decide whether it may JIT its parsers. Under the app's
// Content-Security-Policy (no 'unsafe-eval' in production, src/lib/security-headers.ts) the probe throws, zod catches it, but the browser
// still fires a `securitypolicyviolation` for it (e2e/csp.spec.ts, /login, CI on f8be6e9; zod's own note in v4/core/util.js
// allowsEval). `jitless` skips the probe and the JIT: zod reads its config from this global (v4/core/core.js), so nothing is imported here
// and no byte is added to the bundles.
type ZodGlobal = { __zod_globalConfig?: { jitless?: boolean } };
const g = globalThis as ZodGlobal;
(g.__zod_globalConfig ??= {}).jitless = true;
export {};
