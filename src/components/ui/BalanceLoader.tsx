/**
 * The thin-line Mizan scale of the website's loading screen (marketing/landing page-chrome.tsx), and its pans weighing:
 * the beam tips one way and the other while the pans go down and up with it, as if your figures were being balanced. CSS only
 * (no script), still under prefers-reduced-motion. `messages` take turns under it (at most 3); the first is its status text.
 */
export function BalanceLoader({ label, messages = [], size = "md", fullPage }: {
  label: string; messages?: string[]; size?: "sm" | "md" | "lg"; fullPage?: boolean;
}) {
  const lines = messages.slice(0, 3);
  const body = (
    <div className={`mz-balance mz-balance--${size}`} role="status" aria-live="polite">
      <svg className="mz-balance__svg" viewBox="0 0 120 120" aria-hidden="true" focusable="false">
        <path className="mz-balance__line" d="M60 22v74M24 96h72" />
        <circle className="mz-balance__dot" cx="60" cy="22" r="5" />
        <path className="mz-balance__line mz-balance__beam" d="M22 40h76" />
        <path className="mz-balance__line mz-balance__pan mz-balance__pan--start" d="M22 40l-12 30h24z" />
        <path className="mz-balance__line mz-balance__pan mz-balance__pan--end" d="M98 40l-12 30h24z" />
      </svg>
      <span className="mz-balance__label">{label}</span>
      {lines.length > 0 ? (
        <span className={`mz-balance__msgs mz-balance__msgs--${lines.length}`} aria-hidden="true">
          {lines.map((m, i) => <span key={i} className="mz-balance__msg">{m}</span>)}
        </span>
      ) : null}
    </div>
  );
  return fullPage ? <div className="mz-balance-page">{body}</div> : body;
}
