import { describe, expect, it } from "vitest";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import { hrErrorsOf } from "@/features/hr/components/hr-errors";

// a translator that writes the key and its values, so the test reads what the sentence would be given
function translator(keys: string[]): ErrorsTranslator {
  const t = ((key: string, values?: Record<string, string | number>) => `${key}${values && Object.keys(values).length ? ` ${JSON.stringify(values)}` : ""}`) as ErrorsTranslator;
  t.has = (key: string) => keys.includes(key);
  return t;
}

describe("hrErrorsOf: the identity rules' dates (M4)", () => {
  it("shows the server's hire date of after_hire as the client check does (dd/mm/yyyy)", () => {
    const th = translator(["date_of_birth.after_hire"]);
    const out = hrErrorsOf(th, translator([]), {
      ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "date_of_birth", code: "after_hire", hired_on: "2024-03-15" }] },
    }, ["date_of_birth"]);
    expect(out.fields.date_of_birth).toBe('date_of_birth.after_hire {"hired_on":"15/03/2024"}');
  });
  it("formats before_birth's date of birth the same way, and leaves other values as they are", () => {
    const th = translator(["id_expiry.before_birth"]);
    const out = hrErrorsOf(th, translator([]), {
      ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "id_expiry", code: "before_birth", date_of_birth: "1990-05-14", row: 2 }] },
    });
    expect(out.rows[2]).toBe('id_expiry.before_birth {"date_of_birth":"14/05/1990","row":2}');
  });
  it("keeps a value that is not an ISO day unchanged", () => {
    const th = translator(["date_of_birth.after_hire"]);
    const out = hrErrorsOf(th, translator([]), {
      ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "date_of_birth", code: "after_hire", hired_on: "x" }] },
    }, ["date_of_birth"]);
    expect(out.fields.date_of_birth).toBe('date_of_birth.after_hire {"hired_on":"x"}');
  });
});

describe("hrErrorsOf: identities and the branches the caller cannot read (M4 H)", () => {
  it("shows the import's out_of_scope numbers on their rows", () => {
    const th = translator(["id_number.out_of_scope", "social_insurance_no.out_of_scope"]);
    const out = hrErrorsOf(th, translator([]), {
      ok: false, code: "VALIDATION_FAILED",
      detail: { errors: [{ row: 3, field: "id_number", code: "out_of_scope" }, { row: 3, field: "social_insurance_no", code: "out_of_scope" }] },
    });
    expect(out.rows[3]).toBe('id_number.out_of_scope {"row":3} · social_insurance_no.out_of_scope {"row":3}');
  });
  it("says the identity limit in minutes, rounded up", () => {
    const th = translator([]);
    const out = hrErrorsOf(th, translator([]), { ok: false, code: "RATE_LIMITED", detail: { retry_after: 61, reason: "identity_duplicates" } });
    expect(out.form).toBe('rateLimited.identity_duplicates {"minutes":2}');
  });
  it("leaves any other RATE_LIMITED to the shared sentence", () => {
    const out = hrErrorsOf(translator([]), translator([]), { ok: false, code: "RATE_LIMITED", detail: { retry_after: 30 } });
    expect(out.form).toBe("RATE_LIMITED");
  });
});
