import { defineConfig, globalIgnores } from "eslint/config";
import nextVitals from "eslint-config-next/core-web-vitals";
import nextTs from "eslint-config-next/typescript";
import boundaries from "eslint-plugin-boundaries";
import jsxA11y from "eslint-plugin-jsx-a11y";

const eslintConfig = defineConfig([
  ...nextVitals,
  ...nextTs,
  // eslint-config-next already registers the jsx-a11y plugin; add the recommended rules.
  { rules: { ...jsxA11y.flatConfigs.recommended.rules } },
  // Layer boundaries (TRD 08 §3): Presentation -> Actions -> Service -> Repository.
  {
    files: ["src/**/*.{ts,tsx}"],
    plugins: { boundaries },
    settings: {
      "boundaries/ignore": ["**/__tests__/**", "**/*.test.{ts,tsx}"],
      "boundaries/elements": [
        // Layer elements, one file each. `mode: "file"` is deprecated in v7 (prints a notice) but is the only
        // way to classify single files such as actions.ts without turning them into folder elements.
        { type: "actions", pattern: ["src/features/*/actions.ts", "src/app/api/**/route.ts", "src/app/auth/**/route.ts"], mode: "file" },
        { type: "service", pattern: "src/features/*/service.ts", mode: "file" },
        { type: "repository", pattern: "src/features/*/repository.ts", mode: "file" },
        { type: "schemas", pattern: "src/features/*/schemas.ts", mode: "file" },
        { type: "component", pattern: ["src/components/**", "src/features/*/components/**", "src/lib/hooks/**"], mode: "file" },
        { type: "page", pattern: ["src/app/**", "src/proxy.ts"], mode: "file" },
        { type: "supabase", pattern: "src/lib/supabase/**", mode: "file" },
        // Browser-side Supabase Auth calls (client-only). The one place a component reaches Supabase, through the hook-like
        // module, never through a repository.
        { type: "browser-auth", pattern: "src/lib/auth/**", mode: "file" },
        { type: "shared", pattern: ["src/lib/actions/**", "src/lib/money/**", "src/lib/inventory/**", "src/types/**"], mode: "file" },
      ],
    },
    rules: {
      "boundaries/dependencies": [
        "error",
        {
          default: "disallow",
          policies: [
            // Server Components (pages) may call Service for initial reads; components may not.
            { from: { element: { type: "page" } }, allow: { to: { element: { types: ["page", "actions", "schemas", "component", "shared", "service"] } } } },
            { from: { element: { type: "component" } }, allow: { to: { element: { types: ["component", "actions", "schemas", "shared", "browser-auth"] } } } },
            { from: { element: { type: "actions" } }, allow: { to: { element: { types: ["service", "schemas", "shared"] } } } },
            { from: { element: { type: "service" } }, allow: { to: { element: { types: ["repository", "schemas", "shared"] } } } },
            { from: { element: { type: "repository" } }, allow: { to: { element: { types: ["supabase", "shared"] } } } },
            { from: { element: { type: "schemas" } }, allow: { to: { element: { types: ["shared"] } } } },
            { from: { element: { type: "browser-auth" } }, allow: { to: { element: { types: ["browser-auth", "supabase", "shared"] } } } },
            { from: { element: { type: "supabase" } }, allow: { to: { element: { types: ["shared"] } } } },
            { from: { element: { type: "shared" } }, allow: { to: { element: { types: ["shared"] } } } },
          ],
        },
      ],
    },
  },
  // Only the repository layer (and the request proxy) may import Supabase clients.
  {
    files: ["src/**/*.{ts,tsx}"],
    ignores: ["src/lib/supabase/**", "src/features/*/repository.ts", "src/proxy.ts", "**/__tests__/**"],
    rules: {
      "no-restricted-imports": [
        "error",
        {
          patterns: [
            { group: ["@supabase/*"], message: "Only the Repository layer (lib/supabase, features/*/repository.ts) may import Supabase (TRD 08)." },
          ],
        },
      ],
    },
  },
  // Override default ignores of eslint-config-next.
  globalIgnores([
    // Default ignores of eslint-config-next:
    ".next/**",
    "out/**",
    "build/**",
    "next-env.d.ts",
    // The marketing site is a separate Next.js project with its own checks (marketing/landing).
    "marketing/**",
  ]),
]);

export default eslintConfig;
