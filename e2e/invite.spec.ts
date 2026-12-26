import { createHash, randomBytes } from "node:crypto";
import { createServer } from "node:http";
import type { Server } from "node:http";
import { connect } from "node:net";
import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Browser, Page } from "@playwright/test";
import { Client } from "pg";
import { codeIn, newestMail, probeSupabase, SUPABASE_URL } from "./support";
import { pickOption, selectField } from "./search-select";
import { challengeOnPage, enrolled, freshCode } from "./two-step";
import { notices } from "./notice";

// T010: the invitation, from the e-mail to inside the company, as production runs it: e-mail confirmation ON. Everybody who joins types a code of
// the invited mailbox first and chooses a new password after it, also when his account has one. The attacks are tests of their own. The other database specs run with confirmation off (supabase/config.toml), so this file has a job of its own in CI
// (ci.yml e2e-invite: the same stack started with enable_confirmations = true) and is skipped, with the reason, in the shards.
//   E2E_INVITE=1            the job says so: nothing below may be skipped then
//   E2E_MAILBOX_URL         the stack's mail catcher (Mailpit): the account codes
//   E2E_DB_URL              the stack's database, for what no API does: letting seven days pass, a password nobody chose
//   E2E_AUTH_URL            Supabase Auth itself, without the gateway in front of it: for the requests that are held half sent (the local gateway keeps a body until it is whole)
//   RESEND_BASE_URL         this file's own stand-in for Resend, where the app sends the invitation e-mail
const REQUIRED = process.env.E2E_INVITE === "1";
const MAILBOX = process.env.E2E_MAILBOX_URL?.replace(/\/$/, "");
const DB_URL = process.env.E2E_DB_URL;
const AUTH_URL = process.env.E2E_AUTH_URL;
const KEY = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "";
const PASSWORD = "Invited-Pass-1";
/** What an account that had PASSWORD chooses when it joins. */
const NEW = "Chosen-Pass-2";
const LINK = "رابط الدعوة (ينتهي بعد 7 أيام)";
const CODE = "الرمز الذي في الرسالة";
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

