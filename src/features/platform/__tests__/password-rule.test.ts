import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { fieldMessage } from "@/lib/actions/error-message";
import { mapAuthError } from "@/lib/actions/auth-errors";
import { inviteSignupSchema } from "../schemas";

const code = (password: string) => inviteSignupSchema.safeParse({ name: "سارة", password }).error?.issues[0].code ?? "ok";
const words = (m: typeof ar) => {
  const at = (k: string) => k.split(".").reduce<unknown>((o, x) => (o as Record<string, unknown> | undefined)?.[x], m.errors);
  return Object.assign((k: string) => String(at(k)), { has: (k: string) => typeof at(k) === "string" });
};

describe("the rule of a new password is said in its own words, before anything is sent (T010)", () => {
  it("8 characters at least; 72 bytes at most, and an Arabic letter is two", () => {
    expect([code("1234567"), code("12345678"), code("a".repeat(72)), code("a".repeat(73)), code("س".repeat(36)), code("س".repeat(37))]).toEqual(["too_small", "ok", "ok", "too_big", "ok", "too_big"]);
  });
  it("short, long and weak each say what to do, in both languages", () => {
    for (const m of [ar, en as unknown as typeof ar]) {
      expect(fieldMessage(words(m), "password", "too_small")).toContain("8");
      expect(fieldMessage(words(m), "password", "too_big")).toContain("36");
      const weak = mapAuthError({ code: "weak_password", message: "x", status: 422 }) as { detail: { errors: { field: string; code: string }[] } };
      expect(fieldMessage(words(m), weak.detail.errors[0].field, weak.detail.errors[0].code)).toBe(m.errors.fieldAt.password.weak);
    }
  });
});
