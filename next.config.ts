import type { NextConfig } from "next";
import createNextIntlPlugin from "next-intl/plugin";
import { ATTACHMENT_BODY_LIMIT_BYTES } from "./src/features/sales/attachment";
import { designPreviewBuildWarning } from "./src/lib/design-preview";
import { securityHeaders } from "./src/lib/security-headers";

const designWarning = designPreviewBuildWarning(process.env);
if (designWarning) console.warn(designWarning);

// Messages are compiled at build time, so no page ships the ICU parser (9 KB of every first load). The plugin then points
// `use-intl/format-message` at the parser-less formatter; ours stands in front of it (src/i18n/format-message.ts says why).
const FORMAT = "use-intl/format-message";
// If a new next-intl breaks this, the way back is one line at the end of this file; the pages get 9 KB heavier, and CI's
// step «Messages are compiled» (bundle-size) goes with it:
//   export default createNextIntlPlugin("./src/i18n/request.ts")(nextConfig);
function withMessages(config: NextConfig): NextConfig {
  const out = createNextIntlPlugin({
    requestConfig: "./src/i18n/request.ts",
    experimental: { messages: { path: "./src/i18n", locales: ["ar", "en"], format: "json", precompile: true } },
  })(config);
  const alias = out.turbopack?.resolveAlias;
  const formatOnly = alias?.[FORMAT];
  if (!formatOnly) throw new Error("next-intl no longer replaces use-intl/format-message: check next.config.ts and src/i18n/format-message.ts");
  return { ...out, turbopack: { ...out.turbopack, resolveAlias: { ...alias, [FORMAT]: "./src/i18n/format-message.ts", [`${FORMAT}/format-only`]: formatOnly } } };
}

const nextConfig: NextConfig = {
  cacheComponents: true,
  partialPrefetching: true,
  // the Bankak receipt image goes through a Server Action: 4 MB file + envelope (Vercel caps a function body at 4.5 MB)
  experimental: { serverActions: { bodySizeLimit: ATTACHMENT_BODY_LIMIT_BYTES } },
  headers: async () => securityHeaders(),
  turbopack: {
    rules: {
      "*.css": {
        loaders: ["@tailwindcss/turbopack"],
        as: "*.css",
      },
    },
  },
};

// The POS service worker is not a route: scripts/build-sw.mjs writes public/serwist/sw.js after `next build`.
export default withMessages(nextConfig);
