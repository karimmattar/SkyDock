# SkyDock brand

Everything here is rendered from code by `scripts/brand/render.py`, so a change to a color
or a shape is one edit and one run. Don't edit the PNG files by hand.

```sh
brew install cairo                      # the library cairosvg draws with
python3 -m venv .venv && .venv/bin/pip install cairosvg pillow numpy
.venv/bin/python scripts/brand/render.py
```

`.venv/` is git-ignored, so the environment stays on your Mac.

## The idea

A small black island floating in a morning sky. The island is the notch come to life: it
holds an artwork tile and level bars, the two things you see most often around the camera.
The sky and clouds give the name its picture and keep the mark light and friendly.

## Files

| File | Use |
|---|---|
| `icon.svg`, `icon-1024.png`, `icon-256.png` | App icon. `Resources/AppIcon-1024.png` is the build's source for `AppIcon.icns`. |
| `glyph.svg`, `glyph-black.png`, `glyph-white.png` | One-color mark for the menu bar, favicons and small sizes. The app draws the same shape in code (`Sources/SkyDockApp/Support/BrandGlyph.swift`). |
| `lockup-light.png`, `lockup-dark.png` | Icon plus wordmark, for light and dark backgrounds. |
| `banner-light.png`, `banner-dark.png` | README header (GitHub picks the one matching the reader's appearance). |
| `social-preview.png` | 1280 × 640 repository social preview. Upload it in the repository's Settings → General → Social preview. |
| `../Resources/dmg-background.png` and `@2x` | Background of the installer window, 660 × 400 pt. |

## Icon

- Follows the macOS icon grid: a 1024 px canvas, an 824 px rounded square (a superellipse with
  exponent 5, close to Apple's continuous corners) and a soft drop shadow below it.
- The island sits on the horizontal center line with the lens (the camera) exactly in the
  middle, the artwork tile on the left and the level bars on the right, as in the app.
- Keep the clouds behind the island. Don't add text, outlines or a second color to the island.

## Glyph

- Drawn on a 22-point grid: island 20 × 10 with fully round ends, artwork tile 5 × 5, three
  bars 1.4 wide. The tile and bars are cut out, so the background shows through.
- Use it as a template (one color, usually black or white) and let the system tint it.
- Minimum size: 16 pt wide. Below that the bars merge.

## Color

| Name | Hex | Role |
|---|---|---|
| Daybreak | `#A8E0FF` | Top of the sky gradient |
| Sky | `#4BA3FF` | Primary brand blue, accents |
| Deep Sky | `#2C5BE6` | Bottom of the sky gradient |
| Dusk | `#5B4CF5` | Secondary accent, depth |
| Island | `#0B0B0F` | The island, dark surfaces |
| Cloud | `#FFFFFF` | Clouds, text on blue |
| Ink | `#0B1B3F` | Text on light backgrounds |
| Night | `#0A1024` → `#1A2A66` | Dark-mode banner sky |

Inside the app, SkyDock follows the system for controls and text: Settings and the tour use the
accent color chosen in System Settings, and status uses the semantic colors. Each part of the
island has its own color, and the brand blue (Sky) appears where the brand does (the icon,
onboarding, About) and on plain notices. [docs/DesignSystem.md](../docs/DesignSystem.md#color)
has the full rules.

## Type

- **In the app:** the system font (SF Pro and SF Mono), at the sizes in Apple's Human
  Interface Guidelines. Never bundle or embed SF fonts.
- **In images** (banners, lockups, the installer background): Inter, by Rasmus Andersson,
  under the SIL Open Font License (`fonts/OFL.txt`). Inter Display SemiBold for the
  wordmark, Inter Medium for supporting text.

## Clear space and don'ts

- Leave at least the island's height of clear space around the icon or lockup.
- Don't stretch, rotate, recolor the sky, or place the icon on a busy photo.
- Don't use Apple's logos, product images or the word "Apple" in the mark. SkyDock is an
  independent project and isn't affiliated with Apple.
