import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

// P2-19: Turbopack ships a copy of Node's Buffer (7 KB gzipped) with every page whose code names it. src/lib is shared with the browser, so nothing in it does; what is
// of the server alone (`import "server-only"`) may.
describe("Node's Buffer stays out of the pages", () => {
  it("no shared module of src/lib names it", () => {
    const root = join(process.cwd(), "src/lib");
    const files = (readdirSync(root, { recursive: true }) as string[]).filter((f) => /\.tsx?$/.test(f) && !f.includes("__tests__"));
    expect(files.length).toBeGreaterThan(50);
    expect(files.filter((f) => { const s = readFileSync(join(root, f), "utf8"); return !/^import "server-only"/m.test(s) && /\bBuffer\s*[.(]/.test(s); })).toEqual([]);
  });
});
