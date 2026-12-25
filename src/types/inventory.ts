// View models returned by inventoryService reads and consumed by pages and components (T003 Task 9a).
// Amounts and quantities travel as decimal strings (the RPCs and tables return numerics; the UI never does arithmetic on them).
// Cost fields exist ONLY for a member who holds inventory.cost.view: the repository never reads cost for anyone else, so the
// keys are absent (not null, not zero) and the screens render no cost column at all.

export type Currency = "SDG" | "USD";
export type ItemKind = "stock" | "service";

export type CategoryRow = {
  id: string;
  parentId: string | null;
  nameAr: string;
  nameEn: string | null;
  isActive: boolean;
};

export type UnitRow = {
  id: string;
  nameAr: string;
  nameEn: string | null;
  isActive: boolean;
  /** O22: a quantity in this unit may have decimals (kilo, litre); otherwise it is a whole number (a piece, a carton). */
  allowsFractions: boolean;
};

export type PriceListRow = {
  id: string;
  nameAr: string;
  nameEn: string | null;
  isDefault: boolean;
  isActive: boolean;
};

export type TaxOption = { id: string; nameAr: string; rate: string; isActive: boolean };

export type ItemCost = { avg: string; last: string | null };

/**
 * The optional fields of an item (T009). Quantities, weight and volume are of one base unit; minSalePrice is a price of one base unit in the item's price
 * currency. A null default unit = the base unit. imagePath / thumbPath name objects of the bucket item-images (shown through ItemThumb).
 */
export type ItemOptional = {
  saleUnitId: string | null; purchaseUnitId: string | null; isSellable: boolean; isPurchasable: boolean; minSalePrice: string | null; reorderQty: string | null;
  preferredSupplierId: string | null; description: string | null; brand: string | null; hsCode: string | null; weightKg: string | null; volumeM3: string | null;
  imagePath: string | null; thumbPath: string | null;
};
/** A supplier an item may prefer: read only by a member who may read the suppliers (none for anyone else). */
export type SupplierOption = { id: string; code: string; name: string; isActive: boolean };

export type ItemListRow = {
  id: string;
  code: string;
  nameAr: string;
  nameEn: string | null;
  kind: ItemKind;
  categoryId: string | null;
  baseUnitId: string;
  priceCurrency: Currency;
  trackBatches: boolean;
  isWeighed: boolean;
  isActive: boolean;
  minStock: string | null;
  /** Price of the base unit in the default price list, in the item's own currency (null: none set). */
  basePrice: string | null;
  /** Present only for a member with inventory.cost.view. `null` there means "no cost yet". */
  cost?: ItemCost | null;
  /**
   * T007 Task 6: the quantity on hand in the base unit, summed over the member's NORMAL warehouses (stock_balances under RLS: the
   * warehouses of the member's branches; the transit warehouse is not on hand). Decimal text, may be negative (D2). null: a service item.
   */
  onHand: string | null;
  /** T012: sold and not delivered yet, in the same warehouses; absent = nothing. The available is `onHand` less this. */
  reserved?: string;
  /** T009: shown on the list. */
  brand?: string | null;
  isSellable?: boolean;
  isPurchasable?: boolean;
  thumbPath?: string | null;
  /** T009: every optional field, only when the read asked for them (the Excel export). */
  more?: ItemOptional;
};

/** One warehouse of the item page's stock table (T007 Task 6): batches added up, quantities only (stock_balances has no cost column). */
export type ItemWarehouseBalance = { warehouseId: string; code: string; nameAr: string; nameEn: string | null; isActive: boolean; qty: string;
  /** T012: sold and not delivered yet, of `qty`; the rest is available */ reserved: string };

/** Keyset cursor of the items list: the last row's (name, id). */
export type ItemCursor = { name: string; id: string };

export type ItemsPage = {
  rows: ItemListRow[];
  next: ItemCursor | null;
  /** True when the cost column is part of this page (the member may see cost). */
  costVisible: boolean;
};

