import { createServer } from "node:http";
import type { Server } from "node:http";
import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { Client } from "pg";
import { probeSupabase, SUPABASE_URL } from "./support";
import { challengeOnPage, enrolled } from "./two-step";

// T010: the invitation, from the e-mail to inside the company, as production runs it: e-mail confirmation ON, so that a new account needs the 6-digit
// code of its own mailbox. The other database specs run with confirmation off (supabase/config.toml), so this file has a job of its own in CI
// (ci.yml e2e-invite: the same stack started with enable_confirmations = true) and is skipped, with the reason, in the shards.
//   E2E_INVITE=1            the job says so: nothing below may be skipped then
//   E2E_MAILBOX_URL         the stack's mail catcher (Mailpit): the account codes
//   E2E_DB_URL              the stack's database, for the one thing no API does: letting seven days pass
//   RESEND_BASE_URL         this file's own stand-in for Resend, where the app sends the invitation e-mail
const REQUIRED = process.env.E2E_INVITE === "1";
const MAILBOX = process.env.E2E_MAILBOX_URL?.replace(/\/$/, "");
const DB_URL = process.env.E2E_DB_URL;
const KEY = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "";
const PASSWORD = "Invited-Pass-1";
const LINK = "رابط الدعوة (ينتهي بعد 7 أيام)";
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const address = (who: string) => `t10-${who}-${stamp()}@mizan.test`;

// ------------------------------------------------------------------ the mail: account codes from Mailpit, invitations from our stand-in for Resend
type Sent = { to: string[]; subject: string; html: string; text: string; key: string };
const outbox: Sent[] = [];
let resend: Server;
let refuse = false;
const invitationTo = async (to: string, n = 1): Promise<Sent> => {
  await expect.poll(() => outbox.filter((m) => m.to.includes(to)).length, { timeout: 15_000 }).toBe(n);
  return outbox.filter((m) => m.to.includes(to)).at(-1)!;
};
/** The button of the invitation e-mail. */
const buttonOf = (m: Sent) => m.html.match(/<a href="([^"]+)"/)![1];
const tokenOf = (link: string) => link.split("#t=")[1];

async function mailsTo(to: string): Promise<string[]> {
  const res = await fetch(`${MAILBOX}/api/v1/search?query=${encodeURIComponent(`to:"${to}"`)}`);
  const { messages } = (await res.json()) as { messages?: { ID: string }[] };
  return Promise.all((messages ?? []).map(async (m) => ((await (await fetch(`${MAILBOX}/api/v1/message/${m.ID}`)).json()) as { HTML: string }).HTML));
}
/** The newest confirmation e-mail, once there are `n` of them. */
async function confirmation(to: string, n = 1): Promise<{ code: string; link: string }> {
  await expect.poll(async () => (await mailsTo(to)).length, { timeout: 20_000 }).toBe(n);
  const html = (await mailsTo(to))[0];
  return { code: />\s*(\d{6})\s*</.exec(html)![1], link: /href="([^"]+)"/.exec(html)![1].replace(/&amp;/g, "&") };
}

// ------------------------------------------------------------------ accounts and companies through the API
const client = () => createClient(SUPABASE_URL, KEY, { auth: { persistSession: false } });
async function account(email: string, password = PASSWORD): Promise<SupabaseClient> {
  const db = client();
  expect((await db.auth.signUp({ email, password })).error).toBeNull();
  const { code } = await confirmation(email);
  expect((await db.auth.verifyOtp({ email, token: code, type: "signup" })).error).toBeNull();
  return db;
}
async function signIn(page: Page, email: string, password = PASSWORD) {
  await page.goto("/login");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(password);
  await page.getByRole("button", { name: "ادخل", exact: true }).click();
  await page.waitForURL((u) => u.pathname !== "/login", { timeout: 20_000 });
}

