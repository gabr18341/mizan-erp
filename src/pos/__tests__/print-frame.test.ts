import { describe, expect, it } from "vitest";
import { pageRules, printCss, printHtml } from "../print/print-frame";
import { receipt80 } from "../print/receipt80";
import { zA4Html, zHtml } from "../print/z";

// The print helper's bookkeeping on a small fake DOM (vitest runs in node). What the browser draws is proved in Chromium by
// e2e/pos-print.spec.ts (the same PDF and pixels as the document printed on its own, and only the document in print media).

type Listener = () => void;
class Events {
  listeners = new Map<string, Set<Listener>>();
  addEventListener(type: string, fn: Listener) { (this.listeners.get(type) ?? this.listeners.set(type, new Set()).get(type)!).add(fn); }
  removeEventListener(type: string, fn: Listener) { this.listeners.get(type)?.delete(fn); }
  dispatch(type: string) { for (const fn of [...(this.listeners.get(type) ?? [])]) fn(); }
  count() { return [...this.listeners.values()].reduce((n, s) => n + s.size, 0); }
}

class El {
  id = "";
  textContent = "";
  attrs: Record<string, string> = {};
  parent: El | null = null;
  children: El[] = [];
  shadowRoot: { append: (n: unknown) => void; querySelectorAll: (s: string) => unknown[] } | null = null;
  shadowMode: string | null = null;
  focused = 0;
  constructor(public tag: string, public owner: FakeDoc) {}
  setAttribute(k: string, v: string) { this.attrs[k] = v; }
  getAttribute(k: string) { return this.attrs[k] ?? null; }
  appendChild(c: El) { c.parent = this; this.children.push(c); return c; }
  remove() { if (this.parent) this.parent.children = this.parent.children.filter((c) => c !== this); this.parent = null; }
  get isConnected(): boolean { return this === this.owner.body || this === this.owner.head || (!!this.parent && this.parent.isConnected); }
  attachShadow(init: { mode: string }) {
    const imgs: unknown[] = [];
    const root = { append: (n: unknown) => imgs.push(...((n as { imgs?: unknown[] }).imgs ?? [])), querySelectorAll: () => imgs };
    this.shadowMode = init.mode;
    this.shadowRoot = init.mode === "open" ? root : null; // as in a browser: a closed root is not reachable from its host
    return root;
  }
  focus() { this.focused++; this.owner.activeElement = this; }
}

class FakeDoc extends Events {
  title = "ميزان";
  head: El;
  body: El;
  activeElement: El | null = null;
  defaultView: FakeWin;
  constructor(win: FakeWin) { super(); this.defaultView = win; this.head = new El("head", this); this.body = new El("body", this); this.activeElement = this.body; }
  createElement(tag: string) { return new El(tag, this); }
  importNode(n: unknown) { return n; }
}

class FakeWin extends Events {
  printed = 0;
  print: (() => void) | undefined = () => { this.printed++; };
  DOMParser = class {
    parseFromString(html: string) {
      const dir = /<html[^>]*dir="(\w+)"/.exec(html)?.[1] ?? null;
      const styles = [...html.matchAll(/<style>([\s\S]*?)<\/style>/g)].map((m) => ({ textContent: m[1] }));
      const imgs = [...html.matchAll(/<img /g)].map(() => ({ decode: () => Promise.resolve() }));
      return {
        title: /<title>([^<]*)<\/title>/.exec(html)?.[1] ?? "",
        documentElement: { getAttribute: (k: string) => (k === "dir" ? dir : null), imgs },
        querySelectorAll: () => styles,
      };
    }
  };
}

function setup() {
  const win = new FakeWin();
  const doc = new FakeDoc(win);
  const scan = doc.createElement("input");
  doc.body.appendChild(scan);
  scan.focus();
  return { win, doc, scan, D: doc as unknown as Document };
}

const Z = zHtml("تقرير الإقفال (Z)", [{ term: "الإجمالي", value: "1,000.00" }], "ar");
const installed = (doc: FakeDoc) => ({ host: doc.body.children.filter((c) => c.tag === "mizan-print").length, style: doc.head.children.length });