export type ItemFilters = {
  /** A category id; its sub-categories are included. */
  categoryId?: string;
  kind?: ItemKind;
  status?: "active" | "inactive" | "all";
  /** T009: the whole brand, whatever its case. */
  brand?: string;
};

export type ItemUnitDetail = {
  itemUnitId: string;
  unitId: string;
  factor: string;
  barcodes: string[];
};

export type ItemPriceDetail = { priceListId: string; itemUnitId: string; price: string };
export type BranchPriceDetail = { branchId: string; priceListId: string; itemUnitId: string; price: string };

export type ItemDetail = {
  id: string;
  code: string;
  nameAr: string;
  nameEn: string | null;
  categoryId: string | null;
  kind: ItemKind;
  baseUnitId: string;
  priceCurrency: Currency;
  taxId: string | null;
  trackBatches: boolean;
  isWeighed: boolean;
  scaleCode: string | null;
  expiryAlertDays: number;
  minStock: string | null;
  isActive: boolean;
  units: ItemUnitDetail[];
  prices: ItemPriceDetail[];
  branchPrices: BranchPriceDetail[];
  /** T009 (always read; optional for the fixtures written before it). */
  more?: ItemOptional;
  /** Present only for a member with inventory.cost.view. */
  cost?: ItemCost | null;
};

/** One unit of a lookup result with the price item_lookup computed (SDG, by the server). */
export type LookupUnit = {
  itemUnitId: string;
  unitId: string;
  nameAr: string;
  factor: string;
  barcodes: string[];
  price: { amount: string | null; native: string; currency: Currency; source: "branch" | "list" } | null;
  /** T009: the lowest sale price of this unit, converted as its price is; null = the item has none. */
  minPrice?: { amount: string | null; native: string; currency: Currency } | null;
};

export type LookupItem = {
  id: string;
  code: string;
  nameAr: string;
  nameEn: string | null;
  kind: ItemKind;
  priceCurrency: Currency;
  /** the item's tax (the tax of every sales line of it, S22); null = none */
  taxId?: string | null;
  isWeighed: boolean;
  scaleCode: string | null;
  match: "barcode" | "code" | "name";
  matchedItemUnitId: string | null;
  units: LookupUnit[];
  /** T009: the unit a sale or a purchase line starts in (units of the item; null = the base unit). */
  saleUnitId?: string | null;
  purchaseUnitId?: string | null;
  isSellable?: boolean;
  isPurchasable?: boolean;
  description?: string | null;
  brand?: string | null;
  thumbPath?: string | null;
};

/** What a search is for: a sale is not offered what is not for sale, a purchase what is not bought. */
export type LookupUse = "sale" | "purchase";

export type LookupResult = {
  items: LookupItem[];
  /** T009: an item whose code or barcode is exactly what was typed, left out because of `use` (named, so the search says why). */
  notOffered?: { code: string; nameAr: string; nameEn: string | null };
  /** Set when the scanned text is a valid scale label: what the label carries (never the item's price). */
  scale?: { scaleCode: string; kind: "weight" | "price"; value: string };
  /** Set when the text looks like a scale label but its check digit is wrong: it is refused, never read as an item. */
  scaleRejected?: boolean;
  warnings: { code: string; detail?: unknown }[];
};

/** Row errors of the import RPCs: `row` counts from 1 in the rows array that was sent. */
export type ImportRowError = { row: number; field: string; code: string };

export type ImportValidation = {
  valid: boolean;
  errors: ImportRowError[];
  rows: number;
  items: number;
  categories: number;
  units: number;
  barcodes: number;
  prices: number;
  truncated: boolean;
};

/**
 * The labels of the cost columns and the cost card. They are read on the server only for a member who may see cost and handed to
 * the client as props: the sentences live in a message namespace that is never sent to the browser, so they are absent from the
 * page of everyone else (`{unit}` is filled in by the component).
 */
export type CostLabels = { avgColumn: string; lastColumn: string; title: string; avg: string; last: string; none: string };
