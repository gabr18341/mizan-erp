// The /design previews render fabricated data. They exist for the E2E server and local review only.
// Guard: if MIZAN_DESIGN_PREVIEW is set while this is a Vercel production deployment, they stay off (404) and the
// build log says so. Pure on purpose, so a unit test can cover it without a server.

type Env = Record<string, string | undefined>;

/** True when the variable carries a value at all (including "0"): a production deploy must not carry it. */
export function designPreviewVarSet(env: Env): boolean {
  return (env.MIZAN_DESIGN_PREVIEW ?? "") !== "";
}

/** The guard trips: the variable is set on a production deployment. */
export function designPreviewBlocked(env: Env): boolean {
  return env.VERCEL_ENV === "production" && designPreviewVarSet(env);
}

/** Previews are served only when explicitly "1" and the guard has not tripped. */
export function designPreviewEnabled(env: Env): boolean {
  return env.MIZAN_DESIGN_PREVIEW === "1" && !designPreviewBlocked(env);
}

/** Warning line for the build log, or null when there is nothing to warn about. */
export function designPreviewBuildWarning(env: Env): string | null {
  return designPreviewBlocked(env)
    ? "[mizan] WARNING: MIZAN_DESIGN_PREVIEW is set on a production deployment. /design routes return 404 regardless. Remove the variable from the Vercel production environment."
    : null;
}
