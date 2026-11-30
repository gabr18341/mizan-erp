# Mizan palette (2026-11-30)

Six colours supplied by the owner. Everything else is derived and checked against WCAG AA.

| Name | Hex | Role |
|---|---|---|
| Abyss | `#0A0F14` | Text (`--ink`), landing page ground (`--deep`) |
| Deep teal | `#0F3D3E` | Primary (`--nile`): buttons, dark bands |
| Teal | `#2E6F73` | Links, active states (`--nile-link`, landing `--nile2`) |
| Mist | `#7FB3B8` | `--mist`: decoration, text on dark only; seed of `--tint` / `--ice` |
| Sand | `#EADCC8` | `--sand`; text on dark in the landing (`--tint`) |
| Ember | `#C6601F` | Accent (`--gold`): fills, scale, money highlights |

Token names did not change (they are the API); only values did. `--gold` is now ember orange, `--nile` is deep teal.

## Rules that follow from the contrast checks

- Ember is a fill. Text on it is `#0A0F14` (4.67:1). White on ember is 4.12:1, below AA, so never put white text on it.
- Ember as text on light grounds is `--gold-ink` `#9A4710` (6.4:1 on white, 4.7:1 on sand).
- Mist is 2.3:1 on white: use it for decoration or on `#0A0F14` / `#0F3D3E` (8.3:1 / 5.2:1).
- `--edge` `#6A9195` is the control-border colour (3.4:1 on white, 3.1:1 on ground).
- `--danger` `#9B1F2E` is darker than ember so the two differ in lightness, not hue alone.

## Derived values

| Token | Hex | From |
|---|---|---|
| `--ground` | `#F7F3EC` | sand lightened |
| `--graphite` / `--muted` | `#2A4045` / `#4A6366` | abyss toward teal |
| `--rule` | `#E4DACB` | sand darkened |
| `--tint` / `--ice` | `#DDEBEC` / `#EEF5F5` | mist lightened |
| `--gold-ink` | `#9A4710` | ember darkened |
| `--danger` / `--danger-tint` | `#9B1F2E` / `#F8E8EA` | wine red |

Landing-only shades (page `globals.css`, `hero.tsx`, `modules.tsx`, `people.tsx`) are mixes between abyss, deep teal and teal, and light/dark steps of ember.

## Static brand files

The static brand files (`docs/brand/*.svg|png`, `favicon.ico`, `icon.png`, `apple-icon.png`, `og-*.png`) were recoloured to this palette on 2026-11-30.
