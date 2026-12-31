import { createServer, request as forward } from "node:http";
import type { AddressInfo } from "node:net";
import { createChunks, stringFromBase64URL, stringToBase64URL } from "@supabase/ssr";
import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { BrowserContext, Locator, Page, Request, Route } from "@playwright/test";
import { hydrated } from "./hydration";
import { pickOption, selectField } from "./search-select";
import { dbSkipReason, probeSupabase, SUPABASE_URL } from "./support";

// PX-1: a session that really ended while a form is open. Not cleared cookies: the browser still holds the session, its token has run out, and Supabase Auth REFUSES
// the renewal (the session was closed by «sign out of all devices»). The press is refused, and the page and what was typed in it stay.
const KEY = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "";
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const testEmail = () => (process.env.E2E_EMAIL ?? "e2e@mizan.test").replace("@", `+e2e-end${stamp()}@`);
const AUTH = /^sb-.+-auth-token(\.\d+)?$/;
const CLOSED = "أُغلقت جلستك على هذا الجهاز";

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => { skipReason = dbSkipReason(await probeSupabase()); });
test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};
const signedIn = async (email: string): Promise<SupabaseClient> => {
  const db = createClient(SUPABASE_URL, KEY, { auth: { persistSession: false } });
  expect((await db.auth.signInWithPassword({ email, password: PASSWORD })).error, "sign-in").toBeNull();
  return db;
};
async function enter(page: Page, email: string) {
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "ادخل", exact: true }).click();
  await page.waitForURL((u) => u.pathname !== "/login", { timeout: 20_000 });
}

type World = { email: string; companyId: string };
async function world(page: Page): Promise<World> {
  const email = testEmail();
  const db = createClient(SUPABASE_URL, KEY, { auth: { persistSession: false } });
  expect((await db.auth.signUp({ email, password: PASSWORD })).error, "sign-up").toBeNull();
  const made = must(await db.rpc("onboarding_create_company", { p_payload: { request_id: crypto.randomUUID(), name: "بقالة النيل", branch_name: "الفرع الرئيسي", activity_type: "supermarket", tax_enabled: false } }), "company") as { company_id: string };
  const one = async (table: string, where: Record<string, unknown>) => must(await db.from(table).select("id").eq("company_id", made.company_id).match(where).single(), table) as { id: string };
  const [unit, list] = [await one("units", { name_ar: "حبة" }), await one("price_lists", { is_default: true })];
  must(await db.rpc("item_upsert", { p_company_id: made.company_id, p_item: { code: "RICE1", name_ar: "أرز النيل", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }] } }), "item");
  must(await db.rpc("supplier_upsert", { p_company_id: made.company_id, p_supplier: { name: "مورد الخرطوم", currency: "SDG" } }), "supplier");
  await page.goto("/login");
  await enter(page, email);
  return { email, companyId: made.company_id };
}

const quiet = (route: Route) => (route.request().method() === "GET" && !route.request().url().includes("/_next/") ? route.abort() : route.continue());
const held = async (context: BrowserContext) => (await context.cookies()).filter((c) => AUTH.test(c.name) && c.value !== "").sort((a, b) => a.name.localeCompare(b.name, "en", { numeric: true }));
/**
 * The session is closed at Supabase Auth, and its hour has passed on this browser: `expires_at` is what the clients read to decide on a renewal, and the refresh token
 * beside it is the browser's own. The renewal that follows is asked of the real server, and refused by it.
 */
