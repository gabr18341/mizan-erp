import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import type { AccountRow } from "@/types/accounting";
import { MAPPING_KEYS, mappingAccess, mappingCandidates, mappingRows } from "../components/mapping-model";

// nav round N4 item 2: the account mappings screen (account_mapping_set rules O7, R23, the inter-branch account).

const acc = (id: string, over: Partial<AccountRow> = {}): AccountRow => ({ id, parentId: null, code: id, nameAr: id, nameEn: null, type: "asset", isGroup: false,
  currency: "SDG", normalBalance: "debit", systemKey: null, isControl: false, isActive: true, isCashBox: false, ...over });

describe("who may change a key", () => {
  it("ar / ap / inventory are the owner's, cost keys need cost.view, interbranch never moves", () => {
    expect(mappingAccess("ar", { isOwner: false, costView: true })).toBe("owner");
    expect(mappingAccess("ar", { isOwner: true, costView: true })).toBe("ok");
    expect(mappingAccess("inventory", { isOwner: true, costView: false })).toBe("cost");
    expect(mappingAccess("cogs", { isOwner: false, costView: false })).toBe("cost");
    expect(mappingAccess("cogs", { isOwner: false, costView: true })).toBe("ok");
    expect(mappingAccess("interbranch", { isOwner: true, costView: true })).toBe("fixed");
    expect(mappingAccess("sales", { isOwner: false, costView: false })).toBe("ok");
  });
});

describe("rows and pickers", () => {
  it("lists only the keys the chart carries, in chart order, with company and branch rows", () => {
    const rows = mappingRows([acc("s", { systemKey: "sales", type: "revenue" }), acc("a", { systemKey: "ar", isControl: true })],
      [{ key: "sales", branchId: null, accountId: "s" }, { key: "sales", branchId: "b1", accountId: "x" }]);
    expect(rows.map((r) => r.key)).toEqual(["ar", "sales"]);
    expect(rows[1]).toEqual({ key: "sales", company: "s", branches: [{ branchId: "b1", accountId: "x" }] });
    expect(rows[0].company).toBeNull();
  });
  it("offers accounts the RPC could accept, and always the current one", () => {
    const list = [acc("ctl", { isControl: true }), acc("plain"), acc("box", { isCashBox: true }), acc("liab", { type: "liability", normalBalance: "credit" }),
      acc("exp", { type: "expense" }), acc("grp", { isGroup: true }), acc("off", { isActive: false })];
    expect(mappingCandidates("ar", list, null).map((a) => a.id)).toEqual(["ctl", "plain"]);
    expect(mappingCandidates("ap", list, null).map((a) => a.id)).toEqual(["liab"]);
    expect(mappingCandidates("cogs", list, null).map((a) => a.id)).toEqual(["exp"]);
    expect(mappingCandidates("sales", list, "off").map((a) => a.id)).toEqual(["plain", "box", "liab", "exp", "off"]);
  });
  it("every key has an Arabic and an English name", () => {
    for (const k of MAPPING_KEYS) {
      expect((ar.accounting.mappings.keys as Record<string, string>)[k], k).toBeTruthy();
      expect((en.accounting.mappings.keys as Record<string, string>)[k], k).toBeTruthy();
    }
  });
});
