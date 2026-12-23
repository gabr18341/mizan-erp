// The A4 invoice of a POS sale (PRD 04 §5.4, D12): the same content as the receipt on a full page, with a lines table. It stays a standalone
// HTML string (offline, printed through print-frame), drawn to match the app's unified print (components/ui/PrintDocument): black on white,
// the Nile colour only on the letterhead rule, the document title and the table head rules.
import { renderSVG } from "uqr";
import { customerIdentityRows, documentCompanyName, escapeHtml as e, identityLines, logoImg, money, qty } from "./receipt-core";
import type { ReceiptData } from "./receipt-core";

/** M3: the English name under the title on the A4 page (a full page has the room; the thermal receipts do not print it), when set and different. */
function nameEn(d: ReceiptData): string {
  const en = d.identity?.nameEn ?? null;
  return en !== null && en !== documentCompanyName(d) ? `<p><bdi>${e(en)}</bdi></p>` : "";
}

export function a4(d: ReceiptData): string {
  const L = d.labels;
  const inv = d.invoice;
  const rows = inv.lines.map((l, i) => `<tr><td>${i + 1}</td><td>${e(d.names[l.item_unit_id] ?? "")}</td><td class="n">${qty(l.qty)}</td>`
    + `<td class="n">${money(l.unit_price)}</td><td class="n">${money(l.discount)}</td><td class="n">${money(l.tax_amount)}</td><td class="n">${money(l.line_total)}</td></tr>`).join("");
  const sum = (label: string, v: string, cls = "") => `<tr${cls ? ` class="${cls}"` : ""}><th>${e(label)}</th><td class="n">${v}</td></tr>`;
  // the two facing boxes of the app's documents: the invoice's data, and the customer's when one is named
  const row = (label: string, v: string) => `<dt>${e(label)}</dt><dd><bdi>${e(v)}</bdi></dd>`;
  const box = (title: string, rows: string[]) => `<section><h3>${e(title)}</h3><dl>${rows.join("")}</dl></section>`;
  const pays = inv.payments.map((p) => sum(L.methods[p.method], p.currency === "USD" ? `${money(p.amount)} USD` : money(p.amount))).join("");
  return `<!doctype html><html lang="${d.lang}" dir="${d.lang === "ar" ? "rtl" : "ltr"}"><head><meta charset="utf-8"><title>${e(inv.number)}</title><style>
@page { size: A4; margin: 15mm; }
body { margin: 0; font: 12px/1.5 "IBM Plex Sans Arabic", Tahoma, Arial, sans-serif; color: #000; }
header { display: flex; justify-content: space-between; align-items: flex-start; gap: 10mm; padding-bottom: 4mm; border-bottom: 2px solid #0f3d3e; }
h1 { font-size: 20px; margin: 0; }
h2 { font-size: 16px; margin: 0 0 2mm; color: #0f3d3e; }
p { margin: 0; }
.boxes { display: grid; grid-template-columns: 1fr 1fr; gap: 4mm; margin-top: 4mm; }
section { border: 1px solid #aaa; padding: 1.5mm 3mm 2mm; min-width: 0; }
section:only-child { grid-column: 1 / -1; }
h3 { font-size: 12px; margin: 0; padding-bottom: 1mm; border-bottom: 1px solid #aaa; }
dl { display: grid; grid-template-columns: fit-content(38mm) 1fr; gap: 0.5mm 4mm; margin: 1.2mm 0 0; }
dd { margin: 0; font-weight: 600; overflow-wrap: anywhere; }
table { width: 100%; border-collapse: collapse; margin-top: 6mm; }
th, td { padding: 2mm; border-bottom: 1px solid #999; text-align: start; }
thead th { border-block: 1.5px solid #0f3d3e; font-size: 11px; }
* { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
td.n { text-align: end; font-variant-numeric: tabular-nums; white-space: nowrap; }
.totals { width: 45%; margin-inline-start: auto; }
.grand th, .grand td { font-size: 15px; font-weight: 700; border-bottom: 2px solid #000; }
.qr { width: 30mm; }
.qr svg { width: 100%; height: auto; display: block; }
.logo { display: block; max-height: 20mm; max-width: 60mm; width: auto; margin-bottom: 2mm; filter: grayscale(1); }
</style></head><body>
<header><div>${logoImg(d.logo)}<h1>${e(documentCompanyName(d))}</h1>${nameEn(d)}${identityLines(d)}<p>${e(d.branch.name)}</p>${[d.branch.address, d.branch.phone].filter(Boolean).map((x) => `<p>${e(x!)}</p>`).join("")}</div>
<div><h2>${e(L.invoice)} ${e(inv.number)}</h2></div>
${d.shareUrl ? `<div class="qr">${renderSVG(d.shareUrl, { border: 1 })}</div>` : ""}</header>
<div class="boxes">${box(L.invoice, [row(L.date, d.printedAt), row(L.cashier, d.cashier)])}${d.customer ? box(L.customer, [row(L.customer, d.customer), ...customerIdentityRows(d).map((x) => row(x.label, x.value))]) : ""}</div>
<table><thead><tr><th>#</th><th></th><th>${e(L.qty)}</th><th>${e(L.price)}</th><th>${e(L.discount)}</th><th>${e(L.tax)}</th><th>${e(L.total)}</th></tr></thead><tbody>${rows}</tbody></table>
<table class="totals">${sum(L.subtotal, money(inv.totals.subtotal))}${sum(L.discount, money(inv.totals.discount_total))}${sum(L.tax, money(inv.totals.tax_total))}${sum(`${L.total} (${L.currency})`, money(inv.totals.total), "grand")}${pays}${sum(L.change, money(inv.change_due))}</table>
<p>${e(L.thanks)}</p>
</body></html>`;
}
