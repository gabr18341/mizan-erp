import { realpathSync } from "node:fs";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { defineConfig } from "vitest/config";

// next-intl's own dependency: found from next-intl, as next.config.ts does
const fromNextIntl = createRequire(realpathSync(fileURLToPath(new URL("./node_modules/next-intl/package.json", import.meta.url))));

export default defineConfig({
  resolve: {
    alias: {
      "@": fileURLToPath(new URL("./src", import.meta.url)),
      "use-intl/format-message/format-only": fromNextIntl.resolve("use-intl/format-message/format-only"),
      // Next resolves this marker package itself; stub it for unit tests.
      "client-only": fileURLToPath(new URL("./src/lib/__tests__/server-only-stub.ts", import.meta.url)),
      "server-only": fileURLToPath(new URL("./src/lib/__tests__/server-only-stub.ts", import.meta.url)),
    },
  },
  test: {
    environment: "node",
    include: ["src/**/*.test.ts", "src/**/*.test.tsx", "scripts/**/*.test.ts"],
  },
});
