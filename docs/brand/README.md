# Mizan logo

Source files from the owner (2026-11-29). The PNGs are the originals and the reference for everything else here.

| File | Use |
| --- | --- |
| `mizan-logo-primary.png` | Full logo (ميزان + MIZAN ERP) on light backgrounds. Source of the traced SVGs. |
| `mizan-logo-on-dark.png`, `mizan-logo-white.png`, `mizan-logo-black.png` | Same logo for dark backgrounds, white and black. |
| `mizan-wordmark.png` | The word with the scale, without the Latin line. |
| `mizan-app-icon.png` | App icon (2048 px). Source of `favicon.ico`, `icon.png` and `apple-icon.png` in `src/app/` and `marketing/landing/src/app/`. |
| `mizan-logo.svg`, `mizan-mark.svg` (+ `-on-dark`) | Vector versions traced from the primary PNG, one layer per brand colour (99.5% pixel overlap with the source). |

Colours: ink `#0b3b3a` (token `--nile`), gold `#c8913a` (`--gold`), Latin line `#5b6b69` (`--muted`). On dark: ink becomes white and the Latin line `#dcedea`.

## Where it is used

- App: `src/components/brand/BrandLogo.tsx` renders the mark inline (auth pages 56 px high, app header 30 px). The Latin line is
  only in the full variant, for large sizes: under about 150 px high it becomes unreadable.
- Landing: `#i-logo` (nav and footer, white ink) and `#i-mark` (the scale cropped from the logo: marquee separators, closing
  section) in `marketing/landing/src/components/page-chrome.tsx`.
- Share images: `marketing/landing/public/og-ar.png` and `og-en.png` (1200×630), rendered offline because `next/og` does not
  join Arabic letters.
- Auth emails keep the text wordmark on purpose: many mail clients block images.

The path data lives in `logo-paths.ts` (one copy per deployable: `src/components/brand/` and `marketing/landing/src/components/`).
If the logo changes, re-trace the new PNG and replace both copies together.
