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
