import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { droppedBranches } from "./branch-links";

// Three review rounds of T007c each found, by reading, more links that lost the shell's branch: the next page then showed «كل الفروع» and its
// «new» form opened on the main branch. This finds them all: a path under the company that reaches a link or a move without hrefWithBranch /
// carryBranch / useKeepBranch. A link that must not carry it says why: `branch-free: <reason>` in a comment on its own line.
const ROOTS = ["src/app/(app)/[companyId]", "src/features", "src/components"];
// the till runs outside the app shell, on a device of ONE branch: it has no ?branch= to keep
const NO_SHELL = "src/features/pos/";
const sources = ROOTS.flatMap((root) => (fs.readdirSync(root, { recursive: true }) as string[]).filter((f) => /\.tsx?$/.test(f) && !f.includes("__tests__"))
  .map((f) => path.posix.join(root, f)).filter((file) => !file.startsWith(NO_SHELL)).map((file) => ({ file, text: fs.readFileSync(file, "utf8") })));
const found = (text: string) => droppedBranches([{ file: "x.tsx", text }]).map((d) => d.code);

describe("every link inside the company keeps the shell's branch (R42)", () => {
  it("no link drops it", () => {
    expect(sources.length).toBeGreaterThan(300);
    expect(droppedBranches(sources).map((d) => `${d.file}:${d.line}  ${d.code}`)).toEqual([]);
  });
  it("the scan sees a bare path in a link, a tab, a move, through a constant, a condition, a return path and a function of its own", () => {
    expect(found("const X = () => <Link href={`/${companyId}/a`} />;")).toHaveLength(1);
    expect(found("const X = () => <Tabs items={[{ id: 'a', href: `/${companyId}/a` }]} />;")).toHaveLength(1);
    expect(found("function f() { router.push(`/${companyId}/a?saved=1`); }")).toHaveLength(1);
    expect(found("function F() { const base = `/${companyId}/a`; return <Button href={ok ? `${base}/new` : undefined} />; }")).toHaveLength(1);
    expect(found("const X = () => <Link href={withReturn(`/${companyId}/a`, back)} />;")).toHaveLength(1);
    expect(found("const aHref = (companyId: string) => `/${companyId}/a`; const X = () => <Link href={aHref(companyId)} />;")).toHaveLength(1);
    expect(found("const X = () => <Link href={`/${ctx.companyId}/a`} />;")).toHaveLength(1);
  });
  it("an opt-out covers its own line only; another variable's name, location.assign and a function in between hide nothing", () => {
    expect(found("const Y = 1; // branch-free: this one\nconst X = () => <Link href={`/${companyId}/a`} />;")).toHaveLength(1);
    expect(found("const X = ({ id }) => <Link href={`/${id}/a`} />;")).toHaveLength(1);
    expect(found("function f() { window.location.assign(`/${companyId}/a`); }")).toHaveLength(1);
    expect(found("function f() { window.location.href = `/${companyId}/a`; }")).toHaveLength(1);
    expect(found("const X = () => <Link href={auditHref(`/${companyId}/a`, form)} />;")).toHaveLength(1);
  });
  it("a GET form sends the branch itself", () => {
    expect(found("const X = () => <RangeFilter action={`/${companyId}/a`} keep={{}} />;")).toHaveLength(1);
    expect(found("const X = () => <RangeFilter action={`/${companyId}/a`} keep={{ group }} />;")).toHaveLength(1);
    expect(found("function F() { const base = `/${companyId}/a`; return <Form action={base}><TextInput name=\"q\" /></Form>; }")).toHaveLength(1);
    expect(found("const X = () => <RangeFilter action={`/${companyId}/a`} keep={branchKeep(branch)} />;")).toEqual([]);
    expect(found("const X = () => <Form action={`/${companyId}/a`}><Select name=\"branch\" /></Form>;")).toEqual([]);
  });
  it("the way back inside a link carries it too", () => {
    expect(found("const X = () => <Link href={keepBranch(withReturn(`/${companyId}/a`, `/${companyId}/b`))} />;")).toHaveLength(1);
    expect(found("const X = () => <Link href={keepBranch(withReturn(`/${companyId}/a`, keepBranch(`/${companyId}/b`)))} />;")).toEqual([]);
    expect(found("const here = usePathname(); const X = () => <Link href={keepBranch(`/${companyId}/a?return=${encodeURIComponent(here)}`)} />;")).toHaveLength(1);
    expect(found("const here = usePathname(); const X = () => <Link href={keepBranch(`/${companyId}/a?return=${encodeURIComponent(keepBranch(here))}`)} />;")).toEqual([]);
  });
  it("and leaves alone one that keeps it, one that says why not, and what is not a link", () => {
    expect(found("function F() { const base = `/${companyId}/a`; return <Button href={hrefWithBranch(`${base}/new`, branch)} />; }")).toEqual([]);
    expect(found("function f() { router.push(carryBranch(`/${companyId}/a`, window.location.search)); }")).toEqual([]);
    expect(found("const X = () => <Link href={`/${companyId}/a`} />; // branch-free: a page outside the shell")).toEqual([]);
    expect(found("const X = () => <KeepBranchLink href={`/${companyId}/a`} />;")).toEqual([]);
    expect(found("function f() { revalidatePath(`/${companyId}/a`); return pathname === `/${companyId}`; }")).toEqual([]);
    expect(found("const X = () => <a href={`/api/x?company=${companyId}`} />;")).toEqual([]);
  });
});