async function endSession(page: Page, email: string) {
  expect((await (await signedIn(email)).auth.signOut({ scope: "global" })).error, "sign-out everywhere").toBeNull();
  const cookies = await held(page.context());
  const session = JSON.parse(stringFromBase64URL(cookies.map((c) => c.value).join("").replace(/^base64-/, ""))) as { refresh_token: string; expires_at: number };
  const refused = await fetch(`${SUPABASE_URL}/auth/v1/token?grant_type=refresh_token`, { method: "POST", headers: { apikey: KEY, "content-type": "application/json" }, body: JSON.stringify({ refresh_token: session.refresh_token }) });
  expect(refused.status, "Supabase Auth refuses the renewal").toBe(400);
  session.expires_at = Math.floor(Date.now() / 1000) - 60;
  const { domain, path, httpOnly, secure, sameSite, expires } = cookies[0];
  await page.context().clearCookies({ name: AUTH });
  await page.context().addCookies(createChunks(cookies[0].name.replace(/\.\d+$/, ""), `base64-${stringToBase64URL(JSON.stringify(session))}`).map((c) => ({ ...c, domain, path, httpOnly, secure, sameSite, expires })));
}

/** The press on a page whose session ended: refused, the page and its content stay, and the dead session leaves the browser without the page being left. */
async function pressRefused(page: Page, button: Locator) {
  // the page's own requests in the background (the alerts' count, pages fetched ahead) end a dead session too: here the press comes first
  const isPress = (r: Request) => r.method() === "POST" && "next-action" in r.headers();
  const [request] = await Promise.all([page.waitForRequest(isPress), button.click()]);
  await page.unroute("**/*", quiet);
  // the press itself carried the dead session: nothing had cleared it before
  expect((await request.allHeaders()).cookie).toMatch(/sb-[^=]+-auth-token/);
  const answer = (await request.response())!;
  const headers = await answer.allHeaders();
  expect.soft([answer.status(), headers["x-mz-closed"], headers["set-cookie"], headers["x-action-revalidated"]]).toEqual([200, "1", undefined, undefined]);
  expect.soft(await answer.text()).toContain("NOT_AUTHENTICATED");
  const told = page.getByRole("dialog", { name: CLOSED });
  await expect(told).toBeVisible({ timeout: 20_000 });
  await expect(page.getByText("لا تملك صلاحية")).toHaveCount(0);
  await expect.poll(async () => (await held(page.context())).length, { message: "the dead session is cleared while the page stays" }).toBe(0);
  return told;
}
/** The dialog's own way: a new tab, the sign-in, back to the page. */
async function signInAgain(page: Page, told: Locator, email: string) {
  const [tab] = await Promise.all([page.context().waitForEvent("page"), told.getByRole("button", { name: "ادخل في نافذة جديدة" }).click()]);
  await expect(tab.getByText(`${CLOSED}. ادخل من جديد لتكمل.`)).toBeVisible({ timeout: 20_000 });
  await enter(tab, email);
  await tab.close();
  await page.bringToFront();
  await page.evaluate(() => window.dispatchEvent(new Event("focus")));
  await page.getByRole("dialog", { name: "دخلت من جديد" }).getByRole("button", { name: "أكمل" }).click({ timeout: 20_000 });
}

test("the supplier form: a renewal refused during the press keeps the page and what was typed; signed in again in the dialog's tab, the same press saves once", async ({ page }) => {
  const w = await world(page);
  await page.goto(`/${w.companyId}/purchases/suppliers/new`);
  const name = page.getByRole("textbox", { name: /^الاسم/ }).first();
  const save = page.getByRole("button", { name: "احفظ المورد" });
  await hydrated(save);
  await name.fill("مورد أم درمان");
  await page.route("**/*", quiet);
  await endSession(page, w.email);
  const told = await pressRefused(page, save);
  await expect(name).toHaveValue("مورد أم درمان");
  const suppliers = async () => (must(await (await signedIn(w.email)).from("suppliers").select("name").eq("company_id", w.companyId), "suppliers") as { name: string }[]).filter((s) => s.name === "مورد أم درمان").length;
  expect(await suppliers(), "the refused press wrote nothing").toBe(0);
  // what the dialog says is true whatever an earlier press did
  await expect(told).toContainText("ما كتبته باقٍ في هذه الصفحة");
  await expect(told).not.toContainText("لم يُحفظ شيء");
  await signInAgain(page, told, w.email);
  await expect(name).toHaveValue("مورد أم درمان");
  await save.click();
  await expect.poll(suppliers, { timeout: 20_000 }).toBe(1);
});

