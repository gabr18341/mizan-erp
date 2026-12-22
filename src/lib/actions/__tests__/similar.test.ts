import { describe, expect, it } from "vitest";
import { similarFields, similarParam } from "../similar";

describe("a number another party holds, said by a repeated create", () => {
  const nameless = { code: "TAX_NUMBER_IN_USE", detail: { code: "TAX_NUMBER_IN_USE", field: "tax_number" } };
  it("the fields alone, on a repeat only; a warning that names him is the first answer's, and another warning is not ours", () => {
    expect(similarFields(true, [nameless, { code: "COMMERCIAL_REGISTRATION_IN_USE" }])).toEqual(["tax_number", "commercial_registration"]);
    expect(similarFields(false, [nameless])).toEqual([]);
    expect(similarFields(true, [{ code: "TAX_NUMBER_IN_USE", detail: { party_id: "x" } }, { code: "OTHER" }])).toEqual([]);
    expect(similarFields(true, undefined)).toEqual([]);
  });
  it("the address carries known fields only, each once", () => {
    expect(similarParam("tax_number,x,tax_number,commercial_registration")).toEqual(["tax_number", "commercial_registration"]);
    expect(similarParam(["tax_number"])).toEqual([]);
    expect(similarParam(undefined)).toEqual([]);
  });
});