describe("printHtml (print-frame.ts)", () => {
  it("puts the document in a shadow root on <body>, its @page in <head>, the title while it waits; afterprint during print() restores all", async () => {
    const { win, doc, scan, D } = setup();
    let during: unknown = null;
    win.print = () => {
      win.printed++;
      during = { ...installed(doc), title: doc.title, css: doc.head.children[0]?.textContent, mode: doc.body.children.find((c) => c.tag === "mizan-print")?.shadowMode };
      win.dispatch("afterprint"); // a desktop dialog: blocks, then afterprint
    };
    await printHtml(Z, D);
    expect(win.printed).toBe(1);
    // a closed root: tools that walk open shadow roots (Playwright's locators) find no second <body> and no receipt text in the page
    expect(during).toMatchObject({ host: 1, style: 1, title: "تقرير الإقفال (Z)", mode: "closed" });
    expect((during as { css: string }).css).toContain("@page { size: 80mm 297mm; margin: 0; }");
    expect(installed(doc)).toEqual({ host: 0, style: 0 });
    expect(doc.title).toBe("ميزان");
    expect(win.count() + doc.count()).toBe(0); // no listener left
    expect(doc.activeElement).toBe(scan);
  });

  it("without afterprint (a phone's sheet opens after print() returns) it resolves, keeps the root until the next touch or key", async () => {
    const { win, doc, scan, D } = setup();
    await printHtml(receipt80Doc(), D);
    expect(win.printed).toBe(1);
    expect(installed(doc)).toEqual({ host: 1, style: 1 });
    win.dispatch("afterprint"); // a late afterprint (Safari after a pagination pass, the sheet maybe still open) does not remove it
    expect(installed(doc)).toEqual({ host: 1, style: 1 });
    doc.dispatch("pointerdown");
    expect(installed(doc)).toEqual({ host: 0, style: 0 });
    expect(doc.title).toBe("ميزان");
    expect(win.count() + doc.count()).toBe(0);
    expect(doc.activeElement).toBe(scan);
  });

  it("a key, leaving the page or the next print also restore it; one document at a time", async () => {
    const { win, doc, D } = setup();
    await printHtml(Z, D);
    doc.dispatch("keydown");
    expect(installed(doc)).toEqual({ host: 0, style: 0 });
    await printHtml(Z, D);
    win.dispatch("pagehide");
    expect(installed(doc)).toEqual({ host: 0, style: 0 });
    await printHtml(Z, D);
    await printHtml(zA4Html("Z", "s", [], "en"), D);
    expect(installed(doc)).toEqual({ host: 1, style: 1 });
    expect(doc.head.children[0].textContent).toContain("@page { size: A4; margin: 18mm; }");
    expect(doc.head.children[0].textContent).toContain("direction: ltr !important");
    doc.dispatch("keydown");
    expect(installed(doc)).toEqual({ host: 0, style: 0 });
    expect(win.count() + doc.count()).toBe(0);
  });

  it("never throws: no print(), a print() that throws, a parser that fails all resolve and leave the page as it was", async () => {
    for (const breakIt of [
      (w: FakeWin) => { w.print = undefined; },
      (w: FakeWin) => { w.print = () => { throw new Error("blocked"); }; },
      (w: FakeWin) => { w.DOMParser = class { parseFromString(): never { throw new Error("no parser"); } }; },
    ]) {
      const { win, doc, D } = setup();
      breakIt(win);
      await expect(printHtml(Z, D)).resolves.toBeUndefined();
      expect(installed(doc)).toEqual({ host: 0, style: 0 });
      expect(doc.title).toBe("ميزان");
      expect(win.count() + doc.count()).toBe(0);
    }
    await expect(printHtml(Z, { defaultView: null } as unknown as Document)).resolves.toBeUndefined();
  });

  it("puts the focus back on the field it was on when the dialog took it", async () => {
    const { win, doc, scan, D } = setup();
    win.print = () => { doc.activeElement = doc.body; };
    await printHtml(Z, D);
    expect(doc.activeElement).toBe(scan);
    expect(scan.focused).toBe(2);
  });

  it("the print rules: hidden on screen, alone in print, the document's @page rules copied verbatim", () => {
    expect(pageRules("@page { size: 58mm 297mm; margin: 0; }\n* { box-sizing: border-box; }")).toEqual(["@page { size: 58mm 297mm; margin: 0; }"]);
    expect(pageRules("body { margin: 0 }")).toEqual([]);
    const css = printCss("rtl", ["@page { size: A4; margin: 18mm; }"]);
    expect(css).toContain("@media not print { #mizan-print-root { display: none !important; } }");
    expect(css).toContain("body > :not(#mizan-print-root) { display: none !important; }");
    expect(css).toContain("#mizan-print-root { all: initial !important; display: block !important; }");
    expect(css.trim().endsWith("@page { size: A4; margin: 18mm; }")).toBe(true);
  });
});

function receipt80Doc() {
  return receipt80({
    invoice: {
      client_uuid: "u", number: "T1-000001", shift_client_uuid: "s", cashier_member_id: "m", client_created_at: "2026-12-11T09:00:00Z", customer_id: null,
      currency: "SDG", lines: [], discount: "0", totals: { subtotal: "0", discount_total: "0", tax_total: "0", total: "0" }, payments: [], change_due: "0",
      type: "invoice", share_token: "t",
    },
    company: "c", branch: { name: "b", address: null, phone: null }, cashier: "x", customer: null, names: {}, shareUrl: null, printedAt: "now",
    labels: { invoice: "", date: "", cashier: "", customer: "", qty: "", price: "", total: "", subtotal: "", discount: "", tax: "", change: "", scan: "", thanks: "", currency: "",
      methods: { cash: "", bank: "", credit: "", cash_usd: "" } },
    lang: "ar",
  });
}
