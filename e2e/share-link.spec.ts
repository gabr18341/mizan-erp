import { spawn } from "node:child_process";
import type { ChildProcess } from "node:child_process";
import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { expect, test } from "@playwright/test";
import type { Page } from "@playwright/test";
import { SUPABASE_URL, dbSkipReason, probeSupabase } from "./support";

// A public share link (/share/[token]) opened by a visitor with no session, in a PRODUCTION build (the webServer's `pnpm build`), against a
// real database (CI: local stack). Since the feature shipped, every open logged `rpc failed { code: '', status: 0 }` on Vercel: with
// partialPrefetching, each request also runs a runtime prerender of the page, whose uncached RPC fetch Next turns into a promise that
// rejects when that prerender ends; the repository took the rejection for a network failure. The other specs only looked at the page,
// which the request render had right, so they could not see it. This spec starts its own `next start` on the same build to read the
// server's output: no `rpc failed` line and never the token, on a first open, a reload, `?lang=both`, an open with a session and an
// unknown token.
const PASSWORD = "E2e-pass-" + Date.now();
const stamp = () => `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const E2E_EMAIL = process.env.E2E_EMAIL ?? "e2e@mizan.test";
const testEmail = (tag: string) => {
  const [local, domain] = E2E_EMAIL.split("@");
  return `${local}+e2e-${tag}${stamp()}@${domain}`;
};
const PORT = 3101;
const BASE = `http://localhost:${PORT}`;

let skipReason: string | null = "BLOCKER: Supabase was not probed";
test.beforeAll(async () => {
  skipReason = dbSkipReason(await probeSupabase());
});

const must = <T,>(r: { data: T; error: { message: string } | null }, what: string): T => {
  if (r.error) throw new Error(`${what}: ${r.error.message}`);
  return r.data;
};

/** An owner with a company and a quote for 2 × 5,000 to a named customer; returns the quote's number and its share token. */
async function sharedQuote(page: Page): Promise<{ owner: SupabaseClient; number: string; token: string }> {
  const email = testEmail("share-owner");
  await page.goto("/signup");
  await page.getByLabel("البريد الإلكتروني").fill(email);
  await page.getByLabel("كلمة المرور").fill(PASSWORD);
  await page.getByRole("button", { name: "أنشئ الحساب" }).click();
  await page.waitForURL("**/onboarding", { timeout: 20_000 });
  await page.getByLabel("اسم الشركة").fill("بقالة النيل");
  await page.getByLabel("اسم الفرع").fill("الفرع الرئيسي");
  await page.getByRole("button", { name: "التالي" }).click();
  await page.getByRole("button", { name: "أنشئ الشركة" }).click();
  await expect(page).toHaveURL(/\/[0-9a-f-]{36}$/, { timeout: 20_000 });
  const companyId = page.url().split("/").pop()!;
  const owner = createClient(SUPABASE_URL, process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ?? "", { auth: { persistSession: false } });
  const signed = await owner.auth.signInWithPassword({ email, password: PASSWORD });
  if (signed.error) throw new Error(`fixture sign-in: ${signed.error.message}`);
  const wh = must(await owner.from("warehouses").select("code,branch_id").eq("company_id", companyId).eq("kind", "normal").single(), "warehouse") as { code: string; branch_id: string };
  const unit = must(await owner.from("units").select("id").eq("company_id", companyId).eq("name_ar", "حبة").single(), "unit") as { id: string };
  const list = must(await owner.from("price_lists").select("id").eq("company_id", companyId).eq("is_default", true).single(), "price list") as { id: string };
  const item = must(await owner.rpc("item_upsert", { p_company_id: companyId, p_item: {
    code: `SHR${stamp().slice(-6)}`, name_ar: "أرز النيل 1 كيلو", kind: "stock", base_unit_id: unit.id, price_currency: "SDG", track_batches: false, is_weighed: false,
    units: [{ unit_id: unit.id, factor: 1 }], prices: [{ price_list_id: list.id, unit_id: unit.id, price: 5000 }],
  } }), "item_upsert") as { id: string };
  const itemUnit = must(await owner.from("item_units").select("id").eq("company_id", companyId).eq("item_id", item.id).single(), "item unit") as { id: string };
  const customer = must(await owner.rpc("customer_upsert", { p_company_id: companyId, p_customer: { name: "محمد أحمد", currency: "SDG" } }), "customer_upsert") as { id: string };
  const quote = must(await owner.rpc("sales_quote_save", { p_company_id: companyId, p_quote: {
    branch_id: wh.branch_id, customer_id: customer.id, valid_until: "2099-12-31",
    lines: [{ item_id: item.id, item_unit_id: itemUnit.id, qty: 2, unit_price: 5000 }],
  } }), "sales_quote_save") as { id: string; number: string };
  const token = must(await owner.rpc("share_link_create", { p_company_id: companyId, p_doc_type: "sales_quote", p_doc_id: quote.id }), "share_link_create") as string;
  return { owner, number: quote.number, token };
}

