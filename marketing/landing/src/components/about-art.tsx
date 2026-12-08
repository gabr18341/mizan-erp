/**
 * Drawn pictures of the About page: the icon set, the balance of the hero and the one-ledger diagram.
 * Two-tone on purpose: the ink follows currentColor, the accent is the ember (--gold), the same pair as the logo.
 * Parts that move carry a class the motion code or the hover rules look for (.ac = the accent part).
 */
import type { CSSProperties, ReactNode } from "react";

const S = { fill: "none", stroke: "currentColor", strokeWidth: 2.2, strokeLinecap: "round", strokeLinejoin: "round" } as const;
const A = { fill: "var(--gold)" } as const;

export type IconName =
  | "offline" | "rate" | "bankak" | "debts" | "apps"
  | "merchants" | "shield" | "arabic" | "price"
  | "pos" | "sales" | "stock" | "buy" | "ledger" | "payroll"
  | "cloud" | "store" | "modules" | "devices";

const icons: Record<IconName, ReactNode> = {
  offline: (
    <>
      <path {...S} d="M7 19a24 24 0 0 1 34 0M13 25.5a15 15 0 0 1 22 0M19 32a7 7 0 0 1 10 0" />
      <circle cx="24" cy="38" r="2.6" fill="currentColor" />
      <path className="ac" d="M9 8l30 32" stroke="var(--gold)" strokeWidth="3" strokeLinecap="round" />
    </>
  ),
  rate: (
    <>
      <path {...S} d="M10 17h26l-6-6M38 31H12l6 6" />
      <g className="ac"><circle cx="10" cy="17" r="5" {...A} /><circle cx="38" cy="31" r="5" {...A} opacity=".45" /></g>
    </>
  ),
  bankak: (
    <>
      <rect {...S} x="13" y="5" width="22" height="38" rx="4" />
      <path {...S} d="M21 37h6" />
      <path className="ac" d="M18.5 21l4 4 7.5-8.5" fill="none" stroke="var(--gold)" strokeWidth="3" strokeLinecap="round" strokeLinejoin="round" />
    </>
  ),
  debts: (
    <>
      <rect {...S} x="9" y="6" width="28" height="36" rx="2" />
      <path {...S} d="M15 16h12M15 23h16M15 30h9" />
      <path className="ac" d="M31 6v13l3.5-2.5L38 19V6z" {...A} />
    </>
  ),
  apps: (
    <>
      <rect {...S} x="5" y="9" width="20" height="15" rx="2" />
      <rect {...S} x="23" y="17" width="20" height="15" rx="2" />
      <rect className="ac" x="11" y="29" width="17" height="12" rx="2" {...A} opacity=".9" />
    </>
  ),
  merchants: (
    <>
      <circle {...S} cx="16" cy="17" r="6" />
      <path {...S} d="M5 40c0-6.5 5-11 11-11s11 4.5 11 11" />
      <g className="ac">
        <path d="M26 6h16a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-8l-5 4v-4h-3a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2z" {...A} />
        <path d="M30 12.5h8" stroke="var(--deep)" strokeWidth="2" strokeLinecap="round" />
      </g>
    </>
  ),
  shield: (
    <>
      <path {...S} d="M24 4l16 6v12c0 10.5-7 18-16 22C15 40 8 32.5 8 22V10z" />
      <g className="ac">
        <path d="M19.5 22v-3a4.5 4.5 0 0 1 9 0v3" fill="none" stroke="var(--gold)" strokeWidth="2.6" strokeLinecap="round" />
        <rect x="17" y="21.5" width="14" height="11" rx="2" {...A} />
      </g>
    </>
  ),
  arabic: (
    <>
      <rect {...S} x="4" y="8" width="24" height="22" rx="3" />
      <text x="16" y="25" textAnchor="middle" fontSize="16" fontFamily="var(--font-banzeen), var(--fd)" fill="currentColor">ع</text>
      <g className="ac">
        <rect x="21" y="19" width="23" height="21" rx="3" {...A} />
        <text x="32.5" y="35" textAnchor="middle" fontSize="15" fontWeight="600" fontFamily="var(--fd)" fill="var(--deep)">A</text>
      </g>
    </>
  ),
  price: (
    <>
      <path {...S} d="M6 25L25 6h17v17L23 42z" />
      <circle className="ac" cx="34" cy="14" r="4" {...A} />
    </>
  ),
  pos: (
    <>
      <rect {...S} x="6" y="7" width="36" height="24" rx="2" />
      <path {...S} d="M18 41h12M24 31v10" />
      <rect className="ac" x="12" y="13" width="13" height="5" rx="1" {...A} />
    </>
  ),
  sales: (
    <>
      <path {...S} d="M11 4h18l8 8v32H11z" />
      <path {...S} d="M17 20h14M17 27h14M17 34h8" />
      <circle className="ac" cx="35" cy="36" r="7" {...A} />
    </>
  ),
  stock: (
    <>
      <path {...S} d="M6 15l18-9 18 9v19l-18 9-18-9zM6 15l18 9 18-9M24 24v19" />
      <path className="ac" d="M24 24l18-9v19l-18 9z" {...A} opacity=".85" />
    </>
  ),
  buy: (
    <>
      <path {...S} d="M4 12h27v20H4zM31 18h8l6 7v7H31" />
      <circle className="ac" cx="13" cy="36" r="4.5" {...A} />
      <circle {...S} cx="36" cy="36" r="4.5" />
    </>
  ),
  ledger: (
    <>
      <path {...S} d="M6 9h14a4 4 0 0 1 4 4v28a4 4 0 0 0-4-4H6zM42 9H28a4 4 0 0 0-4 4v28a4 4 0 0 1 4-4h14z" />
      <path className="ac" d="M29 17h8M29 23h8M29 29h5" stroke="var(--gold)" strokeWidth="2.6" strokeLinecap="round" />
    </>
  ),
  payroll: (
    <>
      <circle {...S} cx="17" cy="15" r="6" />
      <path {...S} d="M5 40c0-6.5 5-11 12-11 3 0 5.5.8 7.5 2.2" />
      <rect className="ac" x="25" y="27" width="19" height="13" rx="2" {...A} />
    </>
  ),
  cloud: (
    <>
      <path {...S} d="M14 36h20a8 8 0 0 0 1-16A12 12 0 0 0 12 18a9 9 0 0 0 2 18z" />
      <path className="ac" d="M24 31v-9M20 26l4-4 4 4" fill="none" stroke="var(--gold)" strokeWidth="2.8" strokeLinecap="round" strokeLinejoin="round" />
    </>
  ),
  store: (
    <>
      <path {...S} d="M8 21v20h32V21M20 41V30h8v11" />
      <path className="ac" d="M5 20l4-12h30l4 12c0 2.8-2.2 4-5 4s-5-1.2-5-4c0 2.8-2.2 4-5 4s-4-1.2-4-4c0 2.8-1.6 4-4 4s-5-1.2-5-4c0 2.8-2.2 4-5 4s-5-1.2-5-4z" {...A} />
    </>
  ),
  modules: (
    <>
      <rect {...S} x="6" y="6" width="15" height="15" rx="2" />
      <rect {...S} x="27" y="6" width="15" height="15" rx="2" />
      <rect {...S} x="6" y="27" width="15" height="15" rx="2" />
      <rect className="ac" x="27" y="27" width="15" height="15" rx="2" {...A} />
    </>
  ),
  devices: (
    <>
      <rect {...S} x="4" y="8" width="30" height="21" rx="2" />
      <path {...S} d="M13 38h12M19 29v9" />
      <rect className="ac" x="31" y="17" width="13" height="24" rx="2.5" {...A} />
    </>
  ),
};

