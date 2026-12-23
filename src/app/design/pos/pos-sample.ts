// Sample data of the till preview (/design/pos): a Sudanese grocery's catalog, as pos_bootstrap would send it. Never a real company: the
// preview keeps it in its own IndexedDB database (DESIGN_DB), not in any mizan-pos-<companyId>.
import type { PosBootstrap, ServerItem } from "@/pos/types";

export const DESIGN_DB = "mizan-pos-design";

const id = (n: number) => `d0000000-0000-4000-8000-${String(n).padStart(12, "0")}`;
export const SAMPLE = {
  company: id(1), terminal: id(2), branch: id(3), list: id(4), cashier: id(10), cashierUser: "design-cashier", manager: id(11),
  piece: id(20), kilo: id(21), carton: id(22), cashCustomer: id(30), shop: id(31),
  cat: { grains: id(40), sugarTea: id(41), oil: id(42), bakery: id(43), dairy: id(44), cleaning: id(45), services: id(46), lentils: id(47) },
};

let unitSeq = 300;
function item(n: number, code: string, name_ar: string, name_en: string | null, category: string, price: string | null,
  opts: { barcode?: string; weighed?: boolean; service?: boolean; usd?: boolean; extra?: ServerItem["units"] } = {}): ServerItem {
  unitSeq += 1;
  return {
    id: id(100 + n), code, name_ar, name_en, category_id: category, kind: opts.service ? "service" : "stock",
    base_unit_id: opts.weighed ? SAMPLE.kilo : SAMPLE.piece, price_currency: opts.usd ? "USD" : "SDG", tax_id: null, track_batches: false,
    is_weighed: !!opts.weighed, scale_code: opts.weighed ? String(100 + n) : null, is_active: true,
    units: [
      { id: id(unitSeq), unit_id: opts.weighed ? SAMPLE.kilo : SAMPLE.piece, factor: 1, barcodes: opts.barcode ? [opts.barcode] : [],
        prices: price === null ? [] : [{ price_list_id: SAMPLE.list, price }] },
      ...(opts.extra ?? []),
    ],
  };
}

export const ITEMS = {
  rice: item(1, "R-101", "أرز بسمتي 1 كجم", "Basmati rice 1 kg", SAMPLE.cat.grains, "4500", { barcode: "6251000000011" }),
  lentils: item(2, "R-102", "عدس أحمر 1 كجم", "Red lentils 1 kg", SAMPLE.cat.lentils, "3800"),
  fava: item(3, "R-103", "فول مصري سائب", "Loose fava beans", SAMPLE.cat.lentils, "3000", { weighed: true }),
  sugar: item(4, "S-201", "سكر كنانة 1 كجم", "Kenana sugar 1 kg", SAMPLE.cat.sugarTea, "2800", { barcode: "6251000000028" }),
  tea: item(5, "S-202", "شاي الغزالتين 250 جم", "Ghazaltain tea 250 g", SAMPLE.cat.sugarTea, "3200", { barcode: "6251000000035" }),
  coffee: item(6, "S-203", "بن جبنة محمّص 200 جم", "Roasted jebena coffee 200 g", SAMPLE.cat.sugarTea, "4000"),
  oil: item(7, "O-301", "زيت فول سوداني 1 لتر", "Peanut oil 1 L", SAMPLE.cat.oil, "6500", {
    barcode: "6251000000042",
    extra: [{ id: id(399), unit_id: SAMPLE.carton, factor: 12, barcodes: [], prices: [{ price_list_id: SAMPLE.list, price: "75000" }] }],
  }),
  bread: item(8, "B-401", "خبز بلدي", "Local bread", SAMPLE.cat.bakery, "150"),
  cake: item(9, "B-402", "كيك سادة", "Plain cake", SAMPLE.cat.bakery, "1200"),
  milk: item(10, "D-501", "لبن طازج 1 لتر", "Fresh milk 1 L", SAMPLE.cat.dairy, "3500", { barcode: "6251000000059" }),
  cheese: item(11, "D-502", "جبنة بيضاء 500 جم", "White cheese 500 g", SAMPLE.cat.dairy, "4800"),
  powder: item(12, "D-503", "حليب بودرة 900 جم", "Milk powder 900 g", SAMPLE.cat.dairy, "9", { barcode: "6251000000066", usd: true }),
  soap: item(13, "C-601", "صابون غسيل", "Laundry soap", SAMPLE.cat.cleaning, "1500", { barcode: "6251000000073" }),
  recharge: item(14, "V-701", "شحن رصيد", "Phone top-up", SAMPLE.cat.services, null, { service: true }),
};

/** ?big=1: a large catalogue (generated: «بسكويت متنوع 1» …), for «عرض المزيد» and the search's speed */
function manyItems(n: number): ServerItem[] {
  const kinds = ["بسكويت متنوع", "عصير مانجو", "معكرونة", "صلصة طماطم", "حلاوة طحينية"];
  return Array.from({ length: n }, (_, k) => {
    unitSeq += 1;
    return {
      id: id(10_000 + k), code: `G-${String(k + 1).padStart(4, "0")}`, name_ar: `${kinds[k % kinds.length]} ${k + 1}`, name_en: `Grocery item ${k + 1}`,
      category_id: SAMPLE.cat.sugarTea, kind: "stock", base_unit_id: SAMPLE.piece, price_currency: "SDG", tax_id: null, track_batches: false,
      is_weighed: false, scale_code: null, is_active: true,
      units: [{ id: id(20_000 + k), unit_id: SAMPLE.piece, factor: 1, barcodes: [], prices: [{ price_list_id: SAMPLE.list, price: String(500 + (k % 40) * 50) }] }],
    };
  });
}

