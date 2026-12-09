# SkyDock design system

SkyDock should feel like part of macOS. The rules below follow Apple's
[Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/)
for macOS. The tokens live in `Sources/SkyDockApp/Support/DesignSystem.swift`; views use
them instead of literal numbers. The brand (icon, glyph, colors) is documented in
[`Brand/README.md`](../Brand/README.md).

## Surfaces

| Surface | Look | Why |
|---|---|---|
| The island | Always black, white text at fixed opacities | It extends the notch's hardware black, on any wallpaper and in Light or Dark Mode. |
| Settings | Standard window, sidebar with colored icon tiles, grouped rows | Matches System Settings, so it's familiar. |
| Welcome tour, About | System window plus the brand sky | The only places the brand art appears inside the app. |

## Type

Always the system font (SF Pro, SF Mono for code, SF Pro Rounded for numbers that tick).
Use the macOS text styles, never point sizes:

| Style | Size | Used for |
|---|---|---|
| `.largeTitle` | 26 | Big readouts: the countdown, the stopwatch |
| `.title` / `.title2` / `.title3` | 22 / 17 / 15 | Page titles, stat values |
| `.headline` | 13 bold | Row titles in the tour, group titles in Settings |
| `.body` | 13 | Banner titles, countdowns in the notch |
| `.callout` | 12 | List rows, tab icons, compact titles |
| `.subheadline` | 11 | Secondary lines, buttons inside the island |
| `.caption` | 10 | Section labels, metadata, timestamps |

Weights: `.semibold` for emphasis, `.regular` for reading. Use `.monospacedDigit()` for any
number that changes. Section labels are sentence case (Apple's current style), not all caps.

Numbers that are identifiers (ports, PIDs, build numbers) are shown with `Text(verbatim:)`:
`Text("\(port)")` formats them for the user's locale and shows port 42303 as "42,303".
Quantities (item counts, sizes) keep the localized formatting. Commands in help text are
Markdown code (`` `skydock run` ``) in a `Text` literal, which renders them in SF Mono; text
from variables is never parsed as Markdown.

## Color

- **Accent:** the user's choice in Settings → Appearance. "System" follows the accent color
  chosen in System Settings. The default is Sky, the brand blue.
- **Status:** `.success`, `.warning`, `.failure` map to `systemGreen`, `systemOrange` and
  `systemRed`, which adapt to Light and Dark Mode.
- **Island hierarchy:** `islandPrimary` (100 %), `islandSecondary` (62 %), `islandTertiary`
  (40 %), `islandCard` (7 %), `islandFill` (8 %), `islandSeparator` (10 %). With Increase
  Contrast these become 85 %, 68 %, 14 %, 16 % and 30 %.
- **Brand:** `brandDaybreak`, `brandSky`, `brandDeepSky`, `brandDusk`, `brandInk`,
  `brandNightTop`, `brandNightBottom`. Only for brand moments (tour, About, icon tiles).

## Spacing, shape and size

- Spacing on a 4-point grid: `DS.Space.xxs` 2, `xs` 4, `s` 8, `m` 12, `l` 16, `xl` 20, `xxl` 24.
- Corners are always continuous (`RoundedRectangle.continuous(_:)`): `DS.Radius.small` 6
  (thumbnails), `control` 8 (buttons, fields, tab highlight), `group` 10 (Settings groups),
  `card` 14 (island cards).
- Click targets in the island are at least 24 pt tall.

## Motion

- `DS.Motion.island(style)` opens, closes and resizes the island with the spring the user
  picked (Bouncy, Smooth or Snappy).
- `DS.Motion.hover` (0.12 s) and `DS.Motion.press` (0.08 s) for feedback; buttons scale to
  96 % while pressed.
- The selected tab's highlight slides to the new tab (`matchedGeometryEffect`).
- **Reduce Motion:** the island cross-fades instead of springing and scaling, pressed buttons
  don't scale, the attention dot stops pulsing and the tour's pages fade instead of sliding.

## Accessibility

- Every icon-only control has an accessibility label and a tooltip.
- Section labels and group titles carry the header trait; selected tabs carry the selected
  trait; the tour's page dots read as "Page 1 of 3".
- Increase Contrast raises the island's secondary text, fills and separators.
- Status shown in color also gets a symbol or text where there is room (checkmark, warning,
  cross); tab badges also expose "Has updates" to VoiceOver.

## Components

| Component | Use |
|---|---|
| `Card` | Grouped content inside the island |
| `SectionLabel` | Small title above a card's content |
| `IslandButtonStyle`, `IconButton`, `PillButton` | Buttons in the island, with hover and press states |
| `IslandSearchField` | Search in Clipboard and other lists |
| `EmptyStateView` | Every tab's "nothing here yet" state, with an optional action |
| `SettingsGroup`, `SettingRow`, `ToggleRow` | Grouped rows in Settings, separated by hairlines |
| `SettingsTile` | White symbol on a colored tile (sidebar, tour) |
| `AccentSwatch` | Accent color picker |
| `BrandSky`, `CloudBank`, `StarField` | The brand's sky and clouds (stars at night), for the tour and About |
| `BrandGlyph` | The menu bar icon, drawn as a vector template |
| `UninstallSheet` | Confirmation and step-by-step progress for Uninstall and Erase All Data |

## Destructive actions

Anything that removes data asks first, in a sheet that lists exactly what will go (with sizes
and paths, not "all data"). Cancel answers Escape; the destructive button is red and is never
the default, so Return can't confirm by accident. Once it starts, each step shows its state
(waiting, in progress, done, nothing to remove, or needs you), and a step that needs the person
says in one sentence what's left for them to do.

## Checking your work

`SkyDock --render-snapshots <dir>` renders every island state, every Settings page, the
welcome tour, and Dark Mode variants with demo data. CI does this on Apple silicon and Intel
and uploads the images, so a design change can be reviewed without a Mac.

Snapshots are drawn offscreen, so a few AppKit controls don't look quite as they do on
screen: switches and the selected sidebar row can appear gray instead of the accent color,
and pop-up buttons can appear empty. Check those in the running app. Island snapshots have a
transparent area around the island; Settings, sheets and the tour are drawn on the window
background.

## Wording

SkyDock's notch is a "live island" or just "the island". Don't describe it with Apple
trademarks such as "Dynamic Island", and don't use Apple's SF fonts or artwork in static
images (the brand renders use Inter; see `Brand/README.md`).