/** The code the invitation page asked for: its e-mail holds the digits and nothing to press. */
async function codeOf(to: string, n = 1): Promise<string> {
  const html = await newestMail(to, n);
  expect(html).not.toMatch(/<a\b|href=|token_hash/);
  const code = codeIn(html);
  expect(code).toMatch(/^\d{8}$/);
  return code;
}
/** The subject of an address's newest e-mail. */
const subjectTo = async (to: string) => ((await (await fetch(`${MAILBOX}/api/v1/search?query=${encodeURIComponent(`to:"${to}"`)}`)).json()) as { messages: { Subject: string }[] }).messages[0].Subject;
const hashIn = (html: string) => /token_hash=([^&"]+)/.exec(html)![1];

// ------------------------------------------------------------------ accounts and companies through the API
const client = () => createClient(SUPABASE_URL, KEY, { auth: { persistSession: false } });
async function account(email: string, password = PASSWORD): Promise<SupabaseClient> {
  const db = client();
  expect((await db.auth.signUp({ email, password })).error).toBeNull();
  // the ordinary sign-up's e-mail: a link, and no code
  const html = await newestMail(email);
  expect(codeIn(html)).toBe("");
  expect(await subjectTo(email)).toContain("أكّد بريدك الإلكتروني");
  expect((await db.auth.verifyOtp({ token_hash: hashIn(html), type: "signup" })).error).toBeNull();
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
  // what the page of the link tells of itself (the code asked for) is on its way when his screen changes
  await expect(async () => {
    await w.page.goto(`/${w.companyId}/settings/members`);
    await expect(line(w.page, "الدعوات", email)).toContainText(state, { timeout: 2_000 });
  }).toPass({ timeout: 20_000 });
}
/** A request to Supabase Auth with its body half sent: Auth has looked at the session and waits for the rest. `finish` sends it and reads the answer. */
async function held(method: string, path: string, token: string, body: object): Promise<() => Promise<{ status: number; text: string }>> {
  const { hostname, port } = new URL(AUTH_URL!);
  const raw = JSON.stringify(body);
  const socket = connect(Number(port), hostname);
  let got = "";
  socket.on("data", (c) => (got += c));
  const ended = new Promise<void>((r) => socket.on("close", () => r()));
  await new Promise<void>((r, no) => { socket.once("connect", () => r()); socket.once("error", no); });
  socket.write(`${method} ${path} HTTP/1.1\r\nHost: ${hostname}\r\nConnection: close\r\nContent-Type: application/json\r\nAuthorization: Bearer ${token}\r\nContent-Length: ${Buffer.byteLength(raw)}\r\n\r\n${raw[0]}`);
  return async () => { socket.write(raw.slice(1)); await ended; return { status: Number(/^HTTP\/1\.1 (\d+)/.exec(got)?.[1] ?? 0), text: got.slice(got.indexOf("\r\n\r\n")) }; };
}
async function sql(text: string, values: unknown[]) {
  const db = new Client({ connectionString: DB_URL });
  await db.connect();
  const { rows } = await db.query(text, values);
  await db.end();
  return rows as Record<string, string>[];
}
const authPost = async (path: string, body: object) => {
  const res = await fetch(`${SUPABASE_URL}/auth/v1${path}`, { method: "POST", headers: { apikey: KEY, "Content-Type": "application/json" }, body: JSON.stringify(body) });
  return { status: res.status, body: (await res.json().catch(() => ({}))) as { access_token?: string; refresh_token?: string; error_code?: string } };
};
/** A sign-in from an e-mail begun with a key of one's own (PKCE) and its link pressed: Supabase Auth waits five minutes for the code to be exchanged. `finish` does that. */
async function begun(path: "/recover" | "/otp", email: string): Promise<() => ReturnType<typeof authPost>> {
  const verifier = randomBytes(32).toString("base64url");
  const body = { email, code_challenge: createHash("sha256").update(verifier).digest("base64url"), code_challenge_method: "s256", ...(path === "/otp" ? { create_user: false } : {}) };
  await expect.poll(async () => (await authPost(path, body)).status, { timeout: 10_000 }).toBe(200);
  // the link's hash, which whoever reads the mailbox has (these e-mails of ours show no link, so it is read where Auth keeps it)
  const [{ recovery_token: hash }] = await sql("select recovery_token from auth.users where email = $1", [email]);
  expect(hash).toMatch(/^pkce_/);
  const res = await fetch(`${SUPABASE_URL}/auth/v1/verify?token=${hash}&type=${path === "/otp" ? "magiclink" : "recovery"}`, { headers: { apikey: KEY }, redirect: "manual" });
  const code = new URL(res.headers.get("location")!).searchParams.get("code");
  expect(code).toBeTruthy();
  return () => authPost("/token?grant_type=pkce", { auth_code: code, code_verifier: verifier });
}
const visitor = async (browser: Browser) => (await browser.newContext()).newPage();
async function inside(page: Page, companyId: string) {
  await page.waitForURL((u) => u.pathname === `/${companyId}`, { timeout: 30_000, waitUntil: "commit" });
  await expect(page.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
}
/** «أرسل لي الرمز»: the first press of everybody. */
async function askCode(page: Page) {
  await page.getByRole("button", { name: "أرسل لي الرمز" }).click();
  await expect(page.getByLabel(CODE)).toBeVisible({ timeout: 20_000 });
}
/** The name and the first password of an account that has none, after the code. */
async function choose(page: Page, name = "سارة أحمد", password = PASSWORD) {
  await page.getByLabel("اسمك").fill(name, { timeout: 20_000 });
  await page.getByLabel("كلمة المرور").fill(password);
  await page.getByRole("button", { name: "انضم", exact: true }).click();
}
/** The new password of an account that has one, after the code. */
const FRESH = "كلمة المرور الجديدة";
async function own(page: Page, password = NEW, name?: string) {
  await expect(page.getByLabel(FRESH)).toBeVisible({ timeout: 20_000 });
  if (name) await page.getByLabel("اسمك").fill(name);
  await page.getByLabel(FRESH).fill(password);
  await page.getByRole("button", { name: "انضم", exact: true }).click();
}
async function typeCode(page: Page, code: string) {
  await page.getByLabel(CODE).fill(code);
  await page.getByRole("button", { name: "أكّد الرمز" }).click();
}

test.describe("the invitation, with e-mail confirmation on", () => {
  test.beforeAll(async () => {
    const probe = await probeSupabase();
    const missing = !MAILBOX ? "E2E_MAILBOX_URL is not set" : !DB_URL ? "E2E_DB_URL is not set" : !AUTH_URL ? "E2E_AUTH_URL is not set" : !probe.reachable ? `${SUPABASE_URL} is not reachable`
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

  const refused = async (email: string, password: string) => expect((await client().auth.signInWithPassword({ email, password })).error).not.toBeNull();
  const works = async (email: string, password: string) => expect((await client().auth.signInWithPassword({ email, password })).error).toBeNull();
  /** The public sign-up page, with an address that is not his. */
  async function plant(browser: Browser, email: string) {
    const thief = await visitor(browser);
    await thief.goto("/signup");
    await thief.getByLabel("البريد الإلكتروني").fill(email);
    await thief.getByLabel("كلمة المرور", { exact: true }).fill("Thief-Pass-1");
    const confirm = thief.getByLabel("أعد كتابة كلمة المرور");
    if (await confirm.count()) await confirm.fill("Thief-Pass-1");
    await thief.locator("form button[type=submit]").click();
    await thief.waitForURL((u) => u.pathname !== "/signup", { timeout: 20_000 });
  }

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
    await expect(p.getByText(email).first()).toBeVisible();
    await expect(p.getByLabel("البريد الإلكتروني")).toHaveCount(0); // shown, never typed
    await progress(w, email, "فتح الرابط");

    await expect(p.locator("input:visible")).toHaveCount(0); // the same first screen for everybody: nothing to type, and nothing said of an account
    await askCode(p);
    await progress(w, email, "طلب الرمز");
    await expect(p.getByRole("button", { name: /أعد إرسال الرمز بعد \d+ ثانية/ })).toBeDisabled();
    const code = await codeOf(email);
    expect(await subjectTo(email)).toContain("رمزك في ميزان"); // a new address: Supabase's «confirm» e-mail, which knows who asked
    await typeCode(p, code === "11111111" ? "22222222" : "11111111");
    await expect(p.getByText("الرمز غير صحيح أو انتهت مدته", { exact: false })).toBeVisible({ timeout: 20_000 });
    await expect(p.getByLabel(CODE)).toBeFocused(); // he goes on typing where he was
    // no connection is said as such, and the same press goes on when it is back
    await p.context().setOffline(true);
    await typeCode(p, code);
    await expect(p.getByRole("alert").filter({ hasText: "تعذّر الاتصال" })).toBeVisible({ timeout: 40_000 });
    await p.context().setOffline(false);
    const visited: string[] = [];
    p.on("framenavigated", (f) => { if (f === p.mainFrame()) visited.push(new URL(f.url()).pathname); });
    await typeCode(p, `رمزك هو ${code.slice(0, 4)} ${code.slice(4)}`); // pasted with the words around it
    await expect(p.getByLabel("اسمك")).toBeVisible({ timeout: 20_000 });
    await choose(p, " ", PASSWORD);
    await expect(p.getByText("اكتب اسمك", { exact: true })).toBeVisible();
    // too short a password is said by its own rule; the code is spent already and is not asked for again
    await choose(p, "سارة أحمد", "short");
    await expect(p.getByText("كلمة المرور قصيرة: 8 أحرف على الأقل")).toBeVisible();
    await expect(p.getByLabel("كلمة المرور")).toHaveAttribute("type", "text"); // a slip of the finger is seen before it is a password
    await choose(p);
    await inside(p, w.companyId);
    await expect(p.getByText("كلمة مرور حسابك من الآن هي التي اخترتها قبل قليل", { exact: false })).toBeVisible({ timeout: 20_000 });
    expect([...new Set(visited)]).toEqual([`/${w.companyId}`]); // no «create a company», no sign-in page
    await expect(p.locator("#branch-switcher option")).toHaveText(["الفرع الرئيسي"]);

    expect(seen.length).toBeGreaterThan(5);
    expect(seen.filter((r) => r.url.includes(token) || r.referer.includes(token)).map((r) => `${r.method} ${r.url}`)).toEqual([]);

    // the inviter: no longer an invitation, a member who accepted and came in
    await page.goto(`/${w.companyId}/settings/members`);
    const member = line(page, "أعضاء الشركة", email);
    await expect(member).toContainText("قبل الدعوة في");
    await expect(member).toContainText("سارة أحمد"); // his name beside his e-mail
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

  test("an account with a password: after the code he chooses a new one, the old typed again is refused; the doors refuse each half of it; accepted but never opened is «not entered yet»", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("has");
    await account(email);
    const p = await visitor(browser);
    await p.goto(await invite(w, email));
    await askCode(p);
    await progress(w, email, "طلب الرمز"); // an account that exists asks for one too
    await typeCode(p, await codeOf(email, 2)); // the first was his own sign-up
    await expect(p.getByLabel("اسمك")).toBeFocused({ timeout: 20_000 }); // he never gave one: asked, and the cursor is there
    await own(p, PASSWORD, "سارة أحمد");
    await expect(p.getByText("اختر كلمة مرور غير القديمة")).toBeVisible({ timeout: 20_000 });
    await expect(p.getByLabel(FRESH)).toBeFocused();
    await own(p, NEW);
    await inside(p, w.companyId);
    await works(email, NEW);
    await refused(email, PASSWORD);
    await page.goto(`/${w.companyId}/settings/members`);
    await expect(line(page, "أعضاء الشركة", email)).toContainText("سارة أحمد");

    const other = address("quiet");
    const quiet = await account(other);
    await page.goto(`/${w.companyId}/settings/members`);
    const token = tokenOf(await invite(w, other));
    expect((await quiet.auth.signInWithOtp({ email: other, options: { shouldCreateUser: false, emailRedirectTo: new URL("/invite", page.url()).href } })).error).toBeNull();
    expect((await quiet.auth.verifyOtp({ email: other, token: await codeOf(other, 2), type: "email" })).error).toBeNull();
    // the doors themselves, without the page: the code alone; the old password said to be new; a new one while another session of the account lives
    const doors = async (want: string) => {
      const id = ((await quiet.rpc("my_invitations")).data as { invitations: { member_id: string }[] }).invitations[0].member_id;
      for (const r of [await quiet.rpc("member_accept_invite", { p_token: token }), await quiet.rpc("member_accept_invitation", { p_member_id: id })]) expect([r.error?.message, r.error?.details]).toEqual(["VALIDATION_FAILED", expect.stringContaining(want)]);
    };
    await doors("unchanged");
    expect((await quiet.auth.updateUser({ password: PASSWORD })).error?.code).toBe("same_password");
    await doors("unchanged");
    expect((await quiet.auth.updateUser({ password: NEW })).error).toBeNull();
    await works(other, NEW); // one more session of his
    await doors("others");
    expect((await quiet.auth.signOut({ scope: "others" })).error).toBeNull();
    expect((await quiet.rpc("member_accept_invite", { p_token: token })).error).toBeNull();
    await page.goto(`/${w.companyId}/settings/members`);
    await expect(line(page, "أعضاء الشركة", other)).toContainText("لم يدخل النظام بعد");
    // who does not manage the members reads none of it
    const db = client();
    expect((await db.auth.signInWithPassword({ email, password: NEW })).error).toBeNull();
    expect((await db.rpc("member_invites", { p_company_id: w.companyId })).error?.message).toBe("INSUFFICIENT_PERMISSION");
  });

  test("an account with two-step on: the code of the mailbox, then the authenticator's code, on the same page and in the database", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("mfa");
    const secret = await enrolled(await account(email));
    const link = await invite(w, email);
    const p = await visitor(browser);
    await p.goto(link);
    await askCode(p);
    await typeCode(p, await codeOf(email, 2));
    await expect(p.getByTestId("two-step-challenge")).toBeVisible({ timeout: 20_000 });
    await progress(w, email, "أكّد بريده"); // not joined by the mailbox alone
    await expect(p.getByText("كان الحساب إذن لمن استعمل هذا البريد قبلك", { exact: false })).toBeVisible(); // what to do when it is not his
    await challengeOnPage(p, secret);
    await own(p, NEW, "سارة أحمد");
    await inside(p, w.companyId);
  });

  test("another account is open: it says which, «switch account» returns to the same invitation; signed in as the invited by a password: the code all the same", async ({ page, browser }) => {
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
    await expect(p.getByRole("button", { name: "أرسل لي الرمز" })).toBeVisible({ timeout: 20_000 });
    expect(p.url()).toBe(link);
    await signIn(p, email);
    await p.goto(link);
    await askCode(p);
    await typeCode(p, await codeOf(email, 2));
    await own(p, NEW, "سارة أحمد");
    await inside(p, w.companyId);
    // and the owner on the link he copied is told he is in already
    await page.goto(await (async () => { await page.goto(`/${w.companyId}/settings/members`); return invite(w, address("own")); })());
    await expect(page.getByText("أنت عضو في هذه الشركة.")).toBeVisible({ timeout: 20_000 });
    await page.getByRole("link", { name: "ادخل إلى شركتك" }).click();
    await inside(page, w.companyId);
  });

  // ------------------------------------------------------------------ the attacks
  test("attack: an OLD account of the address, with its password and the copied link, does not join by any way; after the owner of the mailbox joined, neither the old password nor an old session opens the company", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("old");
    await account(email, "Former-Pass-1"); // the mailbox was his once
    const link = await invite(w, email);
    const former = client();
    expect((await former.auth.signInWithPassword({ email, password: "Former-Pass-1" })).error).toBeNull();
    const byLink = await former.rpc("member_accept_invite", { p_token: tokenOf(link) });
    expect([byLink.error?.message, byLink.error?.details]).toEqual(["VALIDATION_FAILED", expect.stringContaining("unproved")]);
    const offered = (await former.rpc("my_invitations")).data as { invitations: { member_id: string; proved: boolean }[] };
    expect(offered.invitations[0].proved).toBe(false);
    expect((await former.rpc("member_accept_invitation", { p_member_id: offered.invitations[0].member_id })).error?.message).toBe("VALIDATION_FAILED");
    // he asks for the account's e-mail to become his own, and keeps the link that waits in his mailbox
    const his = address("thief");
    expect((await former.auth.updateUser({ email: his })).error).toBeNull();
    const waiting = hashIn(await newestMail(his));
    // a file of the company, for what he may see of it later
    const logo = `${w.companyId}/logo/${crypto.randomUUID()}.png`;
    const png = () => new Blob([Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==", "base64")], { type: "image/png" });
    expect((await w.owner.storage.from("company-logos").upload(logo, png(), { contentType: "image/png" })).error).toBeNull();
    const p = await visitor(browser);
    await p.goto(link);
    await askCode(p);
    await typeCode(p, await codeOf(email, 3)); // his sign-up, the e-mail change, the code
    await expect(p.getByText("حتى لا يدخل هذه الشركة من كان يعرف القديمة", { exact: false })).toBeVisible({ timeout: 20_000 });
    expect((await former.rpc("my_effective_permissions", { p_company_id: w.companyId })).error?.message).toBe("NOT_A_MEMBER");
    await own(p, NEW, "سارة أحمد");
    await inside(p, w.companyId);
    // the former holder: his password, the session he had open (its token is good for an hour more), and that session renewed
    await refused(email, "Former-Pass-1");
    await works(email, NEW);
    expect((await former.rpc("my_effective_permissions", { p_company_id: w.companyId })).error?.message).toBe("NOT_AUTHENTICATED");
    expect((await former.from("company_members").select("id").eq("company_id", w.companyId)).error?.message).toBe("NOT_AUTHENTICATED");
    // files: the same session reads none and writes none, though the member may (made one who manages the settings, so that only the session is in the way)
    await sql("update public.company_members set role = 'owner', all_branches = true where company_id = $1 and invited_email = $2", [w.companyId, email]);
    const files = (db: SupabaseClient) => db.storage.from("company-logos");
    const live = client();
    expect((await live.auth.signInWithPassword({ email, password: NEW })).error).toBeNull();
    expect((await files(live).list(`${w.companyId}/logo`)).data).toHaveLength(1);
    expect((await files(live).upload(`${w.companyId}/logo/${crypto.randomUUID()}.png`, png(), { contentType: "image/png" })).error).toBeNull();
    expect((await files(former).list(`${w.companyId}/logo`)).data ?? []).toHaveLength(0);
    expect((await files(former).download(logo)).error).not.toBeNull();
    expect((await files(former).upload(`${w.companyId}/logo/${crypto.randomUUID()}.png`, png(), { contentType: "image/png" })).error).not.toBeNull();
    expect((await former.auth.refreshSession()).error).not.toBeNull();
    // the e-mail change he had begun ended with the old password: his link moves nothing
    await client().auth.verifyOtp({ token_hash: waiting, type: "email_change" });
    await works(email, NEW);
    await refused(his, NEW);
    await p.reload();
    await inside(p, w.companyId); // while his own goes on
  });

  test("attack: writes to Supabase Auth that the former holder began before the join and lets go after it: his password, his e-mail, his second factor and a mark on the account change nothing", async ({ page }) => {
    const w = await world(page);
    const email = address("held");
    const his = address("held-thief");
    const former = await account(email, "Former-Pass-1");
    const link = await invite(w, email);
    // a second factor begun and not confirmed, to be confirmed late
    const factor = (await former.auth.mfa.enroll({ factorType: "totp" })).data as { id: string; totp: { secret: string } };
    const challenge = (await former.auth.mfa.challenge({ factorId: factor.id })).data!;
    const code = await freshCode(factor.totp.secret);
    // the invited person: the code of the mailbox
    const real = client();
    await expect.poll(async () => (await real.auth.signInWithOtp({ email, options: { shouldCreateUser: false, emailRedirectTo: new URL("/invite", page.url()).href } })).error, { timeout: 10_000 }).toBeNull();
    expect((await real.auth.verifyOtp({ email, token: await codeOf(email, 2), type: "email" })).error).toBeNull();
    const token = (await former.auth.getSession()).data.session!.access_token;
    const late = {
      password: await held("PUT", "/user", token, { password: "Former-Pass-2" }),
      address: await held("PUT", "/user", token, { email: his }),
      factor: await held("POST", `/factors/${factor.id}/verify`, token, { challenge_id: challenge.id, code }),
      mark: await held("PUT", "/user", token, { data: { mz_password_pending: true, full_name: "former" } }),
    };
    await page.waitForTimeout(500); // each is with Auth, its session looked at
    expect((await real.auth.updateUser({ password: NEW })).error).toBeNull();
    expect((await real.auth.signOut({ scope: "others" })).error).toBeNull();
    expect((await real.rpc("member_accept_invite", { p_token: tokenOf(link) })).error).toBeNull();
    // his session is over for anything new
    expect((await former.auth.updateUser({ password: "Former-Pass-3" })).error).not.toBeNull();
    const answers = { password: await late.password(), address: await late.address(), factor: await late.factor(), mark: await late.mark() };
    // had Auth looked at the session again it would say 403: that it does not is the danger, and the refusals are the database's (a factor's proof is
    // written to the session that is gone, which Auth's own table refuses)
    expect([answers.password.status, answers.address.status], `${answers.password.text} ${answers.address.text}`).toEqual([500, 500]);
    expect(answers.factor.status, answers.factor.text).toBeGreaterThanOrEqual(400);
    expect(answers.mark.status, answers.mark.text).toBe(200);
    for (const p of ["Former-Pass-1", "Former-Pass-2", "Former-Pass-3"]) await refused(email, p);
    const { data } = await real.auth.getUser(); // the session that joined goes on
    expect([data.user?.email, data.user?.new_email, data.user?.factors?.filter((f) => f.status === "verified") ?? []]).toEqual([email, undefined, []]);
    expect((await real.rpc("my_effective_permissions", { p_company_id: w.companyId })).error).toBeNull();
    // and the member himself may change his password at once
    expect((await real.auth.updateUser({ password: "Own-Next-Pass-3" })).error).toBeNull();
    await works(email, "Own-Next-Pass-3");
    expect((await real.rpc("my_effective_permissions", { p_company_id: w.companyId })).error).toBeNull();
  });

  test("attack: a sign-in the former holder of the mailbox began from an e-mail before the join: its code opens nothing after it, nor in the moment of the join; «forgot password» works afterwards", async ({ page }) => {
    const w = await world(page);
    const proved = async (email: string) => {
      const real = client();
      const n = ((await (await fetch(`${MAILBOX}/api/v1/search?query=${encodeURIComponent(`to:"${email}"`)}`)).json()) as { messages: unknown[] }).messages.length;
      await expect.poll(async () => (await real.auth.signInWithOtp({ email, options: { shouldCreateUser: false, emailRedirectTo: new URL("/invite", page.url()).href } })).error, { timeout: 10_000 }).toBeNull();
      expect((await real.auth.verifyOtp({ email, token: await codeOf(email, n + 1), type: "email" })).error).toBeNull();
      return real;
    };
    const email = address("pkce");
    await account(email, "Former-Pass-1");
    const link = await invite(w, email);
    const late = [await begun("/recover", email), await begun("/otp", email)];
    const control = await begun("/recover", email);
    expect((await control()).status).toBe(200); // before the join such a code is a session: that is the danger
    const real = await proved(email);
    expect((await real.auth.updateUser({ password: NEW })).error).toBeNull();
    expect((await real.auth.signOut({ scope: "others" })).error).toBeNull();
    expect((await real.rpc("member_accept_invite", { p_token: tokenOf(link) })).error).toBeNull();
    for (const finish of late) {
      const res = await finish();
      expect([res.status, res.body.access_token], res.body.error_code).toEqual([404, undefined]);
    }
    await works(email, NEW);
    // his own «forgot password», the ordinary way
    const sent = ((await (await fetch(`${MAILBOX}/api/v1/search?query=${encodeURIComponent(`to:"${email}"`)}`)).json()) as { messages: unknown[] }).messages.length;
    const again = client();
    expect((await again.auth.resetPasswordForEmail(email)).error).toBeNull();
    expect((await again.auth.verifyOtp({ token_hash: hashIn(await newestMail(email, sent + 1)), type: "recovery" })).error).toBeNull();
    expect((await again.auth.updateUser({ password: "Own-Next-Pass-3" })).error).toBeNull();
    await works(email, "Own-Next-Pass-3");
    expect((await again.rpc("my_effective_permissions", { p_company_id: w.companyId })).error).toBeNull();

    // exchanged in the very moment of the password, and of the join
    for (let i = 0; i < 4; i++) {
      const mail = address(`pkce-race-${i}`);
      await account(mail, "Former-Pass-1");
      const url = await invite(w, mail);
      const finish = [await begun("/recover", mail), await begun("/otp", mail)];
      const owner = await proved(mail);
      const [set, first] = await Promise.all([owner.auth.updateUser({ password: NEW }), page.waitForTimeout(i * 15).then(finish[0])]);
      expect(set.error).toBeNull();
      let second: Awaited<ReturnType<typeof authPost>> | undefined;
      await expect(async () => { // a session that came in before the password is closed by «others»; the door refuses while there is one
        expect((await owner.auth.signOut({ scope: "others" })).error).toBeNull();
        const [joined, res] = await Promise.all([owner.rpc("member_accept_invite", { p_token: tokenOf(url) }), second ?? finish[1]()]);
        second ??= res;
        expect(joined.error).toBeNull();
      }).toPass({ timeout: 10_000 });
      expect(second!.status).toBe(404); // the new password ended it
      for (const res of [first, second!]) {
        if (!res.body.access_token) continue;
        const his = await fetch(`${SUPABASE_URL}/rest/v1/companies?select=id`, { headers: { apikey: KEY, Authorization: `Bearer ${res.body.access_token}` } });
        expect(his.status).toBe(401);
        expect((await authPost("/token?grant_type=refresh_token", { refresh_token: res.body.refresh_token })).status).toBeGreaterThanOrEqual(400);
      }
      expect(Number((await sql("select count(*) as n from auth.sessions s join auth.users u on u.id = s.user_id where u.email = $1", [mail]))[0].n)).toBe(1);
      await works(mail, NEW);
    }
  });

  test("attack: every word a stranger or a former holder may leave on the account, filled to its limit: longer ones are refused, and the invited person joins with a long name", async ({ page, browser }) => {
    const w = await world(page);
    const LONG = "عبدالرحمن محمد أحمد ".repeat(6).trim().padEnd(120, "ن");
    /** as the database writes and counts it */
    const size = (o: object) => Buffer.byteLength(JSON.stringify(o)) + 2 * Object.keys(o).length - 1;
    /** «x» as long as the rest of the words leaves room for, and the name's own room full */
    const brim = (rest: object, more = 0) => ({ x: "a".repeat(1024 - size({ ...rest, x: "" }) + more), full_name: "a".repeat(510) });
    const stored = async (email: string) => (await sql("select private.metadata_size(raw_user_meta_data - array['full_name', 'mz_password_pending', 'email_verified', 'phone_verified']) as rest, private.metadata_size(raw_user_meta_data -> 'full_name') as name from auth.users where email = $1", [email]))[0];
    const joins = async (link: string, email: string, mails: number) => {
      const p = await visitor(browser);
      await p.goto(link);
      // the stack sends an address one e-mail a second: the page would say that the last one is on its way, and that one is not a code
      await expect.poll(async () => (await sql("select now() > greatest(confirmation_sent_at, recovery_sent_at) + interval '1.5 seconds' as due from auth.users where email = $1", [email]))[0].due, { timeout: 10_000 }).toBe(true);
      await askCode(p);
      await typeCode(p, await codeOf(email, mails));
      await p.getByLabel("اسمك").fill(LONG, { timeout: 20_000 });
      await p.locator("input[name=password]").fill(NEW);
      await p.getByRole("button", { name: "انضم", exact: true }).click();
      await inside(p, w.companyId);
      const session = (await p.context().cookies()).filter((c) => /^sb-.+-auth-token(\.\d+)?$/.test(c.name)).reduce((n, c) => n + c.name.length + c.value.length, 0);
      expect(session).toBeGreaterThan(3_000);
      expect(session).toBeLessThan(14_500); // every room full at once, an address of 40 letters: docs/tasks/T010-invite-flow.md §5.2
      expect((await sql("select raw_user_meta_data ->> 'full_name' as name from auth.users where email = $1", [email]))[0].name).toBe(LONG);
    };

    // a stranger, by a sign-up and by a code asked for with words: no mailbox and no link is needed for either
    const signup = address("brim-signup");
    const own1 = { sub: crypto.randomUUID(), email: signup };
    const up = (data: object) => client().auth.signUp({ email: signup, password: "Thief-Pass-1", options: { data } });
    expect((await up({ x: "a".repeat(8_000) })).error).not.toBeNull();
    expect((await up(brim(own1, 1))).error).not.toBeNull();
    expect((await up({ ...brim(own1), mz_password_pending: true })).error).toBeNull();
    expect(await stored(signup)).toEqual({ rest: 1024, name: 512 });
    const otp = address("brim-otp");
    await expect.poll(async () => (await authPost("/otp", { email: otp, create_user: true, data: brim({ sub: own1.sub, email: otp }) })).status, { timeout: 10_000 }).toBe(200);
    expect(await stored(otp)).toEqual({ rest: 1024, name: 512 });
    for (const email of [signup, otp]) await joins(await invite(w, email), email, 2);

    // a former holder: his words and ten second steps, each name as long as it may be, in signs that take six in the cookie
    const email = address("brim-former");
    // his account was made by a sign-up that was full itself: Supabase Auth keeps a second copy of those words with the identity
    const former = client();
    expect((await former.auth.signUp({ email, password: "Former-Pass-1", options: { data: brim({ sub: own1.sub, email }) } })).error).toBeNull();
    expect((await former.auth.verifyOtp({ token_hash: hashIn(await newestMail(email)), type: "signup" })).error).toBeNull();
    const link = await invite(w, email);
    const { sub, email: kept } = (await former.auth.getUser()).data.user!.user_metadata as { sub: string; email: string };
    for (const word of ["a".repeat(8_000), "<".repeat(200), "\u2028".repeat(200), "😀".repeat(260)]) expect((await former.auth.updateUser({ data: { x: word } })).error).not.toBeNull();
    expect((await former.auth.updateUser({ data: brim({ sub, email: kept }) })).error).toBeNull();
    expect(await stored(email)).toEqual({ rest: 1024, name: 512 });
    expect((await former.auth.mfa.enroll({ factorType: "totp", friendlyName: "\u0001".repeat(17) })).error).not.toBeNull();
    // twenty-four at the same moment: Supabase Auth counts before it writes, so all of them pass its limit of ten; the database's count holds
    const steps = await Promise.all(Array.from({ length: 24 }, (_, i) => former.auth.mfa.enroll({ factorType: "totp", friendlyName: "\u0001".repeat(14) + String.fromCharCode(14 + (i % 18), 14 + Math.floor(i / 18)) })));
    expect(steps.filter((r) => !r.error)).toHaveLength(10);
    expect(Number((await sql("select count(*) as n from auth.mfa_factors f join auth.users u on u.id = f.user_id where u.email = $1", [email]))[0].n)).toBe(10);
    await joins(link, email, 2);
  });

  test("attack: the inviter with the copied link does not join; a code he guesses is refused", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("victim");
    const link = await invite(w, email);
    expect((await w.owner.rpc("member_accept_invite", { p_token: tokenOf(link) })).error?.message).toBe("NOT_FOUND");
    const { data } = await w.owner.rpc("member_invites", { p_company_id: w.companyId });
    const memberId = (data as { invites: { member_id: string }[] }).invites[0].member_id;
    expect((await w.owner.rpc("member_accept_invitation", { p_member_id: memberId })).error?.message).toBe("NOT_FOUND");
    const thief = await visitor(browser);
    await thief.goto(link);
    await askCode(thief);
    await typeCode(thief, "12345678");
    await expect(thief.getByText("الرمز غير صحيح أو انتهت مدته", { exact: false })).toBeVisible({ timeout: 20_000 });
    const p = await visitor(browser);
    await p.waitForTimeout(1500); // the stack's own gap between two e-mails to one address
    await p.goto(link);
    await askCode(p);
    await typeCode(p, await codeOf(email, 2));
    await choose(p, "سارة");
    await inside(p, w.companyId);
    await works(email, PASSWORD);
    await page.goto(`/${w.companyId}/settings/members`);
    await expect(line(page, "أعضاء الشركة", email)).toContainText("سارة");
  });

  test("attack: a stranger signs up first on the PUBLIC page with the invited address; after its owner joined by the invitation the stranger's password is no key", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("planted");
    const link = await invite(w, email);
    await plant(browser, email);
    const p = await visitor(browser);
    await p.waitForTimeout(1500);
    await p.goto(link);
    await askCode(p);
    await typeCode(p, await codeOf(email, 2));
    await choose(p);
    await inside(p, w.companyId);
    await refused(email, "Thief-Pass-1");
    await works(email, PASSWORD);
  });

  test("attack: planted BEFORE the invitation, and its owner presses the link of the stranger's e-mail: he is offered the invitation, chooses his own password, the stranger's is gone", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("before");
    await plant(browser, email);
    const link = await invite(w, email);
    const p = await visitor(browser);
    await p.goto(/href="([^"]+)"/.exec(await newestMail(email))![1].replace(/&amp;/g, "&"));
    await p.getByRole("button", { name: "تأكيد" }).click();
    await p.waitForURL("**/onboarding", { timeout: 20_000 });
    await expect(p.getByRole("heading", { name: `دعوة إلى ${w.company}` })).toBeVisible({ timeout: 20_000 });
    await p.getByRole("button", { name: "انضم", exact: true }).click();
    await expect(p.getByText("كلمة المرور التي كُتبت قبل تأكيده لم تُحفظ", { exact: false })).toBeVisible(); // why he is asked again
    await refused(email, "Thief-Pass-1"); // at once, by the database
    await choose(p);
    await inside(p, w.companyId); // the link he pressed came after the invitation: proof enough
    await refused(email, "Thief-Pass-1");
    await works(email, PASSWORD);
    await p.goto(link);
    await expect(p.getByRole("heading", { name: "قُبلت هذه الدعوة من قبل" })).toBeVisible({ timeout: 20_000 });
  });

  test("attack: an account cannot move its e-mail onto an invited address, even when both mailboxes press the link", async ({ page }) => {
    const w = await world(page);
    const email = address("moved");
    const own = address("mover");
    const thief = await account(own, "Thief-Pass-1");
    const link = await invite(w, email);
    expect((await thief.auth.updateUser({ email })).error).toBeNull(); // asking tells him nothing
    for (const [to, n] of [[own, 2], [email, 1]] as const) {
      const html = await newestMail(to, n);
      await client().auth.verifyOtp({ token_hash: hashIn(html), type: "email_change" });
    }
    await refused(email, "Thief-Pass-1");
    await works(own, "Thief-Pass-1");
    expect((await thief.rpc("member_accept_invite", { p_token: tokenOf(link) })).error?.message).toBe("NOT_FOUND");
  });

  test("a proof lasts an hour: an older code opens no door, and the page asks for a new one", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("hour");
    const db = await account(email);
    const link = await invite(w, email);
    expect((await db.auth.signInWithOtp({ email, options: { shouldCreateUser: false, emailRedirectTo: new URL("/invite", page.url()).href } })).error).toBeNull();
    expect((await db.auth.verifyOtp({ email, token: await codeOf(email, 2), type: "email" })).error).toBeNull();
    expect((await db.auth.updateUser({ password: NEW })).error).toBeNull();
    expect((await db.auth.signOut({ scope: "others" })).error).toBeNull();
    const proved = async () => ((await db.rpc("my_invitations")).data as { invitations: { proved: boolean }[] }).invitations[0].proved;
    expect(await proved()).toBe(true);
    // the invitation is two days old, the code was typed 61 minutes ago: Supabase Auth's own record of it, and a token renewed since
    await sql("update private.member_invite_tokens set issued_at = now() - interval '2 days' where email_hash = encode(extensions.digest($1::text, 'sha256'), 'hex')", [email]);
    await sql("update auth.mfa_amr_claims set updated_at = now() - interval '61 minutes', created_at = now() - interval '61 minutes' where session_id in (select s.id from auth.sessions s join auth.users u on u.id = s.user_id where u.email = $1)", [email]);
    expect((await db.auth.refreshSession()).error).toBeNull();
    expect(await proved()).toBe(false);
    const door = await db.rpc("member_accept_invite", { p_token: tokenOf(link) });
    expect([door.error?.message, door.error?.details]).toEqual(["VALIDATION_FAILED", expect.stringContaining("unproved")]);
    // the page, standing at the password while the proof ran out (here: a link newer than the code)
    const p = await visitor(browser);
    await p.waitForTimeout(1500);
    await p.goto(link);
    await askCode(p);
    await typeCode(p, await codeOf(email, 3));
    await expect(p.getByLabel(FRESH)).toBeVisible({ timeout: 20_000 });
    await sql("update private.member_invite_tokens set issued_at = now() + interval '1 minute' where email_hash = encode(extensions.digest($1::text, 'sha256'), 'hex')", [email]);
    await own(p, "Another-Pass-3", "سارة أحمد");
    await expect(p.getByText("انتهت ساعة الرمز الذي كتبته", { exact: false })).toBeVisible({ timeout: 20_000 });
    await expect(p.getByRole("button", { name: "أرسل لي الرمز" })).toBeVisible();
    await works(email, NEW); // nothing was changed
  });

  test("a stranger who invites an address learns nothing of its account: signed in by a password or a code elsewhere, the list says the same", async ({ page }) => {
    const w = await world(page);
    const email = address("watched");
    const db = await account(email); // before: made under an open invitation its password would not be kept
    await invite(w, email);
    type Row = { invited_email: string };
    const row = async () => ((await w.owner.rpc("member_invites", { p_company_id: w.companyId })).data as { invites: Row[] }).invites.find((i) => i.invited_email === email);
    const before = await row();
    await works(email, PASSWORD);
    expect(await row()).toEqual(before);
    expect((await db.auth.signInWithOtp({ email, options: { shouldCreateUser: false, emailRedirectTo: new URL("/invite", page.url()).href } })).error).toBeNull();
    expect((await db.auth.verifyOtp({ email, token: await codeOf(email, 2), type: "email" })).error).toBeNull();
    await db.rpc("my_invitations");
    expect(await row()).toEqual(before);
  });

  test("a device whose session was closed elsewhere is led to the sign-in page with one sentence, from wherever it stands, and back; an ordinary sign-out closes no other device", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("devices");
    const laptop = await visitor(browser);
    await laptop.goto(await invite(w, email));
    await askCode(laptop);
    await typeCode(laptop, await codeOf(email));
    await choose(laptop);
    await inside(laptop, w.companyId);
    const phone = await visitor(browser);
    await signIn(phone, email);
    // the harder kind of key: with ES256 the app verifies a token by itself, so a dead session looks alive until the API refuses it (with HS256 Supabase Auth is asked every time)
    const { session } = (await (async () => { const db = client(); return db.auth.signInWithPassword({ email, password: PASSWORD }); })()).data;
    expect((JSON.parse(Buffer.from(session!.access_token.split(".")[0], "base64url").toString()) as { alg: string }).alg).toBe(process.env.E2E_KEY_ALG ?? "ES256");
    // signing out of the phone leaves the laptop where it was
    const again = async () => { await phone.context().clearCookies(); await signIn(phone, email); };
    expect((await phone.request.get("/api/alerts/counts?company=" + w.companyId)).status()).not.toBe(401);
    await phone.goto(`/${w.companyId}`);
    await phone.getByRole("button", { name: "اخرج", exact: true }).first().click();
    await expect(phone.getByRole("dialog", { name: "تسجيل الخروج" })).toContainText("تبقى داخلاً على أجهزتك الأخرى");
    await phone.getByRole("button", { name: "اخرج من هذا الجهاز" }).click();
    await phone.waitForURL("**/login**", { timeout: 20_000 });
    await laptop.goto(`/${w.companyId}/sales/invoices`);
    await expect(laptop.getByRole("heading", { level: 1 })).toBeVisible({ timeout: 20_000 });
    expect(new URL(laptop.url()).pathname).toBe(`/${w.companyId}/sales/invoices`);

    const closeAll = async () => { const db = client(); expect((await db.auth.signInWithPassword({ email, password: PASSWORD })).error).toBeNull(); expect((await db.auth.signOut({ scope: "global" })).error).toBeNull(); };
    const said = "أُغلقت جلستك على هذا الجهاز. ادخل من جديد لتكمل.";
    const SESSION = /^sb-.+-auth-token(\.\d+)?$/;
    const cleared = async () => expect((await phone.context().cookies()).filter((c) => SESSION.test(c.name) && c.value !== "")).toHaveLength(0);
    // a page opened, the sign-in page itself, the page that offers a company, the first page, the till's link
    for (const path of [`/${w.companyId}/sales/invoices?q=a`, "/onboarding", "/"]) {
      await again();
      await closeAll();
      await phone.goto(path);
      await expect(phone.getByText(said), path).toBeVisible({ timeout: 20_000 });
      expect(new URL(phone.url()).pathname, path).toBe("/login");
      await cleared();
    }
    await again();
    await closeAll();
    await phone.goto(`/login?next=/${w.companyId}/sales/invoices`);
    await expect(phone.getByRole("button", { name: "ادخل", exact: true })).toBeVisible({ timeout: 20_000 }); // no bouncing back and forth
    // from inside: a press that asks the server leaves the page where it is, with what was typed
    await again();
    await phone.goto(`/${w.companyId}/settings/pos-pin`);
    await phone.getByLabel("الرمز الجديد", { exact: true }).fill("1357");
    await phone.getByLabel("أعد كتابة الرمز الجديد", { exact: true }).fill("1357");
    await closeAll();
    await phone.getByRole("button", { name: "احفظ الرمز" }).click();
    const told = phone.getByRole("dialog", { name: "أُغلقت جلستك على هذا الجهاز" });
    await expect(told).toContainText("لم يُحفظ شيء، وما كتبته باقٍ في هذه الصفحة", { timeout: 20_000 });
    expect(new URL(phone.url()).pathname).toBe(`/${w.companyId}/settings/pos-pin`);
    await told.getByRole("button", { name: "ابقَ في الصفحة" }).click();
    // a page opened with the dead session leads to the sign-in, and he comes back to it
    await phone.goto(`/${w.companyId}/settings/pos-pin`);
    await expect(phone.getByText(said)).toBeVisible({ timeout: 20_000 });
    await cleared();
    await phone.getByLabel("البريد الإلكتروني").fill(email);
    await phone.getByLabel("كلمة المرور").fill(PASSWORD);
    await phone.getByRole("button", { name: "ادخل", exact: true }).click();
    await phone.waitForURL(`**/${w.companyId}/settings/pos-pin`, { timeout: 20_000 });
    // a click inside the app
    await phone.goto(`/${w.companyId}`);
    await expect(phone.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
    await closeAll();
    await phone.locator(`a[href^="/${w.companyId}/"]:visible`).first().click();
    await expect(phone.getByText(said)).toBeVisible({ timeout: 20_000 });
    // an invitation's link needs no session: it is read all the same
    await again();
    await closeAll();
    await phone.goto(await invite(w, address("link")));
    await expect(phone.getByRole("button", { name: "أرسل لي الرمز" })).toBeVisible({ timeout: 20_000 });
    // «sign out of all devices», pressed on the laptop for a phone that was lost
    await again();
    await laptop.context().clearCookies();
    await signIn(laptop, email);
    await laptop.goto(`/${w.companyId}`);
    await laptop.getByRole("button", { name: "اخرج", exact: true }).first().click();
    await laptop.getByRole("button", { name: "اخرج من كل الأجهزة" }).click();
    await laptop.waitForURL("**/login**", { timeout: 20_000 });
    await phone.goto(`/${w.companyId}`);
    await expect(phone.getByText(said)).toBeVisible({ timeout: 20_000 });
    // the same press on a device whose own session is over closes nothing: it says so, and what to do
    await laptop.context().clearCookies();
    await signIn(laptop, email);
    await laptop.goto(`/${w.companyId}`);
    await expect(laptop.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
    await closeAll();
    await again();
    await laptop.getByRole("button", { name: "اخرج", exact: true }).first().click();
    await laptop.getByRole("button", { name: "اخرج من كل الأجهزة" }).click();
    await expect(laptop.getByRole("dialog", { name: "تسجيل الخروج" })).toContainText("لم يُغلق أي جهاز، لأن جلستك على هذا الجهاز انتهت", { timeout: 20_000 });
    expect(new URL(laptop.url()).pathname).toBe(`/${w.companyId}`);
    await phone.goto(`/${w.companyId}`);
    await expect(phone.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
    await laptop.getByRole("button", { name: "اخرج من هذا الجهاز" }).click();
    await laptop.waitForURL("**/login**", { timeout: 20_000 });
    // a session that is alive is not closed by the address alone
    await again();
    await phone.goto(`/auth/closed?next=/${w.companyId}`);
    await expect(phone.getByRole("heading", { name: "صباح الخير" })).toBeVisible({ timeout: 20_000 });
  });

  test("a purchase invoice typed in full on a device whose session was closed elsewhere: nothing typed is lost; signed in again in a new tab, the same press saves it once", async ({ page }) => {
    const w = await world(page);
    const one = async (table: string, where: object) => (await w.owner.from(table).select("*").eq("company_id", w.companyId).match(where as Record<string, unknown>).limit(1).single()).data as Record<string, string>;
    const [wh, piece, list] = [await one("warehouses", { kind: "normal" }), await one("units", { name_ar: "حبة" }), await one("price_lists", { is_default: true })];
    expect((await w.owner.rpc("item_upsert", { p_company_id: w.companyId, p_item: { code: "RICE1", name_ar: "أرز النيل", kind: "stock", base_unit_id: piece.id, price_currency: "SDG", track_batches: false, is_weighed: false,
      units: [{ unit_id: piece.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: piece.id, price: 5000 }] } })).error).toBeNull();
    expect((await w.owner.rpc("supplier_upsert", { p_company_id: w.companyId, p_supplier: { name: "مورد الخرطوم", currency: "SDG" } })).error).toBeNull();
    expect(wh.id).toBeTruthy();
    await page.goto(`/${w.companyId}/purchases/invoices/new`);
    await pickOption(selectField(page, "المورد"), "مورد الخرطوم");
    const picker = page.getByRole("combobox", { name: "ابحث عن صنف أو امسح الباركود" });
    await picker.fill("RICE1");
    await picker.press("Enter");
    const price = page.getByLabel("سعر شراء أرز النيل");
    await price.fill("2500");
    // closed elsewhere: asked of who joined within the week, so the owner counts as one here
    await sql("update public.company_members set accepted_at = now(), first_seen_at = now() where company_id = $1", [w.companyId]);
    const elsewhere = client();
    expect((await elsewhere.auth.signInWithPassword({ email: w.ownerEmail, password: PASSWORD })).error).toBeNull();
    expect((await elsewhere.auth.signOut({ scope: "global" })).error).toBeNull();
    await page.getByRole("button", { name: "رحّل الفاتورة" }).click();
    const told = page.getByRole("dialog", { name: "أُغلقت جلستك على هذا الجهاز" });
    await expect(told).toBeVisible({ timeout: 20_000 });
    expect(new URL(page.url()).pathname).toBe(`/${w.companyId}/purchases/invoices/new`);
    await expect(price).toHaveValue(/^2,?500/);
    const [tab] = await Promise.all([page.context().waitForEvent("page"), told.getByRole("button", { name: "ادخل في نافذة جديدة" }).click()]);
    await expect(tab.getByText("أُغلقت جلستك على هذا الجهاز. ادخل من جديد لتكمل.")).toBeVisible({ timeout: 20_000 });
    await tab.getByLabel("البريد الإلكتروني").fill(w.ownerEmail);
    await tab.getByLabel("كلمة المرور").fill(PASSWORD);
    await tab.getByRole("button", { name: "ادخل", exact: true }).click();
    await inside(tab, w.companyId);
    await tab.close();
    await page.bringToFront();
    await page.evaluate(() => window.dispatchEvent(new Event("focus")));
    await page.getByRole("dialog", { name: "دخلت من جديد" }).getByRole("button", { name: "أكمل" }).click({ timeout: 20_000 });
    await expect(price).toHaveValue(/^2,?500/);
    await expect(selectField(page, "المورد")).toHaveValue(/مورد الخرطوم/);
    await page.getByRole("button", { name: "رحّل الفاتورة" }).click();
    await expect(page.getByTestId("purchase-posted")).toBeVisible({ timeout: 30_000 });
    const db = client();
    expect((await db.auth.signInWithPassword({ email: w.ownerEmail, password: PASSWORD })).error).toBeNull();
    expect((await db.from("purchase_invoices").select("status,total").eq("company_id", w.companyId)).data).toEqual([{ status: "posted", total: 2500 }]);
  });

  test("the last act cut half way: the password is changed, the other sessions could not be closed; he is told so, and the next press joins without asking for a password again", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("half");
    await account(email);
    const p = await visitor(browser);
    await p.goto(await invite(w, email));
    await askCode(p);
    await typeCode(p, await codeOf(email, 2));
    await p.route("**/auth/v1/logout**", (route) => route.request().method() === "OPTIONS" ? route.fallback() : route.fulfill({ status: 500, headers: { "access-control-allow-origin": "*" }, contentType: "application/json", body: "{}" }));
    await own(p, NEW, "سارة أحمد");
    await expect(p.getByTestId("refused")).toContainText("تغيّرت كلمة مرورك", { timeout: 30_000 });
    await expect(p.getByLabel(FRESH)).toHaveCount(0);
    await p.unroute("**/auth/v1/logout**");
    await p.getByRole("button", { name: "انضم", exact: true }).click();
    await inside(p, w.companyId);
    await works(email, NEW);
  });

  test("invited and cancelled again and again: five e-mails to one address in a day, and no more", async ({ page }) => {
    const w = await world(page);
    const email = address("churn");
    for (let i = 0; i < 6; i++) {
      await page.goto(`/${w.companyId}/settings/members`);
      await invite(w, email);
      const { data } = await w.owner.rpc("member_invites", { p_company_id: w.companyId });
      const id = (data as { invites: { member_id: string; invited_email: string }[] }).invites.find((x) => x.invited_email === email)!.member_id;
      expect((await w.owner.rpc("member_invite_cancel", { p_company_id: w.companyId, p_member_id: id })).error).toBeNull();
    }
    await expect(page.getByTestId("invite-link")).toContainText("بلغ هذا البريد حد رسائل الدعوة اليوم");
    expect(outbox.filter((m) => m.to.includes(email))).toHaveLength(5);
  });

  // ------------------------------------------------------------------ finding the way back
  test("a step that was cut: the page reloaded at the code; the code used and the tab lost, then the same link in another browser; the inviter's progress never goes back", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("cut");
    const p = await visitor(browser);
    const link = await invite(w, email);
    await p.goto(link);
    await askCode(p);
    await p.reload();
    await expect(p.getByLabel(CODE)).toBeVisible({ timeout: 20_000 });
    await progress(w, email, "طلب الرمز");
    await typeCode(p, await codeOf(email));
    await expect(p.getByLabel("اسمك")).toBeVisible({ timeout: 20_000 });
    await progress(w, email, "أكّد بريده");
    await p.reload();
    await expect(p.getByLabel("اسمك")).toBeVisible({ timeout: 20_000 }); // proved already: no second code
    await p.context().close();
    // the same state in a database where the trigger on auth.users is not there: Supabase's own random password is still on the account
    await sql("update auth.users set encrypted_password = extensions.crypt(gen_random_uuid()::text, extensions.gen_salt('bf')) where email = $1", [email]);
    const q = await visitor(browser);
    await q.goto(link);
    await askCode(q);
    await typeCode(q, await codeOf(email, 2));
    await choose(q); // a password he never chose is no password
    await inside(q, w.companyId);
    await works(email, PASSWORD);
  });

  test("cancelled while he is at the code: said; invited again, he joins and chooses his password, he is never asked for one nobody knows", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("again");
    const p = await visitor(browser);
    await p.goto(await invite(w, email));
    await askCode(p);
    await page.goto(`/${w.companyId}/settings/members`);
    await line(page, "الدعوات", email).getByRole("button", { name: "ألغِ الدعوة" }).click();
    await line(page, "الدعوات", email).getByRole("button", { name: "ألغِ الدعوة", exact: true }).click();
    await expect(page.getByText("أُلغيت الدعوة.")).toBeVisible({ timeout: 20_000 });
    await typeCode(p, await codeOf(email));
    await expect(p.getByRole("heading", { name: "ألغى مدير الشركة هذه الدعوة" })).toBeVisible({ timeout: 20_000 });
    await p.waitForTimeout(1100); // Supabase writes a code's time in whole seconds: one typed in the very second of the new link would count for it
    await p.goto(await invite(w, email));
    await askCode(p); // the code of before the new link is an old proof
    await typeCode(p, await codeOf(email, 2));
    await choose(p);
    await inside(p, w.companyId);
    await works(email, PASSWORD);
  });

  test("signed in by a password without a company: the invitation is offered beside «create my company», and joined by a code; two invitations, one cancelled meanwhile", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("offer");
    await account(email);
    const p = await visitor(browser);
    await signIn(p, email);
    await p.waitForURL("**/onboarding", { timeout: 20_000 });
    await expect(p.locator("input[name=branchName]")).toBeAttached({ timeout: 20_000 }); // nobody invited him yet
    await invite(w, email);
    const second = await world(await visitor(browser));
    await invite(second, email);
    await p.goto("/");
    await expect(p.getByRole("heading", { name: `دعوة إلى ${w.company}` })).toBeVisible({ timeout: 20_000 });
    await expect(p.getByText(w.ownerEmail)).toBeVisible(); // who sent it, by his own address
    await p.getByRole("button", { name: "أنشئ شركتي" }).click();
    await expect(p.locator("input[name=branchName]")).toBeAttached({ timeout: 20_000 });
    await p.goto("/onboarding");
    const card = (company: string) => p.getByRole("heading", { name: `دعوة إلى ${company}` }).locator("xpath=ancestor::header/..");
    await card(second.company).getByRole("button").click();
    await expect(p.getByLabel(CODE)).toBeVisible({ timeout: 20_000 });
    // cancelled while he looks for the code
    await line(second.page, "الدعوات", email).getByRole("button", { name: "ألغِ الدعوة" }).click();
    await line(second.page, "الدعوات", email).getByRole("button", { name: "ألغِ الدعوة", exact: true }).click();
    await expect(second.page.getByText("أُلغيت الدعوة.")).toBeVisible({ timeout: 20_000 });
    await expect(p.getByRole("button", { name: /أعد إرسال الرمز بعد \d+ ثانية/ })).toBeDisabled(); // the wait is counted here too
    await typeCode(p, await codeOf(email, 2));
    await expect(p.getByTestId("own-gone")).toContainText(second.company, { timeout: 20_000 }); // named, in its own place
    await p.getByRole("button", { name: `انضم إلى ${w.company}` }).click(); // proved now: no second code
    await own(p, NEW, "سارة أحمد");
    await inside(p, w.companyId);
    await works(email, NEW);
  });

  test("the offer: an invitation cancelled before he presses is said at once, and no code is sent for it", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("late");
    await account(email);
    await invite(w, email);
    const p = await visitor(browser);
    await signIn(p, email);
    await expect(p.getByRole("button", { name: "أرسل لي رمزاً لأنضم" })).toBeVisible({ timeout: 20_000 });
    let asked = 0;
    p.on("request", (q) => { if (q.url().includes("/auth/v1/otp")) asked += 1; });
    await line(page, "الدعوات", email).getByRole("button", { name: "ألغِ الدعوة" }).click();
    await line(page, "الدعوات", email).getByRole("button", { name: "ألغِ الدعوة", exact: true }).click();
    await expect(page.getByText("أُلغيت الدعوة.")).toBeVisible({ timeout: 20_000 });
    await p.getByRole("button", { name: "أرسل لي رمزاً لأنضم" }).click();
    await expect(p.getByTestId("own-gone")).toContainText(w.company, { timeout: 20_000 });
    await expect(p.getByRole("heading", { name: "لا دعوة مفتوحة لبريدك" })).toBeVisible();
    await expect(p.getByRole("button", { name: "أنشئ شركتي" })).toBeEnabled(); // the way on
    expect(asked).toBe(0);
  });

  test("the project's e-mails are at their limit: the page says that no code was sent, and the invitation waits", async ({ page, browser }) => {
    const w = await world(page);
    const p = await visitor(browser);
    await p.goto(await invite(w, address("limit")));
    await p.route("**/auth/v1/otp**", (route) => route.request().method() === "OPTIONS" ? route.fallback() : route.fulfill({ status: 429, headers: { "access-control-allow-origin": "*" },
      contentType: "application/json", body: JSON.stringify({ code: "over_email_send_rate_limit", error_code: "over_email_send_rate_limit", msg: "email rate limit exceeded", message: "email rate limit exceeded" }) }));
    await p.getByRole("button", { name: "أرسل لي الرمز" }).click();
    await expect(p.getByTestId("refused")).toContainText("لم يُرسل الرمز: بلغت الرسائل حدها في هذه الساعة", { timeout: 20_000 });
    await expect(p.getByTestId("refused")).toBeFocused();
    await expect(p.getByLabel(CODE)).toHaveCount(0);
    await p.unroute("**/auth/v1/otp**");
    await askCode(p); // the same button, later
  });

  test("the address had its invitation e-mails of the day: the link is given, the list says to send it by hand, and «resend» does not kill it", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("full");
    await sql(`insert into private.member_invite_tokens (token_hash, company_id, member_id, issued_by, email_hash, result, closed_at, mail_at)
      select encode(extensions.digest(gen_random_uuid()::text, 'sha256'), 'hex'), $1, gen_random_uuid(), (select id from auth.users where email = $2), encode(extensions.digest($3::text, 'sha256'), 'hex'), 'replaced', now(), now()
        from generate_series(1, 5)`, [w.companyId, w.ownerEmail, email]);
    const link = await invite(w, email);
    await expect(page.getByTestId("invite-link")).toContainText("بلغ هذا البريد حد رسائل الدعوة اليوم");
    expect(outbox.filter((m) => m.to.includes(email))).toHaveLength(0);
    await page.reload();
    const row = line(page, "الدعوات", email);
    await expect(row).toContainText("أرسل الرابط بنفسك");
    await row.getByRole("button", { name: "أعد الإرسال" }).click();
    await row.getByRole("button", { name: "أعد الإرسال", exact: true }).click();
    await expect(notices(page, "error")).toContainText("والرابط الذي عندك يعمل", { timeout: 20_000 });
    const p = await visitor(browser);
    await p.goto(link);
    await expect(p.getByRole("button", { name: "أرسل لي الرمز" })).toBeVisible({ timeout: 20_000 });
  });

  test("/invite without a link: a way to sign in and see one's invitations", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("nolink");
    await account(email);
    await invite(w, email);
    const p = await visitor(browser);
    await p.goto("/invite");
    await p.getByRole("link", { name: "ادخل لترى دعواتك" }).click();
    await p.waitForURL("**/login?next=%2Finvite", { timeout: 20_000 }).catch(() => p.waitForURL("**/login?next=/invite", { timeout: 5_000 }));
    await p.getByLabel("البريد الإلكتروني").fill(email);
    await p.getByLabel("كلمة المرور").fill(PASSWORD);
    await p.getByRole("button", { name: "ادخل", exact: true }).click();
    await p.getByRole("button", { name: "أرسل لي رمزاً لأنضم" }).click({ timeout: 20_000 });
    await typeCode(p, await codeOf(email, 2));
    await own(p, NEW, "سارة أحمد");
    await inside(p, w.companyId);
  });

  test("the inviter on a phone: the answer to «send» and to «resend» appears where he pressed, in view and focused, and the link stays there to be copied", async ({ browser }) => {
    const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
    const phone = await ctx.newPage();
    const w = await world(phone);
    const answered = async () => {
      const card = phone.getByTestId("arrival").filter({ has: phone.getByTestId("invite-link") });
      await expect(card).toBeFocused({ timeout: 20_000 });
      await expect(phone.getByTestId("invite-link").getByRole("heading")).toBeInViewport();
      await expect(phone.getByRole("button", { name: "انسخ الرابط" })).toBeInViewport();
      expect(await phone.evaluate(() => document.documentElement.scrollWidth - 390)).toBe(0); // nothing wider than the phone
    };
    const email = address("a-long-address-of-a-phone-user");
    await invite(w, email);
    await answered();
    // no connection: said at once, nothing goes out later by itself, and the last link stays to be copied
    await ctx.setOffline(true);
    const lost = address("lost");
    await phone.getByRole("button", { name: "ادعُ مستخدماً" }).click();
    await expect(phone.getByLabel("البريد الإلكتروني")).toBeFocused();
    await phone.getByLabel("البريد الإلكتروني").fill(lost);
    await phone.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
    await phone.getByRole("button", { name: "أرسل الدعوة" }).click();
    await expect(notices(phone, "error").filter({ hasText: "تعذّر الاتصال" })).toBeVisible({ timeout: 5_000 });
    await expect(phone.getByTestId("invite-link")).toContainText(email);
    await ctx.setOffline(false);
    await phone.waitForTimeout(2000);
    await phone.reload();
    await expect(line(phone, "الدعوات", email)).toBeVisible({ timeout: 20_000 });
    await expect(line(phone, "الدعوات", lost)).toHaveCount(0);
    // the same address again: what it is, and what to press
    await phone.getByLabel("البريد الإلكتروني").fill(email);
    await phone.getByRole("checkbox", { name: "الفرع الرئيسي" }).check();
    await phone.getByRole("button", { name: "أرسل الدعوة" }).click();
    await expect(phone.getByRole("alert").filter({ hasText: "هذا البريد مدعو من قبل" })).toHaveCount(1, { timeout: 20_000 }); // said once, where he corrects it
    await expect(phone.getByLabel("البريد الإلكتروني")).toBeFocused();
    for (let i = 0; i < 3; i++) await invite(w, address(`more${i}`));
    const row = line(phone, "الدعوات", email);
    await row.getByRole("button", { name: "أعد الإرسال" }).click();
    await row.getByRole("button", { name: "أعد الإرسال", exact: true }).click();
    await expect(row.getByTestId("invite-link")).toContainText("أُرسلت الدعوة برابط جديد", { timeout: 20_000 });
    await answered();
    await ctx.close();
  });

  test("dead links say why: replaced, cancelled, expired, unknown; a link of the earlier shape still opens", async ({ page, browser }) => {
    const w = await world(page);
    const email = address("dead");
    const first = await invite(w, email);
    const p = await visitor(browser);
    // sent again: a new link and a new e-mail
    await line(page, "الدعوات", email).getByRole("button", { name: "أعد الإرسال" }).click();
    await line(page, "الدعوات", email).getByRole("button", { name: "أعد الإرسال", exact: true }).click();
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
    await expect(p.getByRole("button", { name: "أرسل لي الرمز" })).toBeVisible({ timeout: 20_000 });
    expect(p.url()).toBe(second);
    // seven days pass
    await sql("update public.company_members set invite_expires_at = now() - interval '1 minute' where company_id = $1 and invited_email = $2", [w.companyId, email]);
    await p.reload();
    await expect(p.getByRole("heading", { name: "انتهت صلاحية هذه الدعوة" })).toBeVisible({ timeout: 20_000 });
    await progress(w, email, "انتهت");
    await line(page, "الدعوات", email).getByRole("button", { name: "ألغِ الدعوة" }).click();
    await line(page, "الدعوات", email).getByRole("button", { name: "ألغِ الدعوة", exact: true }).click();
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
    await askCode(p);
    await typeCode(p, await codeOf(email));
    await choose(p);
    await inside(p, w.companyId);
  });
});
