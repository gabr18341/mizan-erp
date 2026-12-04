// EAN-13 check digit helpers (T003 Task 9a). The scale-label rules themselves live in src/lib/pos/scale-barcode.ts and in
// scale_barcode_parse; this only tells the lookup screen that a scan LOOKS like a default scale label whose check digit is wrong,
// so it can say so instead of "not found".

/** 13 ASCII digits whose last digit is the EAN-13 check digit of the first twelve. */
export function isEan13(code: string): boolean {
  if (!/^[0-9]{13}$/.test(code)) return false;
  let sum = 0;
  for (let i = 0; i < 12; i++) sum += Number(code[i]) * (i % 2 === 0 ? 1 : 3);
  return (10 - (sum % 10)) % 10 === Number(code[12]);
}

/** A 13-digit code in the default scale prefixes (20-29) with a wrong check digit. */
export function scaleLabelRejected(code: string): boolean {
  return /^2[0-9][0-9]{11}$/.test(code) && !isEan13(code);
}