test("the purchase form, with its draft: the same; pressed again before the sign-in it is refused again, and after it the invoice is posted once", async ({ page }) => {
  const w = await world(page);
  await page.goto(`/${w.companyId}/purchases/invoices/new`);
  await pickOption(selectField(page, "المورد"), "مورد الخرطوم");
  const picker = page.getByRole("combobox", { name: "ابحث عن صنف أو امسح الباركود" });
  await picker.fill("RICE1");
  await picker.press("Enter");
  const price = page.getByLabel("سعر شراء أرز النيل");
  await price.fill("2500");
  await page.route("**/*", quiet);
  await endSession(page, w.email);
  let told = await pressRefused(page, page.getByRole("button", { name: "احفظ كمسودة" }));
  await expect(price).toHaveValue(/^2,?500/);
  await told.getByRole("button", { name: "ابقَ في الصفحة" }).click();
  const post = page.getByRole("button", { name: "رحّل الفاتورة" });
  await post.click();
  told = page.getByRole("dialog", { name: CLOSED });
  await expect(told).toBeVisible({ timeout: 20_000 });
  await signInAgain(page, told, w.email);
  await expect(price).toHaveValue(/^2,?500/);
  await expect(selectField(page, "المورد")).toHaveValue(/مورد الخرطوم/);
  await post.click();
  await expect(page.getByTestId("purchase-posted")).toBeVisible({ timeout: 30_000 });
  expect((await (await signedIn(w.email)).from("purchase_invoices").select("status,total").eq("company_id", w.companyId)).data).toEqual([{ status: "posted", total: 2500 }]);
});

test("everything that is not a pressed form ends as before: a page, a page fetched by the app, the till's upload and an API route", async ({ page, playwright, baseURL }) => {
  const w = await world(page);
  const path = `/${w.companyId}/purchases/suppliers`;
  await page.goto(path);
  await expect(page.getByRole("heading", { level: 1 })).toBeVisible({ timeout: 20_000 });
  await endSession(page, w.email);
  const cookie = (await held(page.context())).map((c) => `${c.name}=${c.value}`).join("; ");
  const ask = async (to: string, method: "GET" | "POST", headers: Record<string, string>) => {
    const db = await playwright.request.newContext({ baseURL }); // no jar: each request brings the dead session itself
    const res = await db.fetch(to, { method, headers: { cookie, ...headers }, data: method === "POST" ? "[]" : undefined, maxRedirects: 0 });
    const set = res.headersArray().filter((h) => h.name.toLowerCase() === "set-cookie").map((h) => h.value);
    const out = { status: res.status(), to: res.headers().location?.replace(/^https?:\/\/[^/]+/, ""), closed: res.headers()["x-mz-closed"], cleared: set.some((c) => /^sb-[^=]+-auth-token[^=]*=;/.test(c)), marked: set.some((c) => c.startsWith("mz_closed=1")) };
    await db.dispose();
    return out;
  };
  const gone = { closed: undefined, cleared: true, marked: true };
  const login = (next: string) => `/login?closed=1&next=${encodeURIComponent(next)}`;
  expect(await ask(path, "GET", { accept: "text/html" })).toEqual({ ...gone, status: 307, to: login(path) });
  const rsc = await ask(path, "GET", { rsc: "1" });
  expect({ ...rsc, to: rsc.to?.startsWith("/login?closed=1") }).toEqual({ ...gone, status: 307, to: true });
  const till = "/pos/11111111-1111-4111-8111-111111111111";
  expect(await ask(till, "POST", { "next-action": "0".repeat(42), "content-type": "text/plain;charset=UTF-8" })).toEqual({ ...gone, status: 307, to: login(till) });
  expect(await ask("/api/pos/session", "GET", {})).toEqual({ ...gone, status: 401, to: undefined });
  expect(await ask(`/api/alerts/counts?company=${w.companyId}`, "GET", {})).toEqual({ ...gone, status: 401, to: undefined });
  // the app's own fetch of a page, by a click
  await page.getByRole("main").locator(`a[href*="/purchases/suppliers/"]`).first().click();
  await expect(page.getByText(`${CLOSED}. ادخل من جديد لتكمل.`)).toBeVisible({ timeout: 20_000 });
  expect(new URL(page.url()).pathname).toBe("/login");
  expect(await held(page.context())).toHaveLength(0);
});

