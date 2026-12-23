// What a customer picker finds a customer by, beside the name and code it shows: his numbers and his English name. Pure.
type Findable = { phone?: string | null; phone2?: string | null; whatsapp?: string | null; nameEn?: string | null };

/** A number as it is stored and, for a Sudanese one, as people write it: «+249912345678 0912345678». */
const numberText = (n: string) => (/^\+249\d{9}$/.test(n) ? `${n} 0${n.slice(4)}` : n);

/** The hidden words of a picker's option; "" = nothing beside the name and the code. */
export function customerKeywords(c: Findable): string {
  return [...[c.phone, c.phone2, c.whatsapp].map((n) => (n ? numberText(n) : null)), c.nameEn].filter((x) => !!x).join(" ");
}
