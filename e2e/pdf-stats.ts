import { inflateSync } from "node:zlib";

/**
 * Page count, page sizes (pt) and the drawing operators of a PDF Chrome wrote (content streams are Flate-compressed). `sheets` = the text
 * operators of each stream that draws text: a sheet with its page number alone has thirty or fewer.
 */
export function pdfStats(pdf: Buffer) {
  const s = pdf.toString("latin1");
  const pages = (s.match(/\/Type\s*\/Page(?![s\w])/g) ?? []).length;
  const sizes = [...s.matchAll(/\/MediaBox\s*\[\s*0 0 ([\d.]+) ([\d.]+)\s*\]/g)].map((m) => [Number(m[1]), Number(m[2])] as const);
  const sheets: number[] = [];
  let text = 0;
  let fills = 0;
  const rx = /stream\r?\n/g;
  let m: RegExpExecArray | null;
  while ((m = rx.exec(s))) {
    const start = m.index + m[0].length;
    const end = s.indexOf("endstream", start);
    try {
      const body = inflateSync(pdf.subarray(start, end)).toString("latin1");
      const drawn = (body.match(/\bT[jJ]\b/g) ?? []).length;
      text += drawn;
      if (drawn > 0) sheets.push(drawn);
      fills += (body.match(/\b(f\*?|re)\b/g) ?? []).length;
    } catch { /* not a compressed content stream (fonts, images) */ }
  }
  return { pages, sizes, text, fills, sheets };
}