type World = { page: Page; owner: SupabaseClient; ownerEmail: string; companyId: string; company: string };
/** A company of its own, its owner signed in and on the members page. */
async function world(page: Page): Promise<World> {
  const ownerEmail = address("owner");
  const company = `شركة النيل ${stamp().slice(-6)}`;
  const owner = await account(ownerEmail);
  const made = await owner.rpc("onboarding_create_company", { p_payload: { request_id: crypto.randomUUID(), name: company, branch_name: "الفرع الرئيسي", activity_type: "supermarket", tax_enabled: false } });
  expect(made.error).toBeNull();
  const companyId = (made.data as { company_id: string }).company_id;
  await signIn(page, ownerEmail);
  await page.goto(`/${companyId}/settings/members`);
  return { page, owner, ownerEmail, companyId, company };
}
/** «ادعُ» on the members page; the link the page shows for copying. */
async function invite(w: World, email: string): Promise<string> {
  await w.page.getByLabel("البريد الإلكتروني").fill(email);
  await w.page.getByLabel("الدور").selectOption("cashier");
  await w.page.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
  await w.page.getByRole("button", { name: "أرسل الدعوة" }).click();
  await expect(w.page.getByTestId("invite-link").getByRole("heading")).toContainText(email, { timeout: 20_000 });
  return w.page.getByLabel(LINK).inputValue();
}
const line = (page: Page, list: "الدعوات" | "أعضاء الشركة", email: string) => page.getByRole("list", { name: list }).getByRole("listitem").filter({ hasText: email });
/** What the owner's list says of the invitation now. */
async function progress(w: World, email: string, state: string) {
  await w.page.goto(`/${w.companyId}/settings/members`);
  await expect(line(w.page, "الدعوات", email)).toContainText(state);
}
const visitor = async (browser: Browser) => (await browser.newContext()).newPage();
async function inside(page: Page, companyId: string) {
  await page.waitForURL((u) => u.pathname === `/${companyId}`, { timeout: 30_000, waitUntil: "commit" });
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
}
/** «أنشئ حسابي وانضم» with a name and a password. */
async function begin(page: Page, name = "سارة أحمد", password = PASSWORD) {
  await page.getByLabel("اسمك").fill(name);
  await page.getByLabel("كلمة المرور").fill(password);
  await page.getByRole("button", { name: "أنشئ حسابي وانضم" }).click();
  await expect(page.getByLabel("رمز التأكيد (6 أرقام)")).toBeVisible({ timeout: 20_000 });
}
async function typeCode(page: Page, code: string) {
  await page.getByLabel("رمز التأكيد (6 أرقام)").fill(code);
  await page.getByRole("button", { name: "أكّد وانضم" }).click();
}

