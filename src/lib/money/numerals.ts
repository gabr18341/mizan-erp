// Typed quantities: Arabic-Indic digits and separators become Latin so a keyboard in either script works. Pure, no decimal.js.

/** "٣٫٥" -> "3.5", "1,5" -> "1.5", junk dropped, only the first dot kept. */
export function normalizeQuantity(text: string): string {
  const latin = text
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0))
    .replace(/[٫٬,،]/g, ".");
  const kept = latin.replace(/[^0-9.]/g, "");
  const dot = kept.indexOf(".");
  return dot === -1 ? kept : kept.slice(0, dot + 1) + kept.slice(dot + 1).replace(/\./g, "");
}
