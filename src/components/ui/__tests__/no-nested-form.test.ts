import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

// final fix wave (e2e purchases.spec «أضف واختره»): a dialog with a <form> of its own rendered inside another <Form> is a nested <form>.
// In Chrome the dialog's submit was lost (the dialog closed, nothing was chosen) and React warns «<form> cannot contain a nested <form>».
// Every component whose file renders <Form> or <FormDialog> must sit outside any <Form> … </Form> of another file's JSX.
const root = path.join(__dirname, "..", "..", "..");
const files = (dir: string): string[] =>
  fs.readdirSync(dir, { withFileTypes: true }).flatMap((d) => {
    const p = path.join(dir, d.name);
    if (d.isDirectory()) return d.name === "__tests__" || d.name === "design" ? [] : files(p);
    return p.endsWith(".tsx") ? [p] : [];
  });
const all = files(root).map((f) => ({ f, src: fs.readFileSync(f, "utf8") }));

// components that render a form: FormDialog and every exported component of a file that renders <Form or <FormDialog
const formMakers = new Set<string>(["FormDialog", "Form"]);
// (each exported component's own text: from its `export` to the next top-level `export`, so ConfirmDialog beside FormDialog is not one)
for (const { src } of all) {
  if (!/<Form(Dialog)?\b/.test(src)) continue;
  const starts = [...src.matchAll(/^export (?:function|const) ([A-Z]\w*)/gm)];
  starts.forEach((m, i) => {
    const body = src.slice(m.index, i + 1 < starts.length ? starts[i + 1].index : src.length);
    if (/<Form(Dialog)?\b/.test(body)) formMakers.add(m[1]);
  });
}
// lazily imported under another name: const X = lazy…(() => import("./Y").then((m) => m.Y))
for (const { src } of all) {
  for (const m of src.matchAll(/const ([A-Z]\w*) = lazy\w*\(\(\) => import\([^)]*\)\.then\(\(m\) => m\.([A-Z]\w*)\)\)/g)) if (formMakers.has(m[2])) formMakers.add(m[1]);
}

describe("no <form> inside another <Form>", () => {
  it("no form-rendering component appears between <Form …> and its </Form>", () => {
    const found: string[] = [];
    for (const { f, src } of all) {
      for (const m of src.matchAll(/<Form\b[^>]*>/g)) {
        const end = src.indexOf("</Form>", m.index);
        if (end < 0) continue;
        const body = src.slice(m.index + m[0].length, end);
        for (const t of body.matchAll(/<([A-Z]\w*)\b/g)) if (formMakers.has(t[1])) found.push(`${path.relative(root, f)}: <${t[1]}>`);
      }
    }
    expect(found).toEqual([]);
  });
});
