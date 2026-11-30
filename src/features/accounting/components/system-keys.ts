// The system keys the screens filter on, in one place (the RPCs enforce the same rules; these only keep pickers honest).

/** Accounts only the engine posts to: a manual journal line on them is refused (journal_save_draft: system_only). */
export const ENGINE_ONLY_KEYS: ReadonlySet<string> = new Set(["current_year_earnings", "interbranch"]);

/** Accounts an opening row may not name (opening_balances_*: account/not_allowed): the engine-only ones and 3214. */
export const OPENING_BLOCKED_KEYS: ReadonlySet<string> = new Set([...ENGINE_ONLY_KEYS, "opening_balance"]);

/** tax_upsert: of the system accounts, each side may name only its default tax account (others: not_allowed). */
export const TAX_ACCOUNT_KEY = { liability: "tax_output", asset: "tax_input" } as const;
