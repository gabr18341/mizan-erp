// Line icons, 1.5px stroke (design system section 4). Directional icons would flip in RTL; these are object icons.
const PATHS = {
  home: "M3 11l9-8 9 8M5 10v10h14V10M10 20v-6h4v6",
  settings: "M4 6h10M18 6h2M4 12h4M12 12h8M4 18h12M20 18h0M14 4v4M8 10v4M16 16v4",
  logout: "M9 4H5v16h4M16 8l4 4-4 4M20 12H9",
  building: "M5 21V4h9v17M14 9h5v12M3 21h18M8 8h3M8 12h3M8 16h3",
  ledger: "M5 4h12a2 2 0 0 1 2 2v14H7a2 2 0 0 1-2-2V4zM5 18a2 2 0 0 1 2-2h12M9 8h6M9 11h6",
  wallet: "M4 7h14a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H4V7zM4 7l11-3v3M16 13h2",
  box: "M12 3l8 4v10l-8 4-8-4V7l8-4zM4 7l8 4 8-4M12 11v10",
  lock: "M7 11V8a5 5 0 0 1 10 0v3M5 11h14v10H5zM12 15v2",
  calendar: "M4 6h16v14H4zM4 10h16M8 3v5M16 3v5M8 14h2M14 14h2M8 17h2",
  receipt: "M6 3h12v18l-3-2-3 2-3-2-3 2V3zM9 8h6M9 12h6M9 16h3",
  // T-UI: icons of the hub cards, the dashboard figures and the buttons
  users: "M16 20v-1a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v1M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM22 20v-1a4 4 0 0 0-3-3.87M16 3.13a4 4 0 0 1 0 7.75",
  user: "M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM4 21v-1a6 6 0 0 1 6-6h4a6 6 0 0 1 6 6v1",
  store: "M4 9l1.5-5h13L20 9M4 9h16a2.7 2.7 0 0 1-5.3 0 2.7 2.7 0 0 1-5.4 0A2.7 2.7 0 0 1 4 9zM5 12v8h14v-8M10 20v-5h4v5",
  terminal: "M4 4h16v11H4zM8 20h8M12 15v5M8 8h8M8 11h4",
  warehouse: "M3 21V9l9-5 9 5v12M7 21v-8h10v8M7 17h10",
  tag: "M3 12V4h8l10 10-8 8-10-10zM7.5 8.5h.01",
  folder: "M3 6h7l2 2h9v11H3z",
  ruler: "M3 17L17 3l4 4L7 21zM7 13l2 2M10 10l2 2M13 7l2 2",
  barcode: "M4 5v14M7 5v10M10 5v14M13 5v10M16 5v14M20 5v14",
  upload: "M12 16V4M7 9l5-5 5 5M4 16v4h16v-4",
  truck: "M3 6h11v10H3zM14 9h4l3 3v4h-7M7.5 19.5a1.5 1.5 0 1 0 0-3 1.5 1.5 0 0 0 0 3zM17.5 19.5a1.5 1.5 0 1 0 0-3 1.5 1.5 0 0 0 0 3z",
  trash: "M4 7h16M10 11v6M14 11v6M5 7l1 13h12l1-13M9 7V4h6v3",
  clipboard: "M9 3h6v3H9zM9 5H6v16h12V5h-3M9 13l2 2 4-4",
  fileIn: "M6 3h9l4 4v14H6zM14 3v5h5M12 11v6M9 14l3 3 3-3",
  fileOut: "M6 3h9l4 4v14H6zM14 3v5h5M12 17v-6M9 14l3-3 3 3",
  layers: "M12 3l9 5-9 5-9-5 9-5zM3 13l9 5 9-5",
  chart: "M4 20V4M4 20h16M8 16v-5M12 16V8M16 16v-3",
  trend: "M3 17l6-6 4 4 8-8M15 7h6v6",
  book: "M4 5a2 2 0 0 1 2-2h13v15H6a2 2 0 0 0-2 2V5zM4 20a2 2 0 0 0 2 2h13v-4",
  tree: "M4 4h6v5H4zM14 4h6v5h-6zM14 15h6v5h-6zM7 9v8h7M10 6.5h4",
  swap: "M7 4L3 8l4 4M3 8h14M17 12l4 4-4 4M21 16H7",
  cash: "M3 7h18v10H3zM12 14.5a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5zM6 10v4M18 10v4",
  bank: "M3 10l9-6 9 6M5 10v8M9.5 10v8M14.5 10v8M19 10v8M3 21h18",
  percent: "M19 5L5 19M7 9a2 2 0 1 0 0-4 2 2 0 0 0 0 4zM17 19a2 2 0 1 0 0-4 2 2 0 0 0 0 4z",
  clock: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 7v5l3 2",
  alert: "M12 3l10 18H2L12 3zM12 10v4M12 17h.01",
  info: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM12 11v5M12 8h.01",
  check: "M5 12l5 5 9-10",
  plus: "M12 5v14M5 12h14",
  search: "M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14zM20 20l-4-4",
  print: "M7 9V3h10v6M7 17H4v-8h16v8h-3M7 14h10v7H7z",
  message: "M4 5h16v11H8l-4 4V5z",
  /** «forward» (the next page): drawn pointing right, mirrored in RTL by `flip` */
  chevron: "M9 6l6 6-6 6",
  chevronDown: "M6 9l6 6 6-6",
  menu: "M4 6h16M4 12h16M4 18h16",
  close: "M6 6l12 12M18 6L6 18",
} as const;

export type IconName = keyof typeof PATHS;

/** Decorative (aria-hidden): the text next to it names the thing. `flip` mirrors a directional icon in RTL. */
export function Icon({ name, size = "md", flip }: { name: IconName; size?: "sm" | "md" | "lg"; flip?: boolean }) {
  const cls = ["mz-icon", size !== "md" ? `mz-icon--${size}` : "", flip ? "mz-icon--flip" : ""].filter(Boolean).join(" ");
  return (
    <svg className={cls} viewBox="0 0 24 24" aria-hidden="true" focusable="false">
      <path d={PATHS[name]} />
    </svg>
  );
}
