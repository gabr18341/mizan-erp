/**
 * The data the shared charts draw (client, loaded with the chart: Charts.tsx). Every text is formatted by the page on the server (money,
 * dates, i18n), so the chart only places it; every point carries the link of its detailed report with the same filters.
 */
export type TrendDatum = {
  /** the axis label (a day number, a weekday) */
  tick: string;
  /** the tooltip's title: the full date */
  title: string;
  current: number;
  /** the compared point (the same day of last month, or a week before); null when there is none */
  previous: number | null;
  currentText: string;
  previousText: string | null;
  /** «▲ 12.4%», already signed; tone good = an improvement */
  changeText?: string;
  changeGood?: boolean;
  href: string;
};

export type PairDatum = {
  tick: string;
  title: string;
  first: number;
  second: number;
  firstText: string;
  secondText: string;
  /** a third line in the tooltip (the month's profit) */
  note?: string;
  href: string;
};

export type ChartSeriesLabels = { first: string; second: string; aria: string };

/** 1.2M, 350K: the axis is a scale, the exact figure is in the tooltip. */
const compactFmt = new Intl.NumberFormat("en", { notation: "compact", maximumFractionDigits: 1 });
export const compact = (v: number) => compactFmt.format(v);
