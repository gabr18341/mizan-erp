// The thermal paper width of the till's receipts (E4-I5). The bootstrap delivers the company setting `receipt` (and the branch's settings
// as `branch`), not the `receipt_width` key the TRD named, so the 58 mm template was never chosen. Read, in order: the branch's own
// `receipt_width` / `receipt.width` (a branch's printer), the company's `receipt.width` (or `receipt` given as a bare width), then the
// TRD's `receipt_width`. 58 only when one of them says 58; everything else prints 80 mm.
const is58 = (v: unknown) => v === 58 || v === "58" || v === "58mm";
const widthOf = (v: unknown): unknown => (v && typeof v === "object" ? (v as { width?: unknown }).width : v);

export function receiptWidth(settings: { receipt?: unknown; branch?: unknown; receipt_width?: unknown }): 58 | 80 {
  const branch = settings.branch && typeof settings.branch === "object" ? (settings.branch as { receipt_width?: unknown; receipt?: unknown }) : {};
  for (const v of [branch.receipt_width, widthOf(branch.receipt), widthOf(settings.receipt), settings.receipt_width]) {
    if (v === undefined || v === null || v === "") continue;
    return is58(v) ? 58 : 80;
  }
  return 80;
}
