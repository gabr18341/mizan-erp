// The Z report on the receipt printer (80 mm): the figures the screen shows, already formatted, one per line.
import { escapeHtml as e } from "./receipt-core";

export function zHtml(title: string, rows: { term: string; value: string }[], lang: "ar" | "en"): string {
  const body = rows.map((r) => `<tr><td>${e(r.term)}</td><td class="n">${e(r.value)}</td></tr>`).join("");
  return `<!doctype html><html lang="${lang}" dir="${lang === "ar" ? "rtl" : "ltr"}"><head><meta charset="utf-8"><title>${e(title)}</title><style>
@page { size: 80mm auto; margin: 0; }
body { margin: 0; padding: 3mm; width: 80mm; font: 12px/1.4 "IBM Plex Sans Arabic", Tahoma, Arial, sans-serif; color: #000; }
h1 { font-size: 15px; text-align: center; margin: 0 0 2mm; }
table { width: 100%; border-collapse: collapse; }
td { padding: 0.6mm 0; border-bottom: 1px dashed #000; }
td.n { text-align: end; white-space: nowrap; font-variant-numeric: tabular-nums; }
</style></head><body><h1>${e(title)}</h1><table>${body}</table></body></html>`;
}

/**
 * The same report on an A4 page (the shifts page, nav N4b): a title, a subtitle line (the till, the cashier, the times) and the figures,
 * in a page-wide table. Every text is escaped; the figures stay in Latin digits as the screen formats them.
 */
export function zA4Html(title: string, subtitle: string, rows: { term: string; value: string }[], lang: "ar" | "en"): string {
  const body = rows.map((r) => `<tr><th scope="row">${e(r.term)}</th><td class="n">${e(r.value)}</td></tr>`).join("");
  return `<!doctype html><html lang="${lang}" dir="${lang === "ar" ? "rtl" : "ltr"}"><head><meta charset="utf-8"><title>${e(title)}</title><style>
@page { size: A4; margin: 18mm; }
body { margin: 0; font: 13px/1.5 "IBM Plex Sans Arabic", Tahoma, Arial, sans-serif; color: #000; }
h1 { font-size: 20px; margin: 0 0 2mm; }
p { margin: 0 0 6mm; }
table { width: 100%; border-collapse: collapse; }
th, td { padding: 2mm 1mm; border-bottom: 1px solid #000; text-align: start; font-weight: normal; }
td.n { text-align: end; white-space: nowrap; font-variant-numeric: tabular-nums; }
</style></head><body><h1>${e(title)}</h1><p>${e(subtitle)}</p><table>${body}</table></body></html>`;
}
