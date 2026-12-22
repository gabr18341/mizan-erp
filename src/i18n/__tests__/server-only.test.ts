import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import ar from "../ar.json";
import { SERVER_ONLY, withoutPaths } from "../server-only";

const SRC = fileURLToPath(new URL("../../", import.meta.url));
const files = readdirSync(SRC, { recursive: true, encoding: "utf8" }).filter((f) => /\.tsx?$/.test(f) && !f.includes("__tests__"));
const text = new Map(files.map((f) => [join(SRC, f), readFileSync(join(SRC, f), "utf8")]));
const starts = (f: string, directive: string) => new RegExp(`^(\\s|//.*\\n|/\\*[^]*?\\*/)*["']${directive}["']`).test(text.get(f)!);

/** The files a file loads: imports and re-exports that are not types only, and import(). */
function loads(f: string): string[] {
  const found = [...text.get(f)!.matchAll(/^(?:import|export)\s+(?!type\b)[^;"']*?from\s+["']([^"']+)["']|^import\s+["']([^"']+)["']|\bimport\(\s*["']([^"']+)["']\s*\)/gm)].map((m) => m[1] ?? m[2] ?? m[3]);
  return found.flatMap((spec) => {
    const base = spec.startsWith("@/") ? join(SRC, spec.slice(2)) : spec.startsWith(".") ? join(dirname(f), spec) : null;
    const hit = base && [`${base}.ts`, `${base}.tsx`, join(base, "index.ts"), join(base, "index.tsx"), base].find((x) => text.has(x));
    return hit ? [hit] : [];
  });
}
/** Every file the browser may run: the "use client" ones and all they load, up to the server actions. */
const client = new Set<string>();
const visit = (f: string) => { if (client.has(f) || starts(f, "use server")) return; client.add(f); loads(f).forEach(visit); };
[...text.keys()].filter((f) => starts(f, "use client")).forEach(visit);

/** Does a client file ask for `path`: its namespace, one above it or under it; or, with a translator of everything, a key under it? */
function asks(f: string, path: string): boolean {
  const code = text.get(f)!.replace(/\/\*[^]*?\*\/|\/\/.*$/gm, "");
  for (const [, , ns] of code.matchAll(/useTranslations\(\s*(["'`])([^"'`]*)\1/g)) if (ns === path || path.startsWith(`${ns}.`) || ns.startsWith(`${path}.`)) return true;
  // a file with translators of its own namespaces says keys under them; labels as data (nav/sections.ts) are read by a translator of everything
  if (/useTranslations\(\s*["'`]/.test(code) && !/useTranslations\(\s*\)/.test(code)) return false;
  return new RegExp(`["'\`]${path.replaceAll(".", "\\.")}\\.[\\w$]`).test(code);
}

describe("the texts that stay on the server", () => {
  it("the client files are found, and what one asks for is seen", () => {
    expect(client.size).toBeGreaterThan(300);
    expect(existsSync(join(SRC, "components/AppShell.tsx")) && client.has(join(SRC, "components/AppShell.tsx"))).toBe(true);
    for (const known of ["sales", "purchases.hub", "shell", "errors", "hr.run"]) expect([...client].some((f) => asks(f, known)), known).toBe(true);
  });
  it.each(SERVER_ONLY)("%s: no client file asks for it, and it is in the catalogue", (path) => {
    expect([...client].filter((f) => asks(f, path)).map((f) => f.slice(SRC.length))).toEqual([]);
    expect(path.split(".").reduce<unknown>((o, k) => (o as Record<string, unknown>)?.[k], ar)).toBeTypeOf("object");
  });
  it("a translator is always made with a namespace written in place, or none", () => {
    for (const f of client) for (const [, given] of text.get(f)!.matchAll(/useTranslations\(([^)]*)\)/g)) expect(given.trim(), f).toMatch(/^(["'][\w.]+["'])?$/);
  });
  it("the page's catalogue is the rest, whole; the shared one is not changed", () => {
    const before = JSON.stringify(ar);
    const page = withoutPaths(ar, SERVER_ONLY) as typeof ar;
    expect(page).not.toHaveProperty("share");
    expect(page.sales).not.toHaveProperty("reports");
    expect(page.sales.share).toEqual(ar.sales.share);
    expect(page.errors).toBe(ar.errors);
    expect(JSON.stringify(ar)).toBe(before);
  });
});
