import { readdirSync, readFileSync, realpathSync } from "node:fs";
import { createRequire } from "node:module";
import { fileURLToPath, pathToFileURL } from "node:url";
import { build } from "esbuild";
import { beforeAll, describe, expect, it, vi } from "vitest";
import ar from "../ar.json";
import en from "../en.json";
import formatMessage from "../format-message";

// Every other test formats with next-intl's own parser; the app formats messages the build compiled. These tests compile each message
// with the compiler the build uses and compare the two, so what the tests read is what the user reads.
type Format = (key: string, message: unknown, values: Record<string, unknown> | undefined, options: unknown) => unknown;
const SRC = fileURLToPath(new URL("../../", import.meta.url));
const nextIntl = createRequire(realpathSync(fileURLToPath(new URL("../../../node_modules/next-intl/package.json", import.meta.url))));
// the production files: the development ones refuse a text without its values, the live app prints it as it is written
const load = (name: string) => import(/* @vite-ignore */ pathToFileURL(nextIntl.resolve(name).replace("/development/", "/production/")).href);

let compile: (message: string) => unknown;
let parsed: Format;
let options: (locale: string) => unknown;
beforeAll(async () => {
  compile = (await load("icu-minify/compile")).default;
  parsed = (await load("use-intl/format-message")).default;
  const core = await load("use-intl/core");
  const cache = core._createCache();
  const formatters = core._createIntlFormatters(cache);
  options = (locale) => ({ cache, formatters, locale, timeZone: "Africa/Khartoum" });
});

const flat = (o: object, prefix = ""): [string, string][] =>
  Object.entries(o).flatMap(([k, v]) => (typeof v === "string" ? [[prefix + k, v] as [string, string]] : flat(v as object, `${prefix}${k}.`)));
/** The names a compiled message uses, with the branches of its selects and plurals. */
function namesOf(node: unknown, out = new Map<string, Set<string>>()): Map<string, Set<string>> {
  if (!Array.isArray(node)) return out;
  if (typeof node[0] === "string" && node.length === 1) out.set(node[0], out.get(node[0]) ?? new Set());
  else if (typeof node[0] === "string" && typeof node[1] === "number" && node[1] > 0) {
    const branches = out.get(node[0]) ?? new Set<string>();
    for (const [k, b] of Object.entries((node[2] ?? {}) as object)) { branches.add(k); namesOf(b, out); }
    out.set(node[0], branches);
  } else node.forEach((n) => namesOf(n, out));
  return out;
}
const NUMBERS = [0, 1, 2, 3, 7, 10, 11, 25, 99, 100, 101, 103, 1234, 1.5, -1];
const json = (v: unknown) => JSON.parse(JSON.stringify(v)) as unknown; // as the page receives it

describe.each([["ar", ar], ["en", en]] as const)("%s: a compiled message reads as the written one", (locale, messages) => {
  it("with values: every message, every branch, a range of counts", () => {
    let compared = 0;
    for (const [key, text] of flat(messages)) {
      const message = json(compile(text));
      const names = namesOf(message);
      const tags = Object.fromEntries([...text.matchAll(/<([a-z]+)>/gi)].map((m) => [m[1], (c: unknown) => `[${String(c)}]`]));
      const branches = [...new Set([...names.values()].flatMap((s) => [...s]))].filter((b) => !/^(=\d+|zero|one|two|few|many|other)$/.test(b));
      for (const n of NUMBERS) for (const branch of [...branches, "other"]) {
        const values: Record<string, unknown> = { ...tags };
        for (const [name, own] of names) values[name] = own.size === 0 ? `«${name}»` : [...own].some((b) => /^(=\d+|one|two|few|many)$/.test(b)) ? n : branch;
        const now = formatMessage(key, message, values, options(locale));
        expect(now, key).toEqual(parsed(key, text, values, options(locale)));
        compared++;
      }
    }
    expect(compared).toBeGreaterThan(50_000);
  });

  it("without values: the names stay in the text, as the WhatsApp texts need", () => {
    const template = messages.sales.share.reminderBalanceText;
    expect(template).toContain("{customer_name}");
    for (const [key, text] of flat(messages)) {
      const message = json(compile(text));
      if ([...namesOf(message).values()].some((b) => b.size) || /<[a-z]+>/i.test(text)) continue; // a choice needs its value
      expect(formatMessage(key, message, undefined, options(locale)), key).toEqual(parsed(key, text, undefined, options(locale)));
    }
  });
});