/** One icon of the set, 48 units square; decorative (its text sits next to it). */
export function Icon({ name, className }: { name: IconName; className?: string }) {
  return (
    <svg className={`aic${className ? ` ${className}` : ""}`} viewBox="0 0 48 48" aria-hidden="true" focusable="false">
      {icons[name]}
    </svg>
  );
}

/* ---------- the hero balance ---------- */

// Geometry of the balance: the beam turns round the pivot; each pan hangs from one end and stays upright.
const PX = 300, PY = 96, ARM = 205;

function Tile({ x, y, name, s = 58, gold = false }: { x: number; y: number; name: IconName; s?: number; gold?: boolean }) {
  return (
    <g className="tile" transform={`translate(${x} ${y})`}>
      <rect width={s} height={s} rx="6" fill={gold ? "var(--gold)" : "#F4EDE2"} />
      <svg x={s * 0.17} y={s * 0.17} width={s * 0.66} height={s * 0.66} viewBox="0 0 48 48" style={{ color: gold ? "#0A0F14" : "#0F3D3E", ...(gold && { "--gold": "#F4EDE2" }) } as CSSProperties}>
        {icons[name]}
      </svg>
    </g>
  );
}

function Pan({ side, children }: { side: "l" | "r"; children: ReactNode }) {
  const x = side === "l" ? PX - ARM : PX + ARM;
  return (
    <g className={`pan pan-${side}`} data-x={x}>
      <path d={`M${x} ${PY}L${x - 70} ${PY + 170}M${x} ${PY}L${x + 70} ${PY + 170}`} stroke="#EADCC8" strokeOpacity=".55" strokeWidth="2" />
      <path d={`M${x - 86} ${PY + 170}h172c-8 30-44 46-86 46s-78-16-86-46z`} fill="#EADCC8" />
      <path d={`M${x - 86} ${PY + 170}h172`} stroke="#C6601F" strokeWidth="3" strokeLinecap="round" />
      {children}
    </g>
  );
}

