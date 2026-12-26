import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { forget, snapshot, visible } from "@/components/ui/notify-store";

vi.mock("react", async (real) => ({ ...(await real<object>()), useContext: () => null, useCallback: (f: unknown) => f, useMemo: (f: () => unknown) => f() }));
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), useTranslations: () => (k: string) => k }));
import { useNotify } from "../useNotify";

beforeEach(forget);
const shown = () => visible(snapshot()).map((n) => [n.doc?.label, n.list ?? n.text]);
const inv = (n: number) => ({ id: `i${n}`, label: `INV-${n}`, href: `/c/sales/invoices/i${n}` });

describe("an orange note says its document and is never lost unread (ruling 2)", () => {
  it("another document's warnings do not replace it; the same document's next answer to the same operation does", () => {
    // eslint-disable-next-line react-hooks/rules-of-hooks -- the hook's own hooks are stubbed above
    const notify = useNotify();
    notify.warnings(["a", "b"], inv(1), { op: "post" });
    notify.warnings(["c", "d"], inv(2), { op: "post" });
    notify.warnings(["e"], inv(1), { op: "cancel" });
    expect(shown()).toEqual([["INV-1", "e"], ["INV-2", ["c", "d"]], ["INV-1", ["a", "b"]]]);
    notify.warnings(["z"], inv(1), { op: "post" });
    expect(shown()).toEqual([["INV-1", "z"], ["INV-1", "e"], ["INV-2", ["c", "d"]]]);
  });
  it("«recorded before» of one record outlives a save of another, and ends with a save of its own", () => {
    // eslint-disable-next-line react-hooks/rules-of-hooks -- as above
    const notify = useNotify();
    notify.saved("saved", true, inv(1));
    notify.saved("saved", false, inv(2));
    expect(shown()).toEqual([[undefined, "saved"], ["INV-1", "recorded.before"]]);
    notify.saved("saved", false, inv(1));
    expect(shown()).toEqual([[undefined, "saved"]]);
  });
});

const sources = (dir: string): string[] => readdirSync(dir).flatMap((f) => {
  const p = join(dir, f);
  return statSync(p).isDirectory() ? (f === "__tests__" ? [] : sources(p)) : /\.tsx?$/.test(f) ? [p] : [];
});
const src = sources("src").map((f) => [f, readFileSync(f, "utf8")] as const);

it("a warning with no document says why: tsc asks every call for one, and these alone pass null", () => {
  // a share link, a page that did not refresh, and an answer about a member or a setting have no document
  const nulls = src.filter(([f]) => !f.startsWith("src/app/design/")).flatMap(([f, s]) => [...s.matchAll(/notify\.(warnings?|saved)\((?:[^()]|\([^()]*(?:\([^()]*\)[^()]*)*\))*,\s*null\b/g)].map(() => f));
  expect(nulls.sort()).toEqual(["src/features/sales/components/RevokeShareLink.tsx", "src/lib/hooks/useSettledRefresh.tsx"]);
});

it("every way out of the account forgets the notes: each caller of the sign-out, and the frame of the pages for who is not signed in", () => {
  const outs = src.filter(([f, s]) => /logout(Everywhere)?Action\b/.test(s) && !/actions\.ts$/.test(f)).map(([f]) => f);
  expect(outs.length).toBeGreaterThanOrEqual(4);
  const text = new Map(src);
  // SignOutDialog tells the shell, which forgets
  for (const f of outs) expect(text.get(f === "src/components/SignOutDialog.tsx" ? "src/components/AppShell.tsx" : f), f).toMatch(/\bforget(Notes)?\(\)/);
  expect(text.get("src/components/AuthFrame.tsx")).toContain("<ForgetNotes />");
});

it("every screen that changes something and reads the page again says what it did (ruling 4)", () => {
  const silent = src.filter(([f, s]) => f.startsWith("src/features/") && f.endsWith(".tsx") && /\brefresh\(\)/.test(s) && !/notify(\.|\[)/.test(s)).map(([f]) => f.replace("src/features/", ""));
  expect(silent.sort()).toEqual([
    // the auth pages and the till: their messages stay beside the button (the owner's rulings 5 and 6)
    "platform/components/LoginForm.tsx", "platform/components/PosEntry.tsx", "platform/components/SignupForm.tsx", "platform/components/TwoStep.tsx",
    "pos/components/PosApp.tsx", "pos/components/PosTill.tsx",
    // the form that opened them says it, with the record chosen in it
    "purchases/components/SupplierQuickAdd.tsx", "sales/components/CustomerQuickAdd.tsx",
  ]);
});
