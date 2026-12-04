import { inflateSync } from "node:zlib";

/** Page count, page sizes (pt) and the drawing operators of a PDF Chrome wrote (content streams are Flate-compressed). */
export function pdfStats(pdf: Buffer) {
  const s = pdf.toString("latin1");
  const pages = (s.match(/\/Type\s*\/Page(?![s\w])/g) ?? []).length;
  const sizes = [...s.matchAll(/\/MediaBox\s*\[\s*0 0 ([\d.]+) ([\d.]+)\s*\]/g)].map((m) => [Number(m[1]), Number(m[2])] as const);
  let text = 0;
  let fills = 0;
  const rx = /stream\r?\n/g;
  let m: RegExpExecArray | null;
  while ((m = rx.exec(s))) {
    const start = m.index + m[0].length;
    const end = s.indexOf("endstream", start);
    try {
      const body = inflateSync(pdf.subarray(start, end)).toString("latin1");
      text += (body.match(/\bT[jJ]\b/g) ?? []).length;
      fills += (body.match(/\b(f\*?|re)\b/g) ?? []).length;
    } catch { /* not a compressed content stream (fonts, images) */ }
  }
  return { pages, sizes, text, fills };
}