/** The hero picture: a balance whose pans hold the shop (sale, stock, invoice) and its one ledger, level. */
export function ScaleArt({ label }: { label: string }) {
  const lx = PX - ARM, rx = PX + ARM, top = PY + 170;
  return (
    <svg className="a-scale" viewBox="0 0 600 470" role="img" aria-label={label}>
      <defs>
        <radialGradient id="a-glow" cx="50%" cy="40%" r="55%">
          <stop offset="0" stopColor="#2E6F73" stopOpacity=".55" />
          <stop offset="1" stopColor="#0F3D3E" stopOpacity="0" />
        </radialGradient>
      </defs>
      <circle cx="300" cy="230" r="240" fill="url(#a-glow)" />
      {/* stand */}
      <path d="M300 96V410" stroke="#EADCC8" strokeWidth="8" strokeLinecap="round" />
      <path d="M222 440h156l-22-30h-112z" fill="#EADCC8" />
      <path className="a-floor" d="M120 446h360" stroke="#EADCC8" strokeOpacity=".2" strokeWidth="2" strokeLinecap="round" />
      {/* beam */}
      <g className="beam">
        <path d={`M${lx} ${PY}H${rx}`} stroke="#EADCC8" strokeWidth="8" strokeLinecap="round" />
        <circle cx={lx} cy={PY} r="7" fill="#EADCC8" />
        <circle cx={rx} cy={PY} r="7" fill="#EADCC8" />
      </g>
      <Pan side="l">
        <g className="load">
          <Tile x={lx - 76} y={top - 58} name="pos" s={54} />
          <Tile x={lx - 18} y={top - 58} name="stock" s={54} />
          <Tile x={lx - 47} y={top - 116} name="sales" s={54} />
        </g>
      </Pan>
      <Pan side="r">
        <g className="load">
          <Tile x={rx - 52} y={top - 104} name="ledger" s={104} gold />
        </g>
      </Pan>
      <circle cx={PX} cy={PY} r="14" fill="#C6601F" />
      <circle cx={PX} cy={PY} r="5" fill="#0F3D3E" />
      {/* the level mark: shows once the pans are even */}
      <g className="level">
        <path d={`M${PX - 34} ${PY - 34}h68`} stroke="#C6601F" strokeWidth="3" strokeLinecap="round" />
        <path d={`M${PX} ${PY - 44}v20`} stroke="#C6601F" strokeWidth="3" strokeLinecap="round" />
      </g>
    </svg>
  );
}

/* ---------- one ledger: six modules round one book ---------- */

export type HubNode = { name: IconName; label: string };

/** Six modules round the one ledger; the lines and their pulses are drawn in the SVG, the labels are HTML so they stay readable on phones. */
export function LedgerHub({ nodes, center, label }: { nodes: HubNode[]; center: string; label: string }) {
  const pos = nodes.map((_, i) => {
    const a = (-90 + (360 / nodes.length) * i) * (Math.PI / 180);
    return { x: 50 + 38 * Math.cos(a), y: 50 + 38 * Math.sin(a) };
  });
  return (
    <figure className="a-hub" aria-label={label}>
      <svg className="a-hub-lines" viewBox="0 0 100 100" aria-hidden="true" preserveAspectRatio="none">
        <circle cx="50" cy="50" r="38" fill="none" stroke="currentColor" strokeOpacity=".14" strokeWidth=".25" strokeDasharray="1 1.4" />
        {pos.map((p, i) => (
          <g key={i}>
            <path className="hub-line" d={`M${p.x} ${p.y}L50 50`} pathLength={1} />
            <path className="hub-pulse" d={`M${p.x} ${p.y}L50 50`} pathLength={1} style={{ animationDelay: `${i * 0.45}s` }} />
          </g>
        ))}
      </svg>
      <ul>
        {nodes.map((n, i) => (
          <li key={n.name} className="hub-node" style={{ left: `${pos[i].x}%`, top: `${pos[i].y}%` }}>
            <span className="hub-ic"><Icon name={n.name} /></span>
            <span className="hub-lbl">{n.label}</span>
          </li>
        ))}
      </ul>
      <div className="hub-center">
        <svg viewBox="0 0 368 196" aria-hidden="true"><use href="#i-mark" /></svg>
        <span>{center}</span>
      </div>
    </figure>
  );
}
