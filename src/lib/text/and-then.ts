/** Two sentences on one line: the first gets its full stop when it has none («حُفظت الخزينة» + «الفرع: …»). */
export const andThen = (said: string, more: string): string => `${said}${/[.!?؟…]$/.test(said) ? "" : "."} ${more}`;
