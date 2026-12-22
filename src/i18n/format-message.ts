import formatOnly from "use-intl/format-message/format-only";

type Values = Record<string, unknown>;

/**
 * What every translator formats with in the app (next.config.ts puts it in the place of `use-intl/format-message`). Messages arrive
 * compiled by the build, so the ICU parser is in no page. The compiled formatter prints a value that was left out as "undefined";
 * this keeps what the parser did: a name without a value stays as `{name}`, and an empty value prints nothing. The company's
 * WhatsApp texts are read this way, without values, to be filled later or shown to be edited (CompanySettings, RemindButton).
 * A count is not a name: one that is missing or empty is refused, so the translator writes the fault to the console and shows the
 * message's key, never «0» or «NaN» in a sentence that reads as true.
 */
const formatMessage: typeof formatOnly = (key, message, values, options) => {
  const text = formatOnly(key, message, keepNames(values), options);
  // a choice whose branch is empty comes back as [], which the translator would refuse and print the message's key
  return Array.isArray(text) && text.length === 0 ? "" : text;
};
formatMessage.raw = formatOnly.raw;

/** A value that is not there: a text where a text is asked for, a refusal where a number is (a plural chooses by number). */
class Missing {
  constructor(private readonly name: string, private readonly text: string) {}
  [Symbol.toPrimitive](hint: string): string {
    if (hint === "number") throw new Error(`No number for {${this.name}}`);
    return this.text;
  }
}

function keepNames(values: Values = {}): Values {
  return new Proxy(values, {
    has: () => true,
    get: (given, name) => {
      const value: unknown = name in given ? Reflect.get(given, name) : `{${String(name)}}`;
      return value === undefined || value === null || !(name in given) ? new Missing(String(name), String(value ?? "")) : value;
    },
  });
}

export default formatMessage;
