// What was distributed is read by a counted call (120 a minute for a person): refused or failed, the page stands and says so, and never «none» (T013 PR 4a).
import { NextIntlClientProvider, createTranslator } from "next-intl";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";

const rpc = vi.hoisted(() => vi.fn());
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: vi.fn() }), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (namespace: string) => createTranslator({ locale: "ar", messages: ar, namespace: namespace as never }) }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ rpc }) }));
vi.mock("../actions", () => ({}));
const { purchasesService } = await import("../service");
const { DistributionsSection } = await import("../components/Distributions");
const { DistributedNote } = await import("../components/DistributedNote");
const t = ar.purchases.distributions;
const html = (x: React.ReactNode) => renderToStaticMarkup(<NextIntlClientProvider locale="ar" messages={ar} timeZone="UTC">{x}</NextIntlClientProvider>);

describe("the distributions that could not be read", () => {
  it("are not «none»: the service says it does not know", async () => {
    vi.spyOn(console, "error").mockImplementation(() => {});
    rpc.mockResolvedValue({ data: null, error: { code: "PT429", message: "RATE_LIMITED" } });
    expect(await purchasesService.distributions("c", "i")).toBeNull();
    expect(await purchasesService.entryDistributions("c", "e")).toBe("unread");
    rpc.mockResolvedValue({ data: { rows: [] }, error: null });
    expect(await purchasesService.distributions("c", "i")).toEqual([]);
  });
  it("the page says so, keeps the button, and the expense's page says so", async () => {
    const at = { companyId: "c", branch: null, invoiceId: "i", userId: "u", isImport: false, opens: { journals: true, bills: true, vouchers: true }, branchId: "b", may: { pay: true, rate: true } };
    const text = html(await DistributionsSection({ ...at, rows: null, canAct: true }));
    expect(text).toContain(t.unread);
    expect(text).toContain(t.expense);
    expect(text).not.toContain(t.noneYet);
    expect(html(await DistributionsSection({ ...at, rows: null, canAct: false }))).not.toContain(t.expense);
    expect(html(await DistributionsSection({ ...at, rows: [], canAct: true }))).toContain(t.noneYet);
    expect(html(await DistributedNote({ companyId: "c", branch: null, of: "unread" }))).toContain(t.unread);
  });
});
