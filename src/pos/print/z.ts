// The Z report on the receipt printer (80 mm): the figures the screen shows, already formatted, one per line.
// The company logo heads both reports when the device / office has it (owner, 2026-12-11): the receipt's rule (logoImg: only a safe
// data:image URL; the same max sizes and grayscale as the 80 mm receipt and the A4 invoice). Without a logo the document is unchanged.
import { escapeHtml as e, logoImg } from "./receipt-core";

/** The 80 mm receipt's logo rule (receipt-core.ts at 80 mm), added only when a logo prints. */
const LOGO_80 = "\n.logo { display: block; margin: 0 auto 2mm; max-width: 56mm; max-height: 20mm; width: auto; height: auto; filter: grayscale(1); }";
/** The A4 invoice's logo rule (a4.ts). */
const LOGO_A4 = "\n.logo { display: block; max-height: 20mm; max-width: 60mm; width: auto; margin-bottom: 2mm; filter: grayscale(1); }";

export function zHtml(title: string, rows: { term: string; value: string }[], lang: "ar" | "en", logo?: string | null): string {
  const img = logoImg(logo);
  const body = rows.map((r) => `<tr><td>${e(r.term)}</td><td class="n">${e(r.value)}</td></tr>`).join("");
  return `<!doctype html><html lang="${lang}" dir="${lang === "ar" ? "rtl" : "ltr"}"><head><meta charset="utf-8"><title>${e(title)}</title><style>
@page { size: 80mm 297mm; margin: 0; }
body { box-sizing: border-box; margin: 0; padding: 3mm; width: 80mm; font: 12px/1.4 "IBM Plex Sans Arabic", Tahoma, Arial, sans-serif; color: #000; }
h1 { font-size: 15px; text-align: center; margin: 0 0 2mm; }
table { width: 100%; border-collapse: collapse; }
td { padding: 0.6mm 0; border-bottom: 1px dashed #000; }
td.n { text-align: end; white-space: nowrap; font-variant-numeric: tabular-nums; }${img ? LOGO_80 : ""}
</style></head><body>${img}<h1>${e(title)}</h1><table>${body}</table></body></html>`;
}

/**
 * The same report on an A4 page (the shifts page, nav N4b): a title, a subtitle line (the till, the cashier, the times) and the figures,
 * in a page-wide table. Every text is escaped; the figures stay in Latin digits as the screen formats them. Drawn like the app's unified
 * print (components/ui/PrintDocument): the Nile colour only on the title and the rule under the header.
 */
export function zA4Html(title: string, subtitle: string, rows: { term: string; value: string }[], lang: "ar" | "en", logo?: string | null): string {
  const img = logoImg(logo);
  const body = rows.map((r) => `<tr><th scope="row">${e(r.term)}</th><td class="n">${e(r.value)}</td></tr>`).join("");
  return `<!doctype html><html lang="${lang}" dir="${lang === "ar" ? "rtl" : "ltr"}"><head><meta charset="utf-8"><title>${e(title)}</title><style>
@page { size: A4; margin: 18mm; }
body { margin: 0; font: 13px/1.5 "IBM Plex Sans Arabic", Tahoma, Arial, sans-serif; color: #000; }
h1 { font-size: 20px; margin: 0 0 2mm; color: #0f3d3e; }
p { margin: 0 0 6mm; padding-bottom: 3mm; border-bottom: 2px solid #0f3d3e; }
* { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
table { width: 100%; border-collapse: collapse; }
th, td { padding: 2mm 1mm; border-bottom: 1px solid #000; text-align: start; font-weight: normal; }
td.n { text-align: end; white-space: nowrap; font-variant-numeric: tabular-nums; }${img ? LOGO_A4 : ""}
</style></head><body>${img}<h1>${e(title)}</h1><p>${e(subtitle)}</p><table>${body}</table></body></html>`;
}
