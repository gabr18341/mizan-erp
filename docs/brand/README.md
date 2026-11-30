# Mizan logo

Source files from the owner (2026-11-29). The PNGs are the originals and the reference for everything else here.

| File | Use |
| --- | --- |
| `mizan-logo-primary.png` | Full logo (ميزان + MIZAN ERP) on light backgrounds. Source of the traced SVGs. |
| `mizan-logo-on-dark.png`, `mizan-logo-white.png`, `mizan-logo-black.png` | Same logo for dark backgrounds, white and black. |
| `mizan-wordmark.png` | The word with the scale, without the Latin line. |
| `mizan-app-icon.png` | App icon (2048 px). Source of `favicon.ico`, `icon.png` and `apple-icon.png` in `src/app/` and `marketing/landing/src/app/`. |
| `mizan-logo.svg`, `mizan-mark.svg` (+ `-on-dark`) | Vector versions traced from the primary PNG, one layer per brand colour (99.5% pixel overlap with the source). |

Colours: the supplied files were recoloured (2026-11-30) from the original brand palette (ink `#0b3b3a`, gold `#c8913a`, Latin line `#5b6b69`) to the current palette (`palette.md`): ink `#0F3D3E`, ember `#C6601F`, Latin line `#4A6366`; on dark, the Latin line is sand `#EADCC8`. Shapes are unchanged; anti-aliased edges were re-blended between the new colours. The originals are in git history. The inline logo in the app and landing (`BrandLogo`, `#i-logo`) takes its colours from the tokens (`--nile`, `--gold`, `--muted`), so both match. On dark: ink becomes white.

## Where it is used

- App: `src/components/brand/BrandLogo.tsx` renders the mark inline (auth pages 56 px high, app header 30 px). The full variant
  (with the Latin line) is reserved for large sizes and has no user yet: under about 150 px high that line is unreadable.
- Landing: `#i-logo` (nav and footer, white ink) and `#i-mark` (the scale cropped from the logo: marquee separators, closing
  section) in `marketing/landing/src/components/page-chrome.tsx`; the 404 page draws the mark inline. The intro loader keeps its
  line-drawn scale on purpose: it is an animation of a scale being drawn, not the logo.
- Share images: `marketing/landing/public/og-ar.png` and `og-en.png` (1200×630), rendered offline because `next/og` does not
  join Arabic letters.
- Auth emails keep the text wordmark on purpose: many mail clients block images.

The path data lives in `logo-paths.ts` (one copy per deployable: `src/components/brand/` and `marketing/landing/src/components/`).
If the logo changes, re-trace the new PNG and replace both copies together.
