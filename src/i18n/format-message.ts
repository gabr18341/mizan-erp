import formatOnly from "use-intl/format-message/format-only";

type Values = Record<string, unknown>;

/**
 * What every translator formats with in the app (next.config.ts puts it in the place of `use-intl/format-message`). Messages arrive
 * compiled by the build, so the ICU parser is in no page. The compiled formatter prints a value that was left out as "undefined";
 * this keeps what the parser did: a name without a value stays as `{name}`, and an empty value prints nothing. The company's
 * WhatsApp texts are read this way, without values, to be filled later or shown to be edited (CompanySettings, RemindButton).
 */
const formatMessage: typeof formatOnly = (key, message, values, options) => {
  const text = formatOnly(key, message, keepNames(values), options);
  // a choice whose branch is empty comes back as [], which the translator would refuse and print the message's key
  return Array.isArray(text) && text.length === 0 ? "" : text;
};
formatMessage.raw = formatOnly.raw;

function keepNames(values: Values = {}): Values {
  return new Proxy(values, {
    has: () => true,
    get: (given, name) => (name in given ? Reflect.get(given, name) ?? "" : `{${String(name)}}`),
  });
}

export default formatMessage;