test.describe("the invitation, with e-mail confirmation on", () => {
  test.beforeAll(async () => {
    const probe = await probeSupabase();
    const missing = !MAILBOX ? "E2E_MAILBOX_URL is not set" : !DB_URL ? "E2E_DB_URL is not set" : !probe.reachable ? `${SUPABASE_URL} is not reachable`
      : !probe.confirmationRequired ? "e-mail confirmation is off on this stack (this file runs in the job e2e-invite)" : null;
    if (missing && REQUIRED) throw new Error(`E2E_INVITE=1 but ${missing}`);
    test.skip(missing !== null || !REQUIRED, `SKIPPED: ${missing ?? "E2E_INVITE is not set"}`);
    resend = createServer((req, res) => {
      let raw = "";
      req.on("data", (c) => (raw += c));
      req.on("end", () => {
        if (!refuse) outbox.push({ ...(JSON.parse(raw) as Omit<Sent, "key">), key: String(req.headers["idempotency-key"]) });
        res.writeHead(refuse ? 500 : 200, { "content-type": "application/json" }).end(refuse ? "{}" : '{"id":"em_1"}');
      });
    });
    await new Promise<void>((r) => resend.listen(Number(new URL(process.env.RESEND_BASE_URL ?? "http://127.0.0.1:54398").port), "127.0.0.1", r));
  });
  test.afterAll(async () => { if (resend) await new Promise((r) => resend.close(r)); });
  test.beforeEach(() => { refuse = false; test.setTimeout(180_000); });

  test("no account: from the button of the e-mail to inside the company on one page, and the inviter sees each step; the token is in no GET and no Referer", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("new");
    const copied = await invite(w, email);
    await expect(page.getByTestId("invite-link")).toContainText("أرسلنا رسالة الدعوة إلى بريده");
    const mail = await invitationTo(email);
    expect(mail.subject).toContain(w.company);
    for (const word of ["انضم إلى الشركة", "كاشير", w.ownerEmail]) expect(mail.html).toContain(word);
    const link = buttonOf(mail);
    expect(link).toBe(copied); // one link, for the e-mail and for WhatsApp
    expect(new URL(link).pathname + new URL(link).search).toBe("/invite");
    const token = tokenOf(link);
    expect(token).toMatch(/^[A-Za-z0-9_-]{43}$/);
    await progress(w, email, "أُرسل البريد");

    // the page opened twice by a mail program that follows links (a GET, no script): nothing changes
    for (let i = 0; i < 2; i++) expect((await page.request.get(link.split("#")[0])).status()).toBe(200);
    await progress(w, email, "أُرسل البريد");

    const p = await visitor(browser);
    const seen: { url: string; method: string; referer: string }[] = [];
    p.on("request", (r) => seen.push({ url: r.url(), method: r.method(), referer: r.headers().referer ?? "" }));
    await p.goto(link);
    await expect(p.getByRole("heading", { name: `انضم إلى ${w.company}` })).toBeVisible({ timeout: 20_000 });
    await expect(p.getByText("كاشير", { exact: true })).toBeVisible();
    await expect(p.getByText(email)).toBeVisible();
    await expect(p.getByLabel("البريد الإلكتروني")).toHaveCount(0); // shown, never typed
    await progress(w, email, "فتح الرابط");

    await begin(p);
    await progress(w, email, "أنشأ حسابه وبانتظار الرمز");
    await expect(p.getByRole("button", { name: /أعد إرسال الرمز بعد \d+ ثانية/ })).toBeDisabled();
    const { code } = await confirmation(email);
    await typeCode(p, code === "111111" ? "222222" : "111111");
    await expect(p.getByText("الرمز غير صحيح أو انتهت مدته", { exact: false })).toBeVisible({ timeout: 20_000 });
    const visited: string[] = [];
    p.on("framenavigated", (f) => { if (f === p.mainFrame()) visited.push(new URL(f.url()).pathname); });
    await typeCode(p, code);
    await inside(p, w.companyId);
    expect([...new Set(visited)]).toEqual([`/${w.companyId}`]); // no «create a company», no sign-in page
    await expect(p.locator("#branch-switcher option")).toHaveText(["الفرع الرئيسي"]);

    expect(seen.length).toBeGreaterThan(5);
    expect(seen.filter((r) => r.url.includes(token) || r.referer.includes(token)).map((r) => `${r.method} ${r.url}`)).toEqual([]);

    // the inviter: no longer an invitation, a member who accepted and came in
    await page.goto(`/${w.companyId}/settings/members`);
    const member = line(page, "أعضاء الشركة", email);
    await expect(member).toContainText("قبل الدعوة في");
    await expect.poll(async () => { await page.reload(); return member.textContent(); }, { timeout: 20_000 }).toContain("آخر دخول");
    await expect(line(page, "الدعوات", email)).toHaveCount(0);

    // the used link: said to a stranger with the company's name only, and to him with the way in
    const later = await visitor(browser);
    await later.goto(link);
    await expect(later.getByRole("heading", { name: "قُبلت هذه الدعوة من قبل" })).toBeVisible({ timeout: 20_000 });
    await expect(later.getByText(email)).toHaveCount(0);
    await p.goto(link);
    await p.getByRole("link", { name: "ادخل إلى شركتك" }).click();
    await inside(p, w.companyId);
  });

  test("an account: its password on the page (a wrong one is said), then in; accepted but never opened is «not entered yet»", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("has");
    const db = await account(email);
    const p = await visitor(browser);
    await p.goto(await invite(w, email));
    await p.getByLabel("كلمة المرور").fill("not-his-password");
    await p.getByRole("button", { name: "ادخل وانضم" }).click();
    await expect(p.getByRole("alert").filter({ hasText: "كلمة المرور غير صحيحة" })).toBeVisible({ timeout: 20_000 });
    await p.getByLabel("كلمة المرور").fill(PASSWORD);
    await p.getByRole("button", { name: "ادخل وانضم" }).click();
    await inside(p, w.companyId);
    // the invitation did not touch the account's password
    expect((await client().auth.signInWithPassword({ email, password: PASSWORD })).error).toBeNull();

    const other = address("quiet");
    const quiet = await account(other);
    await page.goto(`/${w.companyId}/settings/members`);
    const token = tokenOf(await invite(w, other));
    expect((await quiet.rpc("member_accept_invite", { p_token: token })).error).toBeNull();
    await page.goto(`/${w.companyId}/settings/members`);
    await expect(line(page, "أعضاء الشركة", other)).toContainText("لم يدخل النظام بعد");
    // who does not manage the members reads none of it
    const asCashier = await db.auth.signInWithPassword({ email, password: PASSWORD });
    expect(asCashier.error).toBeNull();
    expect((await db.rpc("member_invites", { p_company_id: w.companyId })).error?.message).toBe("INSUFFICIENT_PERMISSION");
  });

  test("an account whose password is forgotten: a new one through the mailbox, back to the invitation (never to «create a company»), one button", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("forgot");
    await account(email);
    const p = await visitor(browser);
    await p.goto(await invite(w, email));
    await p.getByRole("link", { name: "نسيت كلمة المرور؟" }).click();
    await p.waitForURL("**/forgot-password", { timeout: 20_000 });
    await p.getByLabel("البريد الإلكتروني").fill(email);
    await p.getByRole("button", { name: "أرسل الرابط" }).click();
    await expect.poll(async () => (await mailsTo(email)).length, { timeout: 20_000 }).toBe(2); // the account's own confirmation, then this one
    await p.goto(/href="([^"]+)"/.exec((await mailsTo(email)).find((h) => h.includes("type=recovery"))!)![1].replace(/&amp;/g, "&"));
    await p.getByRole("button", { name: "تأكيد" }).click();
    await p.getByLabel("كلمة المرور الجديدة", { exact: true }).fill("Another-Pass-2");
    await p.getByLabel("أعد كتابة كلمة المرور الجديدة").fill("Another-Pass-2");
    const visited: string[] = [];
    p.on("framenavigated", (f) => { if (f === p.mainFrame()) visited.push(new URL(f.url()).pathname); });
    await p.getByRole("button", { name: "احفظ كلمة المرور" }).click();
    await p.getByRole("button", { name: "انضم", exact: true }).click({ timeout: 20_000 });
    await inside(p, w.companyId);
    expect(visited).not.toContain("/onboarding");
  });

  test("an account with two-step on: the password, then the authenticator's code on the same page", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("mfa");
    const secret = await enrolled(await account(email));
    const link = await invite(w, email);
    const p = await visitor(browser);
    await p.goto(link);
    await p.getByLabel("كلمة المرور").fill(PASSWORD);
    await p.getByRole("button", { name: "ادخل وانضم" }).click();
    await expect(p.getByTestId("two-step-challenge")).toBeVisible({ timeout: 20_000 });
    await progress(w, email, "فتح الرابط"); // not joined by the password alone
    await challengeOnPage(p, secret, "تحقّق وانضم");
    await inside(p, w.companyId);
  });

  test("another account is open: it says which, «switch account» returns to the same invitation; signed in as the invited: one button", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("sw");
    const other = address("else");
    await account(email);
    await account(other);
    const link = await invite(w, email);
    const p = await visitor(browser);
    await signIn(p, other);
    await p.goto(link);
    const text = p.getByTestId("invite-other-text");
    await expect(text).toContainText(email, { timeout: 20_000 });
    await expect(text).toContainText(other);
    await p.getByRole("button", { name: "بدّل الحساب" }).click();
    await expect(p.getByRole("button", { name: "ادخل وانضم" })).toBeVisible({ timeout: 20_000 });
    expect(p.url()).toBe(link);
    // signed in as the invited e-mail, by the ordinary page
    await signIn(p, email);
    await p.goto(link);
    await expect(p.getByText("أنت داخل بـ")).toContainText(email, { timeout: 20_000 });
    await expect(p.getByLabel("كلمة المرور")).toHaveCount(0);
    await p.getByRole("button", { name: "انضم", exact: true }).click();
    await inside(p, w.companyId);
    // and the owner on the link he copied is told he is in already
    await page.goto(await (async () => { await page.goto(`/${w.companyId}/settings/members`); return invite(w, address("own")); })());
    await expect(page.getByText("أنت عضو في هذه الشركة.")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("link", { name: "ادخل إلى شركتك" }).click();
    await inside(page, w.companyId);
  });

  test("the inviter cannot join as the invited e-mail through the copied link; the password he tried is not the account's afterwards", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("victim");
    const link = await invite(w, email);
    expect((await w.owner.rpc("member_accept_invite", { p_token: tokenOf(link) })).error?.message).toBe("NOT_FOUND");
    // he makes the account himself, with a password he knows: the code goes to a mailbox he does not have
    const thief = await visitor(browser);
    await thief.goto(link);
    await begin(thief, "ليس هو", "Thief-Pass-1");
    await typeCode(thief, "123456");
    await expect(thief.getByText("الرمز غير صحيح أو انتهت مدته", { exact: false })).toBeVisible({ timeout: 20_000 });
    expect((await client().auth.signInWithPassword({ email, password: "Thief-Pass-1" })).error).not.toBeNull();
    // the owner of the mailbox joins with a password of his own (a minute between two codes to one address)
    const p = await visitor(browser);
    await p.goto(link);
    await begin(p, "سارة", PASSWORD);
    if (await p.getByText("أرسلنا رمزاً إلى هذا البريد قبل قليل", { exact: false }).isVisible()) await typeCode(p, (await confirmation(email, 1)).code);
    else await typeCode(p, (await confirmation(email, 2)).code);
    await inside(p, w.companyId);
    expect((await client().auth.signInWithPassword({ email, password: "Thief-Pass-1" })).error).not.toBeNull();
    expect((await client().auth.signInWithPassword({ email, password: PASSWORD })).error).toBeNull();
  });

  test("a step that was cut is finished from the same link: the page reloaded at the code, and the link of the confirmation e-mail in another tab", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("cut");
    const p = await visitor(browser);
    await p.goto(await invite(w, email));
    await begin(p);
    await p.reload();
    await expect(p.getByLabel("رمز التأكيد (6 أرقام)")).toBeVisible({ timeout: 20_000 });
    await p.getByLabel("كلمة المرور").fill(PASSWORD); // never stored, so asked again
    await typeCode(p, (await confirmation(email)).code);
    await inside(p, w.companyId);

    const second = address("tab");
    await page.goto(`/${w.companyId}/settings/members`);
    const q = await visitor(browser);
    await q.goto(await invite(w, second));
    await begin(q);
    const tab = await q.context().newPage();
    await tab.goto((await confirmation(second)).link);
    await tab.getByRole("button", { name: "تأكيد" }).click();
    await tab.waitForURL((u) => u.pathname === "/invite", { timeout: 20_000 });
    expect(tab.url()).not.toContain("#"); // the e-mail never carried the invitation's token
    await tab.getByLabel("كلمة المرور").fill(PASSWORD);
    await tab.getByRole("button", { name: "انضم", exact: true }).click();
    await inside(tab, w.companyId);
    expect((await client().auth.signInWithPassword({ email: second, password: PASSWORD })).error).toBeNull();
  });

  test("dead links say why: replaced, cancelled, expired, unknown; a link of the earlier shape still opens", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("dead");
    const first = await invite(w, email);
    const p = await visitor(browser);
    // sent again: a new link and a new e-mail
    await line(page, "الدعوات", email).getByRole("button", { name: "أعد الإرسال" }).click();
    await line(page, "الدعوات", email).getByRole("button", { name: "أكّد" }).click();
    await expect(page.getByText("أُرسلت الدعوة برابط جديد", { exact: false })).toBeVisible({ timeout: 20_000 });
    const second = buttonOf(await invitationTo(email, 2));
    expect(second).not.toBe(first);
    expect(new Set(outbox.filter((m) => m.to.includes(email)).map((m) => m.key)).size).toBe(2);
    await p.goto(first);
    await expect(p.getByRole("heading", { name: "أُرسلت لك دعوة أحدث" })).toBeVisible({ timeout: 20_000 });
    await expect(p.getByText(w.company)).toBeVisible();
    await expect(p.getByText(email)).toHaveCount(0);
    // the earlier shape of a link: its secret moves behind «#» before the page is made
    const old = second.replace("#t=", "/");
    const moved = await page.request.get(old, { maxRedirects: 0 });
    expect(moved.status()).toBe(307);
    await p.goto(old);
    await expect(p.getByRole("button", { name: "أنشئ حسابي وانضم" })).toBeVisible({ timeout: 20_000 });
    expect(p.url()).toBe(second);
    // seven days pass
    const db = new Client({ connectionString: DB_URL });
    await db.connect();
    await db.query("update public.company_members set invite_expires_at = now() - interval '1 minute' where company_id = $1 and invited_email = $2", [w.companyId, email]);
    await db.end();
    await p.reload();
    await expect(p.getByRole("heading", { name: "انتهت صلاحية هذه الدعوة" })).toBeVisible({ timeout: 20_000 });
    await progress(w, email, "انتهت");
    await line(page, "الدعوات", email).getByRole("button", { name: "ألغِ الدعوة" }).click();
    await line(page, "الدعوات", email).getByRole("button", { name: "أكّد" }).click();
    await expect(page.getByText("أُلغيت الدعوة.")).toBeVisible({ timeout: 20_000 });
    await p.reload();
    await expect(p.getByRole("heading", { name: "ألغى مدير الشركة هذه الدعوة" })).toBeVisible({ timeout: 20_000 });
    for (const bad of [second.slice(0, -5), `${second.split("#")[0]}#t=${"x".repeat(43)}`]) {
      const q = await visitor(browser);
      await q.goto(bad);
      await expect(q.getByRole("heading", { name: "الرابط غير صحيح" })).toBeVisible({ timeout: 20_000 });
    }
  });

  test("the e-mail fails: the invitation stands, the list says so, the copied link joins", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("nomail");
    refuse = true;
    const link = await invite(w, email);
    await expect(page.getByTestId("invite-link")).toContainText("تعذّر إرسال البريد");
    await progress(w, email, "تعذّر إرسال البريد");
    const p = await visitor(browser);
    await p.goto(link);
    await begin(p);
    await typeCode(p, (await confirmation(email)).code);
    await inside(p, w.companyId);
  });
});
