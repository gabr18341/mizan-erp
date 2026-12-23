import fs from "node:fs";
import path from "node:path";
import type { ReactElement, ReactNode } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const seen = vi.hoisted(() => ({ buttons: [] as { label: string; click?: () => void; disabled?: boolean }[], share: vi.fn(), slip: vi.fn(), logo: vi.fn(), printed: [] as string[] }));
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("./paper-intl")).intl }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh() {} }), useSearchParams: () => new URLSearchParams("branch=b1"), usePathname: () => "/" }));
vi.mock("@/components/ui/Button", () => ({ Button: (p: { children: ReactNode; onClick?: () => void; disabled?: boolean }) => { seen.buttons.push({ label: String(p.children), click: p.onClick, disabled: p.disabled }); return null; } }));
vi.mock("@/features/sales/actions", () => ({ shareTokenAction: seen.share }));
vi.mock("@/features/hr/actions", () => ({ payslipTokenAction: seen.slip }));
vi.mock("@/features/purchases/actions", () => ({ closeOrderAction: vi.fn(), saveOrderAction: seen.share }));
vi.mock("@/features/platform/actions", () => ({ companyLogoAction: seen.logo }));
vi.mock("@/pos/print/print-frame", () => ({ printHtml: async (html: string) => { seen.printed.push(html); } }));

import "./paper"; // the Arabic catalog behind useTranslations
import { ZPrint, zLogo } from "@/features/pos-shifts/components/ZPrint";
import { PayslipShare } from "@/features/hr/components/PayslipShare";
import { OrderActions } from "@/features/purchases/components/OrderActions";
import { ShareActions } from "@/features/sales/components/ShareActions";

// Owner, 2026-12-23: every document printed from inside the app carries the company's logo; the link sent to a customer does not. So no print
// button opens /share: it opens the document's own print page and never asks for a link.
const C = "33333333-3333-4333-8333-333333333333";
const render = (el: ReactElement) => { seen.buttons = []; renderToStaticMarkup(el); return seen.buttons; };
const share = { companyId: C, docId: "d1", phone: null, vars: { customer_name: "أ", number: "1", total: "2" } };
const SCREENS: [string, ReactElement, string, string][] = [
  ["invoice", <ShareActions key="1" {...share} docType="sales_invoice" />, "اطبع A4", `/${C}/print/sales_invoice/d1?branch=b1`],
  ["quote", <ShareActions key="2" {...share} docType="sales_quote" onSent={() => { throw new Error("a print marked the quote as sent"); }} />, "اطبع A4", `/${C}/print/sales_quote/d1?branch=b1`],
  ["return", <ShareActions key="3" {...share} docType="sales_return" />, "اطبع A4", `/${C}/print/sales_return/d1?branch=b1`],
  ["receipt", <ShareActions key="4" {...share} docType="customer_receipt" />, "اطبع A4", `/${C}/print/customer_receipt/d1?branch=b1`],
  ["order", <OrderActions key="5" companyId={C} orderId="d1" number="PO-1" status="draft" supplierName="م" phone="0912345678" phoneHref={null} canWrite />, "صفحة المورد للطباعة", `/${C}/print/purchase_order/d1?branch=b1`],
  ["payslip", <PayslipShare key="6" companyId={C} runId="r1" lineId="d1" name="س" month="2026-12" phone="0912345678" phoneHref="/x" />, "اطبع", `/${C}/print/payslip/d1?run=r1&branch=b1`],
];

const opened: { href: string }[] = [];
beforeEach(() => {
  opened.length = 0; seen.printed = [];
  for (const f of [seen.share, seen.slip, seen.logo]) f.mockReset();
  vi.stubGlobal("window", { location: { origin: "https://app.test" }, open: () => { const w = { closed: false, opener: {}, location: { href: "" }, close() {} }; opened.push(w.location); return w; } });
  vi.stubGlobal("document", { documentElement: { lang: "ar" } });
});

describe("a print button opens the document's page inside the app", () => {
  it.each(SCREENS)("%s: in the same task as the tap, and no link is asked for", (_n, el, label, url) => {
    const found = render(el).filter((b) => b.label === label);
    expect(found).toHaveLength(1);
    expect(found[0].disabled).toBeFalsy();
    found[0].click!();
    expect(opened.map((w) => w.href)).toEqual([`https://app.test${url}`]);
    expect(seen.share).not.toHaveBeenCalled();
    expect(seen.slip).not.toHaveBeenCalled();
  });
});

describe("the source", () => {
  const files = (fs.readdirSync("src", { recursive: true }) as string[]).filter((f) => /\.tsx?$/.test(f) && !f.includes("__tests__")).map((f) => f.split(path.sep).join("/"));
  const code = (f: string) => fs.readFileSync(`src/${f}`, "utf8").replace(/\/\*[\s\S]*?\*\/|^\s*\/\/.*$/gm, "");
  it("builds a share link only where something is sent (or the till's QR), and a print button there is PrintInApp", () => {
    const builders = files.filter((f) => /\/share\/\$\{/.test(code(f))).sort();
    expect(builders).toEqual(["features/hr/components/PayslipShare.tsx", "features/pos/components/PosTill.tsx", "features/purchases/components/OrderActions.tsx",
      "features/sales/components/RemindButton.tsx", "features/sales/components/ShareActions.tsx", "features/sales/components/StatementSend.tsx"]);
    for (const f of builders.filter((x) => !x.includes("PosTill"))) {
      for (const tag of code(f).match(/<Button\b[\s\S]*?<\/Button>/g) ?? []) expect(tag, f).not.toMatch(/print|supplierPage/);
    }
  });
  it("the share page never hands a logo to the paper", () => {
    expect(code("app/share/[token]/page.tsx")).not.toMatch(/logo|letterhead/i);
  });
});

describe("the Z of a shift, printed from the office", () => {
  const PATH = `${C}/logo/11111111-1111-4111-8111-111111111111.png`;
  const PNG = "iVBORw0KGgo=";
  const press = async (logoPath: string | null) => {
    for (const b of render(<ZPrint companyId={C} logoPath={logoPath} title="تقرير" subtitle="س" rows={[{ term: "نقد", value: "5" }]} />)) b.click!();
    await vi.waitFor(() => expect(seen.printed).toHaveLength(2));
    return seen.printed;
  };
  it("carries the company's logo on both papers", async () => {
    seen.logo.mockResolvedValue({ ok: true, data: { type: "text/html", base64: PNG }, warnings: [] });
    for (const html of await press(PATH)) expect(html).toContain(`<img class="logo" src="data:image/png;base64,${PNG}"`);
    expect(seen.logo).toHaveBeenCalledWith(C, PATH);
  });
  it("prints without one when none was uploaded, or it is refused, or is not an image", async () => {
    for (const html of await press(null)) expect(html).not.toContain("<img");
    expect(seen.logo).not.toHaveBeenCalled();
    for (const answer of [{ ok: false, code: "NOT_FOUND" }, { ok: true, data: { type: "image/png", base64: btoa("<svg onload=x>") }, warnings: [] }]) {
      seen.printed = []; seen.logo.mockResolvedValue(answer);
      for (const html of await press(PATH)) expect(html).not.toContain("<img");
    }
  });
  it("a logo that never answers does not hold the print", async () => {
    seen.logo.mockReturnValue(new Promise(() => {}));
    expect(await zLogo(C, PATH, 20)).toBeNull();
  });
});
