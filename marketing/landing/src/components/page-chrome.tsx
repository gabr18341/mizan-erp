import { LOGO_GOLD, LOGO_INK, LOGO_VIEWBOX_MARK } from "./logo-paths";

// The logo artwork is defined once: #i-logo shows the whole word, #i-mark crops its scale (beam, pans, fulcrum).
const SCALE_VIEWBOX = "280 244 368 196";

export function PageChrome() {
  return (
    <>
      <div className="loader" aria-hidden="true">
        <svg viewBox="0 0 120 120">
          <path className="stroke" d="M60 22v74M24 96h72" /><circle cx="60" cy="22" r="5" fill="#C6601F" />
          {/* the beam rocks on the post; each pan turns back by as much, so it hangs straight (globals.css) */}
          <g className="ld-beam">
            <path className="stroke" d="M22 40h76" />
            <path className="stroke ld-pan ld-pan-l" d="M22 40l-12 30h24z" />
            <path className="stroke ld-pan ld-pan-r" d="M98 40l-12 30h24z" />
          </g>
        </svg>
      </div>
      <div className="cursor" aria-hidden="true"></div>

      {/* symbols */}
      <svg width="0" height="0" style={{ position: "absolute" }} aria-hidden="true">
        <defs>
          <g id="mz-logo-art">
            <path style={{ fill: "var(--logo-ink, currentColor)" }} fillRule="evenodd" d={LOGO_INK} />
            <path style={{ fill: "var(--logo-gold, #C6601F)" }} fillRule="evenodd" d={LOGO_GOLD} />
          </g>
        </defs>
        <symbol id="i-logo" viewBox={LOGO_VIEWBOX_MARK}><use href="#mz-logo-art" /></symbol>
        <symbol id="i-mark" viewBox={SCALE_VIEWBOX}><use href="#mz-logo-art" /></symbol>
        <symbol id="i-check" viewBox="0 0 24 24"><path d="M5 12.5l4.5 4.5L19 7.5" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></symbol>
        <symbol id="i-wa" viewBox="0 0 24 24"><path d="M4 20l1.3-3.9A8 8 0 1 1 8 18.8z" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round" /><path d="M9.2 8.6c.2-.5.6-.5.9-.5h.4c.2 0 .4.1.5.4l.6 1.5c.1.2 0 .4-.1.6l-.5.6c.4.8 1.2 1.6 2 2l.6-.5c.2-.1.4-.2.6-.1l1.5.6c.3.1.4.3.4.5v.4c0 .3 0 .7-.5.9-.6.3-1.7.4-3.2-.5a8 8 0 0 1-2.8-2.8c-.9-1.5-.8-2.6-.4-3.1z" fill="currentColor" /></symbol>
        <symbol id="i-arrow" viewBox="0 0 24 24"><path d="M5 12h14M13 6l6 6-6 6" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" /></symbol>
        <symbol id="i-pos" viewBox="0 0 28 28"><rect x="4" y="5" width="20" height="14" rx="0" fill="none" stroke="currentColor" strokeWidth="1.8" /><path d="M10 23h8M14 19v4M8 10h4M8 14h8" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" /></symbol>
        <symbol id="i-inv" viewBox="0 0 28 28"><path d="M7 3h11l4 4v18H7z" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round" /><path d="M11 11h7M11 15h7M11 19h4" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" /></symbol>
        <symbol id="i-box" viewBox="0 0 28 28"><path d="M4 9l10-5 10 5v11l-10 5-10-5zM4 9l10 5 10-5M14 14v11" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round" /></symbol>
        <symbol id="i-book" viewBox="0 0 28 28"><path d="M4 6h8a2 2 0 0 1 2 2v15a2 2 0 0 0-2-2H4zM24 6h-8a2 2 0 0 0-2 2v15a2 2 0 0 1 2-2h8z" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round" /></symbol>
        <symbol id="i-truck" viewBox="0 0 28 28"><path d="M3 7h13v12H3zM16 11h5l4 4v4h-9z" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round" /><circle cx="8" cy="21" r="2.2" fill="none" stroke="currentColor" strokeWidth="1.8" /><circle cx="20" cy="21" r="2.2" fill="none" stroke="currentColor" strokeWidth="1.8" /></symbol>
        <symbol id="i-team" viewBox="0 0 28 28"><circle cx="10" cy="10" r="4" fill="none" stroke="currentColor" strokeWidth="1.8" /><circle cx="20" cy="11" r="3" fill="none" stroke="currentColor" strokeWidth="1.8" /><path d="M3 23c0-4 3-7 7-7s7 3 7 7M18 17c4 0 7 2 7 6" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" /></symbol>
        <symbol id="i-cloud" viewBox="0 0 24 24"><path d="M7 18h10a4 4 0 0 0 .5-8A6 6 0 0 0 6 9a4.5 4.5 0 0 0 1 9z" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round" /><path d="M12 15V10M9.5 12.5L12 10l2.5 2.5" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" /></symbol>
        <symbol id="i-doc" viewBox="0 0 34 34"><rect x="6" y="3" width="22" height="28" rx="0" fill="currentColor" opacity=".12" /><path d="M11 11h12M11 16h12M11 21h7" stroke="currentColor" strokeWidth="2" strokeLinecap="round" /></symbol>
      </svg>
    </>
  );
}