/** ?fields=1 (T009): pictures for some items, a lowest price on the rice, the oil sold by the carton, the soap not for sale, and a supervisor whose POS PIN is 4321 */
const picture = (i: ServerItem) => `${SAMPLE.company}/items/${i.id}/${i.id}.png`;
const withFields = (items: ServerItem[]): ServerItem[] => items.map((i) =>
  i === ITEMS.rice ? { ...i, min_sale_price: 4300, thumb_path: picture(i) } : i === ITEMS.oil ? { ...i, sale_unit_id: SAMPLE.carton, thumb_path: picture(i) }
    : i === ITEMS.tea || i === ITEMS.sugar ? { ...i, thumb_path: picture(i) } : i === ITEMS.soap ? { ...i, is_sellable: false } : i);
/** a sample PIN (4321) of a person who does not exist: only this preview's own database ever holds it */
const SUPERVISOR_PIN = "$2b$04$3OAZfaijgDp.HDkPuwHD/OmQSof7iBqYCy/RPYbDHZswEYtrSbCVC";

export function sampleBootstrap(big = false, fields = false): PosBootstrap {
  const all = [...Object.values(ITEMS), ...(big ? manyItems(600) : [])];
  const items = fields ? withFields(all) : all;
  return {
    terminal: { id: SAMPLE.terminal, code: "SOUQ1", name: "كاشير 1", branch_id: SAMPLE.branch, last_number: 41 },
    company: { id: SAMPLE.company, name: "بقالة النيل", base_currency: "SDG", timezone: "Africa/Khartoum", logo_path: null, settings: { price_rounding_step: 50 } },
    subscription_ends_at: "2099-01-01T00:00:00Z",
    branch: { id: SAMPLE.branch, code: "MAIN", name_ar: "السوق العربي", name_en: "Souq Al-Arabi", address: "الخرطوم", phone: null, settings: { max_discount_pct: 10 } },
    warehouse: { id: id(50), code: "W1", name_ar: "مخزن المحل" },
    cash_account_id: id(51),
    rates: { USD: "3000" },
    taxes: [],
    units: [
      { id: SAMPLE.piece, name_ar: "قطعة", name_en: "Piece", is_active: true, allows_fractions: false },
      { id: SAMPLE.kilo, name_ar: "كيلو", name_en: "kg", is_active: true, allows_fractions: true },
      { id: SAMPLE.carton, name_ar: "كرتونة", name_en: "Carton", is_active: true, allows_fractions: false },
    ],
    cash_counters: [{ account_id: id(60), kind: "expense", code: "5100", name_ar: "مصروفات نثرية", name_en: "Petty expenses" }],
    price_lists: [{ id: SAMPLE.list, name_ar: "أسعار المحل", name_en: null, is_default: true }],
    users: [
      { member_id: SAMPLE.cashier, user_id: SAMPLE.cashierUser, name: "آمنة عثمان", role: "cashier", permissions: ["pos.use", "pos.price.override"] },
      { member_id: SAMPLE.manager, user_id: "design-manager", name: "حسن إبراهيم", role: "branch_manager", ...(fields ? { pos_pin_hash: SUPERVISOR_PIN } : {}),
        permissions: ["pos.use", "pos.price.override", "pos.sync.resolve", "sales.discount.approve", "sales.credit.override"] },
    ],
    quick_buttons: [
      { id: id(70), item_id: ITEMS.bread.id, item_unit_id: null, position: 1, label: null },
      { id: id(71), item_id: ITEMS.sugar.id, item_unit_id: null, position: 2, label: null },
      { id: id(72), item_id: ITEMS.tea.id, item_unit_id: null, position: 3, label: "شاي" },
      { id: id(73), item_id: ITEMS.oil.id, item_unit_id: id(399), position: 4, label: "كرتونة زيت" },
      { id: id(74), item_id: ITEMS.fava.id, item_unit_id: null, position: 5, label: null },
    ],
    categories: [
      { id: SAMPLE.cat.grains, name_ar: "حبوب وبقوليات", name_en: "Grains & pulses", parent_id: null },
      { id: SAMPLE.cat.lentils, name_ar: "بقوليات سائبة", name_en: "Loose pulses", parent_id: SAMPLE.cat.grains },
      { id: SAMPLE.cat.sugarTea, name_ar: "سكر وشاي وبن", name_en: "Sugar, tea & coffee", parent_id: null },
      { id: SAMPLE.cat.oil, name_ar: "زيوت", name_en: "Oils", parent_id: null },
      { id: SAMPLE.cat.bakery, name_ar: "مخبوزات", name_en: "Bakery", parent_id: null },
      { id: SAMPLE.cat.dairy, name_ar: "ألبان", name_en: "Dairy", parent_id: null },
      { id: SAMPLE.cat.cleaning, name_ar: "منظفات", name_en: "Cleaning", parent_id: null },
      { id: SAMPLE.cat.services, name_ar: "خدمات", name_en: "Services", parent_id: null },
    ],
    open_shift: null,
    server_time: new Date().toISOString(),
    items,
    stock: items.filter((i) => i.kind === "stock").map((i) => ({ item_id: i.id, qty: i.id === ITEMS.milk.id ? 0 : 40, batches: [] })),
    customers: [
      { id: SAMPLE.cashCustomer, code: null, name: "عميل نقدي", phone: null, currency: "SDG", price_list_id: null, credit_limit: null,
        payment_terms_days: null, is_cash_customer: true, is_active: true, balance: 0 },
      { id: SAMPLE.shop, code: "C-12", name: "دكان عم الطيب", phone: "0912345678", currency: "SDG", price_list_id: null, credit_limit: "500000",
        payment_terms_days: 30, is_cash_customer: false, is_active: true, balance: "120000" },
    ],
  };
}
