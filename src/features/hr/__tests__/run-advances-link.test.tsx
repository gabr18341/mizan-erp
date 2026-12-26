import { expect, it, vi } from "vitest";
import { driveForm } from "@/lib/__tests__/form-driver";
import { documentPlace } from "@/lib/branch/document-default";

const B = "bbbbbbbb-0000-4000-8000-000000000002";
const act = vi.hoisted(() => ({ approve: vi.fn() }));
vi.mock("../actions", () => ({ approveRunAction: act.approve, adjustLineAction: vi.fn(), cancelRunAction: vi.fn(), correctRunAction: vi.fn(), payRunAction: vi.fn(), recalculateRunAction: vi.fn() }));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string) => k, { has: () => true }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useSearchParams: () => new URLSearchParams({ branch: B }), useRouter: () => ({ refresh() {}, push() {} }) }));
vi.stubGlobal("window", { location: { search: `?branch=${B}` }, addEventListener() {}, removeEventListener() {} });

import type { ReactElement } from "react";
import { snapshot, visible } from "@/components/ui/notify-store";
import { RunView } from "../components/RunView";

// The run covers the company: an advance its correction made may be of another branch than the shell's.
it("«open the advances», after an approval that made some, opens the list of all his branches", async () => {
  act.approve.mockResolvedValue({ ok: true, data: { advances: [{ id: "a1" }] } });
  const run = { id: "r", number: "PR-2", month: "2026-12-01", kind: "correction", status: "draft", branchId: null, exchangeRate: null, lines: [] };
  const place = documentPlace([{ id: B, code: "B", nameAr: "ب", isActive: true, createdAt: "2026-12-01" }], null, "ar");
  const m = driveForm(<RunView companyId="c" run={run as never} branchNames={{}} boxes={[]} place={place} can={{ prepare: true, post: true }} openCorrection={null} />);
  const dialog = m.elements().find((e) => e.props.title === "approveTitle")!;
  (dialog.props.onConfirm as () => void)();
  await new Promise((r) => setTimeout(r, 5));
  // the note keeps the screen's scope around its action (T014-2)
  const action = visible(snapshot())[0].action as ReactElement<{ children: ReactElement<{ children: { props: object } }> }>;
  expect(action.props.children.props.children.props).toMatchObject({ href: "/c/hr/advances", children: "toAdvances" });
});