describe("a value that is not there", () => {
  it("left out: its name stays; empty: nothing is printed, never «undefined» or «null»", () => {
    const message = compile("{a} / {b} / {c}");
    expect(formatMessage("k", message, { b: null, c: undefined }, options("en"))).toBe("{a} /  / ");
    expect(formatMessage("k", message, { a: 0, b: "", c: "x" }, options("en"))).toBe("0 /  / x");
  });
});

describe("a count that is not there", () => {
  const messages = { m: { rows: "{n, plural, =0 {no rows} one {# row} other {# rows}} for {who}" } };
  it.each([["undefined", { n: undefined, who: "x" }], ["null", { n: null, who: "x" }], ["left out", { who: "x" }], ["no values at all", undefined]])("%s: a fault, never a figure", (_n, values) => {
    const go = () => formatMessage("m.rows", json(compile(messages.m.rows)), values, options("en"));
    expect(go).toThrow("No number for {n}");
  });
  it("what the user and the console get: the message's key, and an error that names the count", async () => {
    // use-intl's own translator, over our formatter, put together as the build does
    const production = (name: string) => nextIntl.resolve(name).replace("/development/", "/production/");
    const out = await build({
      stdin: { contents: `export { createTranslator } from ${JSON.stringify(production("use-intl/core"))};`, resolveDir: SRC }, bundle: true, write: false, format: "esm", platform: "node", logLevel: "silent",
      banner: { js: 'import { createRequire } from "node:module"; const require = createRequire("/");' },
      alias: { "use-intl/format-message/format-only": production("use-intl/format-message/format-only"), "use-intl/format-message": `${SRC}i18n/format-message.ts` },
    });
    const { createTranslator } = await import(/* @vite-ignore */ `data:text/javascript;base64,${Buffer.from(out.outputFiles[0].text).toString("base64")}`);
    const said = vi.spyOn(console, "error").mockImplementation(() => {});
    const t = createTranslator({ locale: "en", namespace: "m", messages: { m: { rows: json(compile(messages.m.rows)), text: json(compile("Hi {who}")) } } });
    expect([t("rows", { n: 3, who: "x" }), t("text")]).toEqual(["3 rows for x", "Hi {who}"]);
    expect(said).not.toHaveBeenCalled();
    expect([t("rows", { who: "x" }), t("rows", { n: undefined, who: "x" })]).toEqual(["m.rows", "m.rows"]);
    expect(said.mock.calls.map(([e]) => String(e))).toEqual([expect.stringContaining("No number for {n}"), expect.stringContaining("No number for {n}")]);
    said.mockRestore();
  });
  it("a count that is there still counts, zero and a number written as text too", () => {
    const say = (n: unknown) => formatMessage("m.rows", json(compile(messages.m.rows)), { n, who: "x" }, options("en"));
    expect([say(0), say("0"), say(1), say("2")]).toEqual(["no rows for x", "no rows for x", "1 row for x", "2 rows for x"]);
  });
});

it("a choice whose branch is empty prints nothing, not the message's key", () => {
  expect(formatMessage("k", json(compile("{n, plural, =0 {} other {# rows}}")), { n: 0 }, options("en"))).toBe("");
});

describe("t.raw", () => {
  it("no code asks for t.raw(): it does not exist for compiled messages (leave the values out instead)", () => {
    const files = readdirSync(SRC, { recursive: true, encoding: "utf8" }).filter((f) => /\.tsx?$/.test(f) && !f.includes("__tests__"));
    expect(files.length).toBeGreaterThan(300);
    expect(files.filter((f) => /\b(?!String\b)\w+\.raw\(/.test(readFileSync(SRC + f, "utf8")))).toEqual([]);
  });
});
