import { describe, expect, it } from "vitest";
import { emailCode } from "../email-code";
import { normalizeCode } from "../two-step";

describe("the code of an e-mail, as people type and paste it", () => {
  it("6 to 10 digits, Arabic or Persian figures, spaces, dashes, direction marks", () => {
    for (const [raw, code] of [["48291357", "48291357"], ["482913", "482913"], ["4829135790", "4829135790"], ["٤٨٢٩١٣٥٧", "48291357"], ["۴۸۲۹۱۳۵۷", "48291357"], [" 4829 1357 ", "48291357"],
      ["4829-1357", "48291357"], ["4829\u20131357", "48291357"], ["\u200e48291357\u202c", "48291357"], ["4 8 2 9 1 3 5 7", "48291357"]]) expect(emailCode(raw), raw).toBe(code);
  });
  it("a pasted sentence: the one code in it", () => {
    expect(emailCode("رمزك هو 48291357 ويصلح 60 دقيقة")).toBe("48291357");
    expect(emailCode("Your code: 4829 1357. It works for 60 minutes.")).toBe("48291357");
    expect(emailCode("48291357 ثم 48291357")).toBe("48291357");
    expect(emailCode("48291357 or 11112222")).toBeNull();
  });
  it("anything else is none", () => {
    for (const bad of ["", "   ", "4829", "48291", "48291357901", "abc", "2026", "code 12345678901"]) expect(emailCode(bad), bad).toBeNull();
  });
  it("the authenticator's code keeps its own rule: six digits", () => {
    expect(normalizeCode("482913")).toBe("482913");
    expect(normalizeCode("48291357")).toBeNull();
  });
});
