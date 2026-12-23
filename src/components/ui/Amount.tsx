type Props = {
  /** Already formatted by src/lib/money (decimal.js), e.g. "85,000" or "1,250,000.00". */
  value: string;
  currency?: string;
  /** in = revenue (nile-link, "+"), out = expense (gold-ink, minus sign). Never colour alone. */
  tone?: "in" | "out";
  large?: boolean;
};

/** Money amount: an LTR isolate so "SDG 85,000" keeps its order inside Arabic text. */
export function Amount({ value, currency = "SDG", tone, large }: Props) {
  const sign = tone === "in" ? "+" : tone === "out" ? "−" : "";
  const cls = ["mz-amount", tone ? `mz-amount--${tone}` : "", large ? "mz-amount--lg" : ""].filter(Boolean).join(" ");
  return (
    <bdi className={cls} dir="ltr">
      <span className="mz-amount__cur" data-cur={currency}>{currency}</span>
      {sign}
      {value}
    </bdi>
  );
}