test("the dialog's own question is answered late, after the sign-in in its tab: the new session stays", async ({ browser, baseURL }) => {
  // a slow line: a proxy that holds the first answer about the session until the test lets it go (the browser itself applies its cookies, or not)
  let [asked, letGo] = [0, () => {}];
  const free = new Promise<void>((r) => { letGo = r; });
  const line = createServer((req, res) => {
    const hold = req.url!.endsWith("/api/pos/session") && ++asked === 1;
    const on = forward(req.url!, { method: req.method, headers: req.headers, agent: false }, (from) => void (hold ? free : Promise.resolve()).then(() => { res.writeHead(from.statusCode!, from.headers); from.pipe(res); }));
    on.on("error", () => res.destroy());
    res.on("error", () => {});
    req.pipe(on);
  });
  await new Promise<void>((r) => line.listen(0, "127.0.0.1", () => r()));
  const context = await browser.newContext({ baseURL, proxy: { server: `http://127.0.0.1:${(line.address() as AddressInfo).port}` } });
  try {
    const page = await context.newPage();
    const w = await world(page);
    await page.goto(`/${w.companyId}/purchases/suppliers/new`);
    const save = page.getByRole("button", { name: "احفظ المورد" });
    await hydrated(save);
    await page.getByRole("textbox", { name: /^الاسم/ }).first().fill("مورد أم درمان");
    await page.route("**/*", quiet);
    await endSession(page, w.email);
    await Promise.all([page.waitForRequest((r) => r.method() === "POST" && "next-action" in r.headers()), save.click()]);
    await page.unroute("**/*", quiet);
    const told = page.getByRole("dialog", { name: CLOSED });
    await expect(told).toBeVisible({ timeout: 20_000 });
    await expect.poll(() => asked).toBe(1);
    const [tab] = await Promise.all([context.waitForEvent("page"), told.getByRole("button", { name: "ادخل في نافذة جديدة" }).click()]);
    await enter(tab, w.email);
    expect((await held(context)).length).toBeGreaterThan(0);
    letGo();
    await page.waitForTimeout(1_000); // time for the late answer to arrive, if anybody still waits for it
    expect((await held(context)).length, "the new session was not taken by the late answer").toBeGreaterThan(0);
    await tab.goto(`/${w.companyId}/purchases/suppliers`);
    expect(new URL(tab.url()).pathname).toBe(`/${w.companyId}/purchases/suppliers`);
  } finally {
    letGo();
    await context.close();
    line.closeAllConnections();
    line.close();
  }
});

test("a press refused, and the page drawn again without a session (Supabase Auth answered with no JSON): the dialog says that what was typed may be gone", async ({ page }) => {
  // the stack's Auth cannot be made to answer so: the answer that Next sends then is written here, on the sample page
  await page.route("**/design/supplier-payment", (route) => (route.request().method() !== "POST" ? route.continue()
    : route.fulfill({ status: 200, headers: { "content-type": "text/x-component", "x-action-revalidated": "1" }, body: '0:{"a":"$@1","f":"","b":"x"}\n1:{"ok":false,"code":"NOT_AUTHENTICATED"}\n' })));
  await page.goto("/design/supplier-payment");
  await page.getByLabel(/^المبلغ/).fill("1000");
  const pay = page.getByRole("button", { name: "سدّد", exact: true });
  await hydrated(pay);
  await pay.click();
  const told = page.getByRole("dialog", { name: CLOSED });
  await expect(told).toContainText("فقد يكون ما كتبته ضاع منها", { timeout: 20_000 });
  await expect(told).not.toContainText("ما كتبته باقٍ");
  await expect(told.getByRole("button", { name: "ادخل في نافذة جديدة" })).toBeVisible();
});
