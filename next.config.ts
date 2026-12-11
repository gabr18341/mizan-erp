import type { NextConfig } from "next";
import { withSerwist } from "@serwist/turbopack";
import createNextIntlPlugin from "next-intl/plugin";
import { ATTACHMENT_BODY_LIMIT_BYTES } from "./src/features/sales/attachment";
import { designPreviewBuildWarning } from "./src/lib/design-preview";
import { securityHeaders } from "./src/lib/security-headers";

const designWarning = designPreviewBuildWarning(process.env);
if (designWarning) console.warn(designWarning);

const withNextIntl = createNextIntlPlugin("./src/i18n/request.ts");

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

export default withSerwist(withNextIntl(nextConfig));
