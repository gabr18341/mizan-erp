import { beforeEach, expect, it, vi } from "vitest";
import { ErrorAlert } from "@/components/ui/Alert";
import { forget, snapshot, visible } from "@/components/ui/notify-store";
import { driveForm } from "@/lib/__tests__/form-driver";

const act = vi.hoisted(() => ({ status: vi.fn(), refresh: vi.fn() }));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string) => k, { has: () => true, raw: (k: string) => k }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh: act.refresh, push() {} }) }));
vi.mock("@/features/sales/quote-actions", () => ({ setQuoteStatusAction: act.status, convertQuoteAction: vi.fn(), extendQuoteAction: vi.fn() }));
vi.mock("@/features/sales/actions", () => ({}));

import { QuoteShare } from "../components/QuoteActions";

beforeEach(() => { forget(); act.status.mockReset(); act.refresh.mockReset(); });

it.each([
  ["marked", async () => ({ ok: true, data: null, warnings: [] }), ["markedSent"], null],
  ["refused", async () => ({ ok: false, code: "DOCUMENT_NOT_DRAFT" }), [], /^markSentFailed ./],
  ["lost", async () => { throw new Error("offline"); }, [], /^markSentFailed$/],
] as const)("a draft quote sent on WhatsApp and then %s: said, and the page is read again", async (_what, answer, notes, error) => {
  act.status.mockImplementation(answer);
  const f = driveForm(<QuoteShare status="draft" canChange companyId="c" docId="q" phone="0912345678" vars={{ customer_name: "منى", number: "QT-1", total: "5" }} />);
  (f.elements().find((e) => "onSent" in e.props)!.props.onSent as () => void)();
  await new Promise((r) => setTimeout(r, 5));
  expect(visible(snapshot()).map((n) => n.text)).toEqual(notes);
  const said = f.elements().find((e) => e.type === ErrorAlert)!.props.error;
  if (error) expect(said).toMatch(error); else expect(said).toBeNull();
  expect(act.refresh).toHaveBeenCalledTimes(1);
});
