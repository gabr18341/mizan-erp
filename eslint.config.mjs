import { defineConfig, globalIgnores } from "eslint/config";
import nextVitals from "eslint-config-next/core-web-vitals";
import nextTs from "eslint-config-next/typescript";
import boundaries from "eslint-plugin-boundaries";
import jsxA11y from "eslint-plugin-jsx-a11y";
import { readFileSync } from "node:fs";
import { messages } from "./scripts/eslint/messages.mjs";

// Files that predate the shared-component rule (see the rule below). Only ever remove lines from this file.
const RAW = "button|input|select|textarea|table|thead|tbody|tfoot|tr|th|td|dialog|form|label|fieldset|legend|style";
const legacyUiFiles = JSON.parse(readFileSync(new URL("./eslint-legacy-ui-files.json", import.meta.url), "utf8")).map((f) => f.replace(/[[\]]/g, "\\$&"));

// Files whose messages stay in place by the owner's ruling (T014-2): the auth pages, the till, the shell
// (it mounts the notification centre and draws the subscription's state) and the page of an unexpected error. Only ever remove lines.
const inlineMessageFiles = JSON.parse(readFileSync(new URL("./eslint-inline-message-files.json", import.meta.url), "utf8")).map((f) => f.replace(/[[\]]/g, "\\$&"));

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
        { type: "shared", pattern: ["src/lib/actions/**", "src/lib/money/**", "src/lib/inventory/**", "src/lib/branch/**", "src/lib/pos/**", "src/lib/print/**", "src/types/**"], mode: "file" },
        // The offline POS on the device (IndexedDB, the outbox, the sync loop). Browser code: no server or Supabase imports;
        // the sync transport is injected by the page.
        { type: "pos-client", pattern: "src/pos/**", mode: "file" },
      ],
    },
    rules: {
      "boundaries/dependencies": [
        "error",
        {
          default: "disallow",
          policies: [
            // Server Components (pages) may call Service for initial reads; components may not.
            { from: { element: { type: "page" } }, allow: { to: { element: { types: ["page", "actions", "schemas", "component", "shared", "service", "pos-client"] } } } },
            { from: { element: { type: "component" } }, allow: { to: { element: { types: ["component", "actions", "schemas", "shared", "browser-auth", "pos-client"] } } } },
            { from: { element: { type: "actions" } }, allow: { to: { element: { types: ["service", "schemas", "shared", "pos-client"] } } } },
            { from: { element: { type: "service" } }, allow: { to: { element: { types: ["repository", "schemas", "shared", "pos-client"] } } } },
            { from: { element: { type: "pos-client" } }, allow: { to: { element: { types: ["pos-client", "shared"] } } } },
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
  // Standing rule (owner, 2026-12-03; docs/trd/05-frontend.md): screens are composed from the shared components in
  // src/components/ui. Every .tsx file under src except the shared library may not use raw form/table/dialog elements,
  // className / style (also spread in), role="dialog", a raw <style>, dangerouslySetInnerHTML, or createElement of a raw
  // element; only src/components/ui may. Existing screens are on the legacy allowlist, which can only shrink
  // (src/components/ui/__tests__/ui-rule.test.ts pins it). Migrating them is a dedicated final step.
  {
    files: ["src/**/*.tsx"],
    ignores: [...legacyUiFiles, "src/components/ui/**"],
    rules: {
      "no-restricted-syntax": [
        "error",
        {
          selector: `JSXOpeningElement[name.name=/^(${RAW})$/]`,
          message: "Use the shared components in src/components/ui instead of raw form, table, dialog and style elements.",
        },
        {
          selector: `JSXOpeningElement[name.type='JSXMemberExpression'][name.property.name=/^(${RAW})$/]`,
          message: "Use the shared components in src/components/ui instead of raw elements (also through motion.* and similar wrappers).",
        },
        {
          selector: `CallExpression[callee.name='createElement'][arguments.0.value=/^(${RAW})$/], CallExpression[callee.property.name='createElement'][arguments.0.value=/^(${RAW})$/]`,
          message: "Use the shared components in src/components/ui instead of createElement of a raw element.",
        },
        {
          selector: "JSXAttribute[name.name=/^(className|style)$/]",
          message: "No className or style in feature and page code: variants come from the props of the shared components in src/components/ui.",
        },
        {
          selector: "JSXSpreadAttribute ObjectExpression > Property[key.name=/^(className|style)$/], JSXSpreadAttribute ObjectExpression > Property[key.value=/^(className|style)$/]",
          message: "No className or style (also spread in): use the props of the shared components in src/components/ui.",
        },
        {
          selector: "JSXAttribute[name.name='role'][value.value=/^(dialog|alertdialog)$/]",
          message: "Use Dialog, FormDialog or ConfirmDialog from src/components/ui instead of role=\"dialog\".",
        },
        {
          selector: "JSXAttribute[name.name='role'] > JSXExpressionContainer > :matches(Literal, TemplateLiteral)[value=/^(dialog|alertdialog)$/], JSXAttribute[name.name='role'] > JSXExpressionContainer > TemplateLiteral[quasis.0.value.cooked=/^(dialog|alertdialog)$/]",
          message: "Use Dialog, FormDialog or ConfirmDialog from src/components/ui instead of role={\"dialog\"}.",
        },
        {
          selector: "ImportSpecifier[imported.name='createElement'], CallExpression[callee.name=/^_?jsxs?$/][arguments.0.value=/^(" + RAW + ")$/]",
          message: "No createElement import (also aliased) and no jsx() of a raw element in feature code: use the shared components in src/components/ui.",
        },
        {
          selector: "JSXAttribute[name.name='dangerouslySetInnerHTML']",
          message: "No dangerouslySetInnerHTML outside src/components/ui.",
        },
      ],
    },
  },
  // The owner's table of messages (T014-2): the notification centre says what an operation did or refused.
  {
    files: ["src/**/*.tsx"],
    ignores: [...inlineMessageFiles, "src/components/ui/**", "src/lib/hooks/useNotify.tsx", "src/app/design/**", "**/__tests__/**"],
    plugins: { mizan: { rules: { messages } } },
    rules: { "mizan/messages": "error" },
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
    // The POS service worker, generated (minified) by scripts/build-sw.mjs after next build.
    "public/serwist/**",
  ]),
]);

export default eslintConfig;
