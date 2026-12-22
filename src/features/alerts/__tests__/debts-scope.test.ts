import { beforeEach, describe, expect, it, vi } from "vitest";

const db = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => db }));

import { salesService } from "@/features/sales/service";
import { currentBranchId } from "@/lib/branch/current-branch";
import { alertItems } from "../alerts-model";
import { alertsRepo } from "../repository";

const C = "11111111-1111-4111-8111-111111111111", B = "22222222-2222-4222-8222-222222222222";
beforeEach(() => { vi.clearAllMocks(); db.rpc.mockResolvedValue({ data: { as_of: "t", ar_overdue: 3, rows: [] }, error: null, status: 200 }); });

describe("the bell's «الديون المتأخرة» and the debts page it opens cover the same branches (T007c)", () => {
  for (const branch of [B, null]) {
    it(branch ? "a branch chosen in the shell: both read that branch" : "all branches: neither is narrowed", async () => {
      const counts = await alertsRepo.counts(C, branch);
      const item = alertItems({ companyId: C, branchId: branch, counts: counts.ok ? counts.data : null, rateStale: false, canRates: false, subscriptionDaysLeft: null, canSettings: false })[0];
      expect(item).toMatchObject({ kind: "ar_overdue", count: 3 });
      // the page reads its branch from the link, as sales/debts does
      const url = new URL(item.href!, "http://h");
      expect(url.pathname).toBe(`/${C}/sales/debts`);
      await salesService.arAging(C, currentBranchId(url.searchParams, [{ id: B, isActive: true }]));
      const [bell, page] = db.rpc.mock.calls;
      expect([bell[0], page[0]]).toEqual(["alerts_counts", "report_ar_aging"]);
      expect(page[1]).toEqual(bell[1]);
      expect(page[1].p_filters).toEqual(branch ? { branch_ids: [B] } : {});
    });
  }
});
