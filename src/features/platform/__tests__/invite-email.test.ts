import { describe, expect, it } from "vitest";
import { buildInviteEmail } from "../invite-email";

const token = "Ab3".repeat(14) + "x";
const input = { lang: "ar" as const, companyName: "شركة النيل للتجارة", inviterName: "أحمد الطيب", invitedEmail: "sara@example.test", role: "cashier", expiresAt: "2026-12-31T09:00:00Z", origin: "https://app.example.test", token };
const link = `https://app.example.test/invite#t=${token}`;

describe("the invitation e-mail", () => {
  it("Arabic, right to left: the company, the inviter, the role, the end, and ONE button to the link with the token behind «#»", () => {
    const m = buildInviteEmail(input);
    expect(m.subject).toBe("دعوة للانضمام إلى شركة النيل للتجارة في ميزان");
    expect(m.html).toContain('<html lang="ar" dir="rtl">');
    for (const s of ["شركة النيل للتجارة", "أحمد الطيب", "كاشير", "sara@example.test", "31 ديسمبر 2026", "11:00"]) { expect(m.html, s).toContain(s); expect(m.text, s).toContain(s); }
    expect(m.html.match(/<a /g)).toHaveLength(1);
    expect(m.html).toContain(`<a href="${link}"`);
    expect(m.html).toMatch(/>انضم إلى الشركة<\/a>/);
    expect(m.text).toContain(link);
    expect(m.html).not.toMatch(/<img|<script|url\(|[?/]Ab3/);
  });
  it("English for a company that prints in English", () => {
    const m = buildInviteEmail({ ...input, lang: "en", companyName: "Nile Trading Co.", inviterName: "Ahmed" });
    expect(m.html).toContain('<html lang="en" dir="ltr">');
    expect(m.subject).toBe("You are invited to join Nile Trading Co. on Mizan");
    for (const s of ["Cashier", "Join the company", "31 December 2026"]) expect(m.html).toContain(s);
    expect(m.html).not.toMatch(/[\u0600-\u06ff]/);
  });
  it("what people typed is text: escaped, on one line, without direction characters, cut", () => {
    const m = buildInviteEmail({ ...input, companyName: '<a href="https://evil.example">اضغط</a>\r\nBcc: x\u202e', inviterName: `"><script>${"س".repeat(500)}` });
    expect(m.html.match(/<a /g)).toHaveLength(1);
    expect(m.html).not.toMatch(/<script|\u202e/);
    expect(m.subject).not.toMatch(/[\r\n\u202e]/);
    expect(m.html).not.toContain("س".repeat(121));
  });
  it("without the inviter's name the sentence stands without him; an unknown role is its code", () => {
    const m = buildInviteEmail({ ...input, inviterName: null, role: "new_role" });
    expect(m.html).toContain("وصلتك دعوة للعمل في");
    expect(m.html).toContain("new_role");
  });
});
