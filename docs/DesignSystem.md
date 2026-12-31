# SkyDock design system

SkyDock's look is [AffectUI](https://github.com/flohoeller/affectui)'s "clean" style, carried
over to native SwiftUI: quiet neutral surfaces, hairline edges with a soft lift, near-black main
buttons (near-white in Dark Mode), and color kept for status. How it behaves still follows
Apple's [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/)
for macOS. The colors and controls live in `Sources/SkyDockApp/Support/AffectUI.swift`, spacing,
corners and motion in `Support/DesignSystem.swift`; views use them instead of literal values.
AffectUI is a React library under the MIT license: SkyDock uses its values, not its code (see
[`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md)). The brand (icon, glyph, colors) is
documented in [`Brand/README.md`](../Brand/README.md).

Three rules decide most questions:

1. **Neutral first.** Backgrounds, icons, tabs, buttons and selection have no color. If a
   screen reads well in gray, it's done.
2. **Color means something.** Orange needs you, red failed, green worked, sky blue is live.
   Agents, apps and artwork keep their own colors, because that's how you recognize them.
3. **One main action.** One solid button in a view; everything else is white with a hairline, or
   quiet until you point at it.

## Surfaces

| Surface | Look | Why |
|---|---|---|
| The island | Always black, AffectUI's dark palette on top | It extends the notch's hardware black, on any wallpaper and in Light or Dark Mode. |
| Settings | A column of white cards on a soft canvas, a sidebar with plain icons | One group per card, rows divided by hairlines. |
| Welcome tour, About | The same cards, plus the brand sky | The only places the brand art appears inside the app. |
| Command Bar, Quick Ask | A solid floating panel with a footer of key hints | Text on it stays readable over any wallpaper. |
| Agents window | Sidebar with search, a toolbar for each chat or automation, an inspector for Notes & Files | Works like Mail or Notes, so chats are familiar to read and manage. |

## Liquid Glass

On macOS 26 the system draws the windows' sidebars and toolbars in
[Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/liquid-glass), and
SkyDock leaves those to it. Everything SkyDock draws is solid: cards, panels, buttons, the
message box and the bars at the end of a page.

- **Windows keep their system structure.** Settings and the Agents window are a
  `NavigationSplitView`; a chat's title, details and actions are its toolbar
  (`navigationTitle`, `navigationSubtitle`, `toolbar`), search is `searchable` in the sidebar,
  and Notes & Files is an `inspector`.
- **Views don't check versions.** The helpers in `DesignSystem.swift` check
  `#if compiler(>=6.2)` so older toolchains still build SkyDock, and
  `#available(macOS 26.0, *)` for the runtime.

The design an app gets depends on the SDK it records when it's linked. `scripts/build-app.sh`
names the SDK for the linker (SwiftPM alone records the deployment target, macOS 13, and the
app would run in the old design) and, with `MIN_SDK=26` as in CI, fails if the result is older.
CI builds releases with Xcode 26 on macOS 26 and smoke-tests them on macOS 15.

## Type

Always the system font (SF Pro, and SF Mono for code and tool names).
Use the macOS text styles; only page titles and stat values have sizes of their own:

| Style | Size | Used for |
|---|---|---|
| `.largeTitle` | 26 | Big readouts: the countdown, the stopwatch |
| `.title` / `.title2` / `.title3` | 22 / 17 / 15 | Page titles, stat values |
| `.headline` | 13 bold | Row titles in the tour, group titles in Settings |
| `.body` | 13 | Banner titles, countdowns in the notch |
| `.callout` | 12 | List rows, compact titles |
| `.subheadline` | 11 | Secondary lines, buttons inside the island |
| `.caption` | 10 | Section labels, metadata, timestamps |

Weights: `.medium` for emphasis and labels, `.semibold` for titles, `.regular` for reading. Use `.monospacedDigit()` for any
number that changes. Section labels are sentence case (Apple's current style), not all caps.

Numbers that are identifiers (ports, PIDs, build numbers) are shown with `Text(verbatim:)`:
`Text("\(port)")` formats them for the user's locale and shows port 42303 as "42,303".
Quantities (item counts, sizes) keep the localized formatting. Commands in help text are
Markdown code (`` `skydock run` ``) in a `Text` literal, which renders them in SF Mono; text
from variables is never parsed as Markdown.

## Color

- **Window tokens** (`Color.ui…`), each with a light, a dark and an Increase Contrast version:

  | Token | Use |
  |---|---|
  | `uiCanvas`, `uiSurface`, `uiRaised`, `uiSidebar` | The window, the cards on it, what floats over it, a sidebar SkyDock draws |
  | `uiInk`, `uiMuted`, `uiFaint`, `uiPlaceholder` | Text: main, secondary, small print, placeholders |
  | `uiLine`, `uiEdge`, `uiEdgeStrong`, `uiEdgeFocus` | Dividers, card edges, edges on hover, the field you're typing in |
  | `uiWash`, `uiFill`, `uiFillStrong` | Hover, selection, pressed and tracks |
  | `uiPrimary`, `uiOnPrimary` | The main button, and what's on it |
  | `uiAccent`, `uiFocus` | What's live or in progress, and the keyboard focus ring |

- **Parts have no colors.** A part is known by its icon and its name (`FeatureArea.tint` and
  `DockTab.tint` are the ink color). There's no accent setting.
- **Agents:** each agent has its brand color (`AgentKind.tint`; Gemini's symbol runs blue to
  purple to rose). When the agent's Mac app is installed, `AgentIcon` shows that app's icon,
  read from macOS; SkyDock ships no other company's artwork, and docs renders turn this off.
- **Status:** `UITone` has a text color and a soft background for each state, with
  `.success`, `.warning` and `.failure` for icons. They always mean the same thing: green that
  something worked or is healthy, orange that it needs you, red an error. The one other use of
  red is a destructive button. The words beside a status icon stay `uiMuted`.
- **Island hierarchy:** `islandPrimary` (100 %), `islandSecondary` (62 %), `islandTertiary`
  (55 %), `islandCard` (6.5 %), `islandCardEdge` (9 %), `islandFill` (8 %, hover and selection),
  `islandSeparator` (10 %), `islandCardHover` (12 %), `islandPressed` (18 %) and
  `islandStroke` (20 %, outlines such as swatches and the Shelf's drop zone). With Increase
  Contrast the ones after `islandPrimary` become 85 %, 72 %, 14 %, 28 %, 16 %, 30 %, 22 %,
  30 % and 45 %. Island views use these, never a raw `Color.white.opacity(…)`, so they all
  follow Increase Contrast.
- **Brand:** `brandDaybreak`, `brandSky`, `brandDeepSky`, `brandDusk`, `brandInk`,
  `brandNightTop`, `brandNightBottom`. Only for brand moments
  (tour, About), and `brandSky` for what's live in the island.

## Spacing, shape and size

- Spacing on a 4-point grid: `DS.Space.xxs` 2, `xs` 4, `s` 8, `m` 12, `l` 16, `xl` 20, `xxl` 24.
- Corners are always continuous (`RoundedRectangle.continuous(_:)`): `DS.Radius.small` 6
  (thumbnails, chips, blocks nested in a card), `control` 8 (buttons and fields), `group` 10
  (code, tables and tool calls), `panel` 12 (cards in windows) and `card` 16 (island cards).
  Nothing is a capsule except switches, badge dots and progress bars.
- A card is `uiSurface` with a one-pixel `uiEdge` and a very soft shadow (`uiCard`). Never
  stack cards: inside one, group with hairlines or a `uiFill` block.
- Click targets in the island are at least 24 pt tall.

## The open island

- **Shape.** `NotchShape` turns every corner with a smooth curve, like Apple's continuous
  corners, so the island reads as part of the hardware: concave ears where it meets the top
  edge, and 28 pt bottom corners. The content is flattened (`.compositingGroup()`) before it's
  clipped to that shape: clipped straight to a curved path, some SF Symbols lose their color
  and draw white. The drop shadow is tight (5 pt, 35 % black): it lifts the island off a light
  wallpaper without leaving a dark halo on a dark one.
- **One inset.** Content sits 12 pt (`NotchViewModel.contentInset`) from the island's sides and
  bottom. Cards use 28 − 12 = 16 pt corners, so they're concentric with the island's.
- **Cards.** `Card`, or `.islandCard()` for anything card-shaped: a 7 % white fill with a
  hairline edge, which gives each card a shape on the black. Tiles beside a card use the same
  radius, so a row reads as one set.
- **Tabs.** Tab icons are gray and have no background; the open tab is a near-white chip
  with a dark icon, so it's the one bright thing in the row. Tabs shrink only where the island
  is too narrow to fit them all. Pin, the only control, sits last, after a hairline divider in a
  button-wide slot. With a notch, the row is split so both sides of the camera hold the same
  number of slots and end the same distance from it; the row is the notch's height, and at least
  34 pt. The first and last buttons line up with the cards' edges. There's no Settings button:
  Settings opens from the menu bar icon, the Command Bar and ⌘,. Badge dots have a black ring.
- **Fill the space, never cut a row.** Each tab is laid out for the island's fixed height:
  tiles and lists grow to fill it, and lists that can scroll show whole rows where they can,
  with a fade where they can't.

## Motion

- `DS.Motion.island(style)` opens, closes and resizes the island with the spring the user
  picked (Bouncy, Smooth or Snappy).
- `DS.Motion.hover` (0.12 s) and `DS.Motion.press` (0.08 s) for feedback; buttons scale to
  96 % while pressed.
- `DS.Motion.content` and `selection` use AffectUI's curve: a quick start and a long, soft stop.
- What's working moves: eight rays light up in turn (`UISpinner`) and light passes over the
  words (`UIShimmerText`). Nothing else loops.
- The selected tab's highlight slides to the new tab (`matchedGeometryEffect`).
- **Reduce Motion:** the island cross-fades instead of springing and scaling, pressed buttons
  don't scale, the attention dot stops pulsing, shimmering text and rays stay still and the tour's pages fade instead of sliding.

## Accessibility

- Every icon-only control has an accessibility label and a tooltip.
- Section labels and group titles carry the header trait; selected tabs carry the selected
  trait; the tour's page dots read as "Step 1 of 4".
- Increase Contrast raises the island's secondary text, fills and separators.
- Status shown in color also gets a symbol or text where there is room (checkmark, warning,
  cross); tab badges also expose "Has updates" to VoiceOver.

## Components

| Component | Use |
|---|---|
| `Card`, `.islandCard()` | Grouped content inside the island; the card surface for anything card-shaped |
| `SectionLabel` | Small title above a card's content |
| `IslandButtonStyle`, `IconButton`, `PillButton` | Buttons in the island, with hover and press states |
| `IslandSearchField` | Search in Clipboard and other lists |
| `EmptyStateView` | Every tab's "nothing here yet" state, with an optional action |
| `UIForm`, `UISection` | A page or a sheet's fields: a column of titled cards whose rows are divided by hairlines |
| `SettingsPage`, `SettingsGroup`, `SettingRow`, `ToggleRow`, `SelectRow`, `FieldRow` | A Settings page, a section, and its rows |
| `.uiPrimary`, `.uiSecondary`, `.uiGhost`, `.uiDanger`, `.uiIcon`, `.uiLink` | Buttons in windows. `.uiWindow()` on a window's or sheet's root makes white the default, and the button that answers Return solid |
| `UISegmented`, `MenuPicker`, `UITextField`, `UIStepper`, `.uiSwitch`, `.uiRow` | Controls |
| `UIBadge`, `UIKbd`, `UITile` | A status or a count, a key, and an icon on a small tile |
| `UISpinner`, `UIShimmerText`, `UIProgressBar` | Work in progress |
| `GlowBackdrop` | The soft light behind the start screen, and nowhere else |
| `PermissionRow`, `PermissionAccessControl` | A permission with its purpose, uses and Allow… button (Settings and the tour) |
| `AgentIcon` | An AI agent: its app's icon when installed, otherwise its symbol in its color |
| `BrandSky`, `CloudBank`, `StarField` | The brand's sky and clouds (stars at night), for the tour and About |
| `BrandGlyph` | The menu bar icon, drawn as a vector template |
| `UninstallSheet` | Confirmation and step-by-step progress for Uninstall and Erase All Data |
| `StatusNote` | One line of status in a window (info, success, warning, error): the symbol in the status color, the words `uiMuted` (red for errors) |
| `.detailChrome(title:subtitle:)`, `.sidePanel(isPresented:)` | An Agents window pane's toolbar and its inspector (a chat's Notes & Files, an automation's runs). While rendering snapshots they draw a header and a plain column instead. |
| `SheetButtons`, `.sheetButtonSize()` | A sheet's bottom row: an optional note on the left, then Cancel and the main action, large (`.sheetButtonSize()` for a row of its own) |
| `.contentCard(tone:radius:padding:)` | A card in a window's content; a status tint for a request or an error |
| `TextArea` | A paragraph-sized text box with a placeholder and a focus outline |

## Destructive actions

Anything that removes data asks first, in a sheet that lists exactly what will go (with sizes
and paths, not "all data"). Cancel answers Escape; the destructive button is red and is never
the default, so Return can't confirm by accident. Once it starts, each step shows its state
(waiting, in progress, done, nothing to remove, or needs you), and a step that needs the person
says in one sentence what's left for them to do.

## Checking your work

`SkyDock --render-snapshots <dir>` renders every island state, every Settings page, the
welcome tour, and Dark Mode variants with demo data. CI does this on Apple silicon and Intel
and uploads the images, so a design change can be reviewed without a Mac. Render with a build
that records the macOS 26 SDK (the app `scripts/build-app.sh` makes; see CONTRIBUTING for a
debug build): one that doesn't draws every system control in macOS 15's style, which hides
mismatches such as rectangular buttons.

Snapshots are drawn offscreen, so a few things don't look quite as they do on screen: the
system's own pop-ups can appear empty, and the window server draws Liquid Glass, so snapshots
can't capture it. While rendering, `LiquidGlass.isSuppressed` makes Settings and the Agents
window draw their sidebars as plain columns, and the Agents window draws each pane's toolbar as a
header above it. Check sidebars and toolbars in the running app. Island snapshots have a
transparent area around the island; Settings, sheets and the tour are drawn on the window
background.

## Wording

SkyDock's notch is a "live island" or just "the island". Don't describe it with Apple's
product names or trademarks, and don't use Apple's SF fonts or artwork in static
images (the brand renders use Inter; see `Brand/README.md`).
