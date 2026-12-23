import "server-only";
import { fail } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { editsAreEmpty, retryPayload } from "@/lib/pos/sync-issues";
import type { ResolveAction, RetryEdits } from "@/lib/pos/sync-issues";
import type { Json } from "@/types/database";
import type { IssueDetail, IssueNames, IssueTab } from "@/types/pos-review";
import { salesRepo } from "@/features/sales/repository";
import { posReviewRepo } from "./repository";
import type { PosReviewRepo } from "./repository";
import { customerKeywords } from "@/lib/search/customer-keywords";

export type ResolveInput = {
  companyId: string; issueId: string; action: ResolveAction; reason?: string;
  edits?: { customerId?: string | null; number?: string; lines?: { index: number; itemId: string; itemUnitId: string; batchId: string | null }[] };
};

/** The ids a device document names, to read their names (lines' items and batches, the customer, a movement's account). */
export function namedIds(payload: Record<string, unknown>): { items: string[]; customers: string[]; batches: string[]; accounts: string[] } {
  const lines = Array.isArray(payload.lines) ? payload.lines.filter((l): l is Record<string, unknown> => !!l && typeof l === "object") : [];
  const str = (v: unknown) => (typeof v === "string" ? [v] : []);
  return {
    items: lines.flatMap((l) => str(l.item_id)),
    customers: str(payload.customer_id),
    batches: lines.flatMap((l) => str(l.batch_id)),
    accounts: str(payload.counter_account_id),
  };
}

export function makePosReviewService(repo: PosReviewRepo, sales: Pick<typeof salesRepo, "customers" | "warehouses"> = salesRepo) {
  return {
    currentUserId: () => repo.currentUserId(),
    list: (companyId: string, tab: IssueTab, branchId: string | null, before: string | null = null) => repo.list(companyId, tab, branchId, before),
    counts: repo.counts,
    people: repo.people,
    openReviewOf: repo.openReviewOf,
    holders: repo.holders,

    /** An issue with the names of what its document refers to (the device's and the last tried payload's ids). */
    async detail(companyId: string, id: string): Promise<{ issue: IssueDetail; names: IssueNames } | null> {
      const issue = await repo.issue(companyId, id);
      if (!issue) return null;
      const ids = namedIds(issue.devicePayload);
      return { issue, names: await repo.names(companyId, ids) };
    },

    /** What a retry with edits picks from: the active customers and the branch's default sales warehouse (the till's, for batches). */
    async retryRefs(companyId: string, branchId: string) {
      const [customers, warehouses] = await Promise.all([sales.customers(companyId), sales.warehouses(companyId)]);
      const wh = warehouses.find((w) => w.branchId === branchId && w.isDefaultSales) ?? null;
      return {
        customers: customers.filter((c) => c.currency === "SDG").map((c) => ({ id: c.id, label: `${c.name} (${c.code})`, keywords: customerKeywords(c) || undefined, isCash: c.isCash })),
        warehouseId: wh?.id ?? null,
      };
    },

    /**
     * sync_issue_resolve. A retry with edits is built HERE from the issue's stored device payload (the server compares the corrected
     * document with it); edits that change nothing send no payload, so the server retries what it stored.
     */
    async resolve(i: ResolveInput): Promise<ActionResult<Json>> {
      let payload: Json | null = null;
      if (i.action === "retry" && i.edits) {
        const issue = await repo.issue(i.companyId, i.issueId);
        if (!issue) return fail("NOT_FOUND");
        const edits: RetryEdits = {
          ...(i.edits.customerId !== undefined ? { customerId: i.edits.customerId } : {}),
          ...(i.edits.number !== undefined ? { number: i.edits.number } : {}),
          ...(i.edits.lines?.length ? { lines: Object.fromEntries(i.edits.lines.map((l) => [l.index, { itemId: l.itemId, itemUnitId: l.itemUnitId, batchId: l.batchId }])) } : {}),
        };
        if (!editsAreEmpty(issue.devicePayload, edits)) payload = retryPayload(issue.devicePayload, edits) as Json;
      }
      // the reason (a discard) or the note (an accept) only: a retry never carries a text typed for another action (round 1, m1)
      const reason = i.action === "retry" ? null : i.reason?.trim() || null;
      return repo.resolve(i.companyId, i.issueId, i.action, payload, reason);
    },
  };
}

export type PosReviewService = ReturnType<typeof makePosReviewService>;
export const posReviewService = makePosReviewService(posReviewRepo);
