import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

// Square edges are the product rule. These tests keep the rule at the token level and in the auth screens, and keep the short
// list of shapes that stay round (their roundness is the meaning) from growing unseen.

const read = (f: string) => readFileSync(`src/styles/${f}`, "utf8").replace(/\/\*[\s\S]*?\*\//g, "");

/** Innermost rule blocks: [selector, body]. An @media wrapper is skipped because only the inner rule's text precedes its "{". */
function rules(css: string): Array<[string, string]> {
  const out: Array<[string, string]> = [];
  for (const m of css.matchAll(/([^{}]+)\{([^{}]*)\}/g)) out.push([m[1].trim(), m[2]]);
  return out;
}

/** The border-radius values of a declaration block (shorthand and longhands). */
function radii(body: string): string[] {
  return [...body.matchAll(/border(?:-[a-z]+)*-radius\s*:\s*([^;]+)/g)].map((m) => m[1].trim());
}

const isZero = (v: string) => /^(0(px)?|var\(--radius-(none|sm|md|lg)\))$/.test(v);

describe("radius tokens", () => {
  it("--radius-none/sm/md/lg are all zero; only --radius-pill is round", () => {
    const tokens = read("tokens.css");
    const defs = Object.fromEntries([...tokens.matchAll(/--radius-([a-z]+)\s*:\s*([^;]+);/g)].map((m) => [m[1], m[2].trim()]));
    expect(Object.keys(defs).sort()).toEqual(["lg", "md", "none", "pill", "sm"]);
    for (const k of ["none", "sm", "md", "lg"]) expect(defs[k], `--radius-${k}`).toMatch(/^0(px)?$/);
  });
});

describe("border-radius in the app's styles", () => {
  // selector -> why it stays round. Anything else must be square.
  const ROUND = new Map([
    [".mz-switch__track", "a switch track"],
    [".mz-switch__track::after", "the switch knob"],
    [".mz-pos__dot", "a status dot"],
    [".mz-spinner", "a spinner"],
    [".mz-badge::before", "a status dot"],
    [".mz-conn__dot", "the connection status dot"],
  ]);
  const all = ["components.css", "app.css"].flatMap((f) => rules(read(f)));

  it("only the listed shapes are round", () => {
    const round = all.filter(([, body]) => radii(body).some((v) => !isZero(v))).map(([sel]) => sel);
    expect(round.sort()).toEqual([...ROUND.keys()].sort());
  });

  it("the auth screens have no rounded corner at all (frame, brand panel, form, password toggle)", () => {
    const auth = all.filter(([sel]) => /\.mz-auth|\.mz-password/.test(sel));
    expect(auth.length).toBeGreaterThan(10);
    for (const [sel, body] of auth) for (const v of radii(body)) expect(isZero(v), `${sel}: ${v}`).toBe(true);
  });
});
