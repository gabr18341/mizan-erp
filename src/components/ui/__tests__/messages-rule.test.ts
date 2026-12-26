import { createHash } from "node:crypto";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { ESLint } from "eslint";
import { describe, expect, it } from "vitest";

// The files whose messages stay in place by the owner's ruling (T014-2), pinned as in ui-rule.test.ts. The list may only shrink: to take a file
// out, delete it from eslint-inline-message-files.json and from PINNED and give the new hash; raising anything here is an edit that review
// must refuse.
const PINNED = new Set([
  "src/app/(auth)/login/page.tsx",
  "src/app/error.tsx",
  "src/components/AppShell.tsx",
  "src/components/Providers.tsx",
  "src/features/platform/components/CheckEmailPanel.tsx",
  "src/features/platform/components/ForgotPasswordForm.tsx",
  "src/features/platform/components/LoginForm.tsx",
  "src/features/platform/components/OnboardingWizard.tsx",
  "src/features/platform/components/ResetPasswordForm.tsx",
  "src/features/platform/components/SignupForm.tsx",
  "src/features/platform/components/TwoStep.tsx",
  "src/features/platform/components/invite/InviteScreens.tsx",
  "src/features/pos/components/PosApp.tsx",
  "src/features/pos/components/PosHandOver.tsx",
  "src/features/pos/components/PosTill.tsx",
]);
const PINNED_SHA256 = "209adc6da8d35f9ff7abe46ffaa2ea1bea9774c9761abce613a23938bc99744e";
const list: string[] = JSON.parse(readFileSync("eslint-inline-message-files.json", "utf8"));

describe("the list of files with messages in place", () => {
  it("names no file that is not pinned, and exactly the pinned ones", () => {
    expect(list.filter((f) => !PINNED.has(f))).toEqual([]);
    expect(createHash("sha256").update([...list].sort().join("\n")).digest("hex")).toBe(PINNED_SHA256);
  });
});

describe("the lint rule mizan/messages", () => {
  const eslint = new ESLint();
  const found = async (code: string, filePath = "src/features/sales/components/Probe.tsx") =>
    (await eslint.lintText(code, { filePath }))[0].messages.filter((m) => m.ruleId === "mizan/messages").map((m) => m.messageId);
  const alert = (jsx: string) => `import { Alert, PageState } from "@/components/ui/Alert";\nimport { Banner as B } from "@/components/ui/Banner";\nexport const P = ({ n, ok }: { n: { tone: "info" }; ok: boolean }) => ${jsx};\n`;

  it("refuses a success or error drawn in place, said plainly, worked out, under another name or spread", async () => {
    expect(await found(alert('<Alert tone="error">x</Alert>'))).toEqual(["tone"]);
    expect(await found(alert('<Alert tone={"success"}>x</Alert>'))).toEqual(["tone"]);
    expect(await found(alert('<Alert tone={ok ? "info" : "error"}>x</Alert>'))).toEqual(["tone"]);
    expect(await found(alert("<Alert tone={n.tone}>x</Alert>"))).toEqual(["tone"]);
    expect(await found(alert('<B tone="error">x</B>'))).toEqual(["tone"]);
    expect(await found(alert("<Alert {...n}>x</Alert>"))).toEqual(["tone"]);
  }, 60_000);

  it("lets information, warnings and the page's own state through", async () => {
    expect(await found(alert("<Alert>x</Alert>"))).toEqual([]);
    expect(await found(alert('<Alert tone={ok ? "info" : "warning"}>x</Alert>'))).toEqual([]);
    expect(await found(alert('<PageState tone="error">x</PageState>'))).toEqual([]);
  }, 60_000);

  it("refuses the inside of the notification centre in the app", async () => {
    expect(await found('import { push } from "@/components/ui/notify-store";\nexport const a = push;\n')).toEqual(["inside"]);
    expect(await found('import { useNotify } from "@/lib/hooks/useNotify";\nexport const a = useNotify;\n')).toEqual([]);
  }, 60_000);

  it("refuses the ways round it: another name, a namespace, a dynamic import, an export, a value, plain text", async () => {
    expect(await found('import * as UI from "@/components/ui/Alert";\nexport const P = () => <UI.Alert tone="error">x</UI.Alert>;\n')).toEqual(["roundabout"]);
    expect(await found('import { Alert } from "@/components/ui/Alert";\nconst X = Alert;\nexport const P = () => <X tone="error">x</X>;\n')).toEqual(["roundabout"]);
    expect(await found('export const p = () => import("@/components/ui/notify-store");\n')).toEqual(["inside"]);
    expect(await found('export * from "@/components/ui/notify-store";\nexport { Banner } from "@/components/ui/Banner";\n')).toEqual(["inside", "roundabout"]);
    expect(await found('export const P = ({ error }: { error: string }) => <p>{error}</p>;\n')).toEqual(["plain"]);
    expect(await found('export const P = ({ error }: { error: { text: string } }) => <span role="alert">{error.text}</span>;\n')).toEqual([]);
  }, 60_000);

  it("leaves the auth pages and the till as they are", async () => {
    expect(await found(alert('<Alert tone="error">x</Alert>'), "src/features/pos/components/PosTill.tsx")).toEqual([]);
    expect(await found(alert('<Alert tone="error">x</Alert>'), "src/app/(auth)/login/page.tsx")).toEqual([]);
  }, 60_000);
});

describe("what the rule cannot judge is counted: these numbers may only go down", () => {
  const sources = (dir: string): string[] => readdirSync(dir).flatMap((f) => {
    const p = join(dir, f);
    return statSync(p).isDirectory() ? (f === "__tests__" ? [] : sources(p)) : /\.tsx?$/.test(f) ? [p] : [];
  });
  const count = (what: RegExp, dirs: string[]) => dirs.flatMap(sources).reduce((n, f) => n + (readFileSync(f, "utf8").match(what)?.length ?? 0), 0);
  it("nobody switches it off", () => expect(count(/eslint-disable[^\n]*mizan\/messages/g, ["src"])).toBe(0));
  // red or green in place: what the page itself is (a list that could not be read, a file with wrong lines), never the result of a press
  it("PageState", () => expect(count(/<PageState\b/g, ["src/features", "src/app/(app)", "src/app/admin"])).toBeLessThanOrEqual(39));
});