/** `next start` on the build the webServer made, with its stdout and stderr kept for the assertions. */
async function startServer(): Promise<{ proc: ChildProcess; output: () => string }> {
  let out = "";
  const proc = spawn(process.execPath, ["node_modules/next/dist/bin/next", "start", "--port", String(PORT)], { env: { ...process.env }, stdio: ["ignore", "pipe", "pipe"] });
  proc.stdout!.on("data", (b: Buffer) => (out += b.toString()));
  proc.stderr!.on("data", (b: Buffer) => (out += b.toString()));
  await expect.poll(async () => (await fetch(`${BASE}/login`).then((r) => r.status).catch(() => 0)), { timeout: 60_000 }).toBe(200);
  return { proc, output: () => out };
}

test.describe("public share link", () => {
  test.beforeEach(() => test.skip(skipReason !== null, skipReason ?? ""));

  test("opens without a session on the first open and after, in both languages, and the server logs no rpc failure and never the token", async ({ page, browser }) => {
    const { number, token } = await sharedQuote(page);
    const server = await startServer();
    try {
      const guestContext = await browser.newContext();
      const guest = await guestContext.newPage();
      const heading = guest.getByRole("heading", { level: 1 });

      // a never-seen token, first open
      await guest.goto(`${BASE}/share/${token}`);
      await expect(heading).toContainText("عرض سعر");
      await expect(heading).toContainText(number);
      await expect(guest.getByText("محمد أحمد")).toBeVisible();
      await expect(guest.getByText("تعذّر عرض المستند الآن")).toHaveCount(0);

      // opened again, and in both languages
      await guest.reload();
      await expect(heading).toContainText(number);
      await guest.goto(`${BASE}/share/${token}?lang=both`);
      await expect(heading).toContainText(number);
      await expect(heading).toContainText("Quote");
      await expect(guest.getByText("تعذّر عرض المستند الآن")).toHaveCount(0);
      await guestContext.close();

      // the owner's own session does not change what the link shows
      await page.goto(`${BASE}/share/${token}`);
      await expect(page.getByRole("heading", { level: 1 })).toContainText(number);

      // an unknown token: «الرابط غير صالح», not a failure
      const other = await browser.newContext();
      const stranger = await other.newPage();
      await stranger.goto(`${BASE}/share/unknown${stamp()}`);
      await expect(stranger.getByRole("heading", { name: "الرابط غير صالح" })).toBeVisible();
      await other.close();

      // the runtime prerender of each open runs after its response: give it time to finish before reading the output
      await page.waitForTimeout(2000);
      const log = server.output();
      expect(log, "server output").not.toContain("rpc failed");
      expect(log.includes(token), "the token appears in the server output").toBe(false);
    } finally {
      server.proc.kill("SIGTERM");
    }
  });
});
