import { describe, expect, it } from "vitest";
import type { ShellPermissions } from "@/types/platform";
import { activeNav, inventorySections, navAreas, settingsSections } from "../sections";

const shell = (on: Partial<ShellPermissions>) => ({ company: { id: "c" } as never, can: new Proxy(on, { get: (o, k) => (o as Record<string, boolean>)[k as string] ?? false }) as ShellPermissions });
const can = (on: Partial<ShellPermissions>) => shell(on).can;

describe("the side menu's areas", () => {
  it("shows Home alone when no permission could be read (I3)", () => {
    expect(navAreas(shell({})).map((a) => a.id)).toEqual(["home"]);
  });

  it("lists the areas a member may open, in order, each with only its allowed sections", () => {
    const areas = navAreas(shell({ expense: true, salesCreate: true, inventory: true, stockTransfer: true, reports: true, settings: true }));
    expect(areas.map((a) => a.id)).toEqual(["home", "expense", "sales", "inventory", "accounting", "settings"]);
    expect(areas.find((a) => a.id === "sales")!.sections.map((s) => s.key)).toEqual(["newSale", "invoices", "reports"]);
    expect(areas.find((a) => a.id === "accounting")!.sections.map((s) => s.key)).toEqual(["reports"]);
    const inv = areas.find((a) => a.id === "inventory")!.sections.map((s) => s.key);
    expect(inv).toContain("transfers");
    expect(inv).not.toContain("counts");
  });

  it("keeps a section in one area of the menu: the inventory settings under الإعدادات, the warehouses under المخزون", () => {
    const areas = navAreas(shell({ inventory: true, settings: true }));
    const keys = (id: string) => areas.find((a) => a.id === id)!.sections.map((s) => s.key);
    expect(keys("inventory")).not.toContain("settings");
    expect(keys("inventory")).toContain("warehouses");
    expect(keys("settings")).toContain("inventory");
    expect(keys("settings")).not.toContain("warehouses");
    // the hub pages still show both cards
    expect(inventorySections("c", can({ inventory: true })).map((s) => s.key)).toContain("settings");
    expect(settingsSections("c", can({ settings: true })).map((s) => s.key)).toContain("warehouses");
  });
});

describe("the current page in the menu", () => {
  const areas = navAreas(shell({ inventory: true, itemsManage: true, salesCreate: true }));
  it("marks the section the path lies under, the longest match winning", () => {
    expect(activeNav(areas, "/c/inventory/items/import")).toEqual({ area: "inventory", section: "import" });
    expect(activeNav(areas, "/c/inventory/items/123")).toEqual({ area: "inventory", section: "items" });
    expect(activeNav(areas, "/c/sales/new")).toEqual({ area: "sales", section: "newSale" });
  });
  it("marks the area itself on its hub page, and Home only on its own path", () => {
    expect(activeNav(areas, "/c/inventory")).toEqual({ area: "inventory", section: null });
    expect(activeNav(areas, "/c")).toEqual({ area: "home", section: null });
    expect(activeNav(areas, "/c/unknown")).toEqual({ area: null, section: null });
  });
});
