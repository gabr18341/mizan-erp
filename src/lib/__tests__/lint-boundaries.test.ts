import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { ESLint } from "eslint";
import { describe, expect, it } from "vitest";

const root = fileURLToPath(new URL("../../../", import.meta.url));
const fixture = (name: string) =>
  readFileSync(`${root}lint-fixtures/boundaries/${name}.txt`, "utf8");

// Fixtures are plain text (not scanned by `pnpm lint`, not type-checked) linted under a virtual path.
async function lint(name: string, filePath: string) {
  const eslint = new ESLint({ cwd: root });
  const [result] = await eslint.lintText(fixture(name), { filePath: `${root}${filePath}` });
  return result.messages.filter((m) => m.severity === 2);
}

// ESLint start-up under load can take far longer than the default 5 s on the first test
describe("ESLint layer boundaries (TRD 08 section 3)", { timeout: 30_000 }, () => {
  it("fails a page importing a feature repository", async () => {
    const errors = await lint("page-imports-repository.tsx", "src/app/fixture/page.tsx");
    expect(errors.some((e) => e.ruleId === "boundaries/dependencies")).toBe(true);
  });

  it("fails a page importing supabase-js", async () => {
    const errors = await lint("page-imports-supabase.tsx", "src/app/fixture/page.tsx");
    expect(errors.some((e) => e.ruleId === "no-restricted-imports")).toBe(true);
  });

  it("fails an action importing a repository", async () => {
    const errors = await lint("actions-import-repository.ts", "src/features/platform/actions.ts");
    expect(errors.some((e) => e.ruleId === "boundaries/dependencies")).toBe(true);
  });

  it("fails a shared component importing a service", async () => {
    const errors = await lint("component-imports-service.tsx", "src/components/Fixture.tsx");
    expect(errors.some((e) => e.ruleId === "boundaries/dependencies")).toBe(true);
  });

  it("allows a Server Component page importing a service (TRD 08 section 1 exception)", async () => {
    const errors = await lint("page-imports-service.tsx", "src/app/fixture/page.tsx");
    expect(errors).toEqual([]);
  });

  it("fails a component importing the browser Supabase client directly (it goes through lib/auth)", async () => {
    const errors = await lint("component-imports-browser-client.tsx", "src/features/platform/components/Fixture.tsx");
    expect(errors.some((e) => e.ruleId === "boundaries/dependencies")).toBe(true);
  });

  it("fails a component importing supabase-js", async () => {
    const errors = await lint("component-imports-supabase-js.tsx", "src/features/platform/components/Fixture.tsx");
    expect(errors.some((e) => e.ruleId === "no-restricted-imports")).toBe(true);
  });

  it("allows a component importing the browser auth module", async () => {
    const errors = await lint("component-imports-browser-auth.tsx", "src/features/platform/components/Fixture.tsx");
    expect(errors).toEqual([]);
  });
});
