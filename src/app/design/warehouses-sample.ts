import type { WarehouseRow } from "@/types/platform";
import { sampleShell } from "./sample";

// Fabricated warehouses for the /design/inventory/warehouses preview only. Never read from or written to the database.
const [MAIN, KH] = sampleShell.branches.map((b) => b.id);
const wid = (n: number) => `bbbbbbbb-0000-4000-8000-${String(n).padStart(12, "0")}`;

export const sampleWarehouseRows: WarehouseRow[] = [
  { id: wid(1), branchId: MAIN, code: "MAIN", nameAr: "المخزن الرئيسي", nameEn: "Main warehouse", isDefaultSales: true, isActive: true },
  { id: wid(2), branchId: MAIN, code: "BACK", nameAr: "مخزن الخلف", nameEn: null, isDefaultSales: false, isActive: true },
  { id: wid(3), branchId: MAIN, code: "OLD1", nameAr: "المخزن القديم", nameEn: null, isDefaultSales: false, isActive: false },
  { id: wid(4), branchId: KH, code: "KH", nameAr: "مخزن الخرطوم", nameEn: "Khartoum warehouse", isDefaultSales: true, isActive: true },
];
