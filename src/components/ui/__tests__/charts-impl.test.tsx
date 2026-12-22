import { renderToStaticMarkup } from "react-dom/server";
import type { ReactNode } from "react";
import { beforeEach, expect, it, vi } from "vitest";

// Which value each line and bar draws, and where a click goes: Recharts itself is stood in for (it draws only in a browser).
const at = vi.hoisted(() => ({ click: null as unknown, push: [] as string[] }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ push: (h: string) => at.push.push(h) }) }));
vi.mock("recharts", () => {
  const Chart = ({ children, onClick, ...p }: { children: ReactNode; onClick: unknown; "aria-label": string }) => { at.click = onClick; return <div aria-label={p["aria-label"]}>{children}</div>; };
  const Series = ({ className, dataKey, name }: { className: string; dataKey: string; name: string }) => <i>{`${className.replace("mz-chart__s-", "")}:${dataKey}:${name}`}</i>;
  const Pass = ({ children }: { children?: ReactNode }) => <>{children}</>;
  return { ComposedChart: Chart, BarChart: Chart, Area: Series, Line: Series, Bar: Series, ResponsiveContainer: Pass, CartesianGrid: Pass, Tooltip: Pass, XAxis: Pass, YAxis: Pass };
});
import { PairChartImpl, TrendChartImpl } from "../charts-impl";

const labels = { first: "now", second: "then", aria: "chart" };
const day = (n: number) => ({ tick: `${n}`, title: `${n}`, current: n, previous: n, currentText: "", previousText: "", href: `/day/${n}` });
const month = (n: number) => ({ tick: `${n}`, title: `${n}`, first: n, second: n, firstText: "", secondText: "", href: `/month/${n}` });
const series = (html: string) => [...html.matchAll(/<i>(.*?)<\/i>/g)].map((m) => m[1]);
const click = (i: unknown) => (at.click as (s: unknown) => void)({ activeTooltipIndex: i });
beforeEach(() => { at.push = []; });

it("the days: the period is the full line, the one before the dashed; a click opens the day pressed", () => {
  expect(series(renderToStaticMarkup(<TrendChartImpl data={[day(1), day(2), day(3)]} labels={labels} rtl />))).toEqual(["prev:previous:then", "main:current:now"]);
  click("1"); click(2); click(null); click(9);
  expect(at.push).toEqual(["/day/2", "/day/3"]);
});
it("the months: the first figure is the main colour, and first in the reading direction; a click opens the month pressed", () => {
  const drawn = (rtl: boolean) => series(renderToStaticMarkup(<PairChartImpl data={[month(1), month(2)]} labels={labels} rtl={rtl} />));
  expect(drawn(false)).toEqual(["main:first:now", "alt:second:then"]);
  expect(drawn(true)).toEqual(["alt:second:then", "main:first:now"]);
  click(1);
  expect(at.push).toEqual(["/month/2"]);
});
