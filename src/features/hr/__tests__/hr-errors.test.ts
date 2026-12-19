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
