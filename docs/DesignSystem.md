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
| Settings | Standard window, sidebar with colored icon tiles, the system's grouped form | Matches System Settings on every macOS version, so it's familiar. |
| Welcome tour, About | System window plus the brand sky | The only places the brand art appears inside the app. |
| Command Bar | Liquid Glass on macOS 26, the popover material before | A floating control, like Spotlight. |
| Agents window | Standard window: sidebar with search, a toolbar for each chat or automation, an inspector for Notes & Files | Works like Mail or Notes, so chats are familiar to read and manage. |

## Liquid Glass

On macOS 26 SkyDock uses Apple's [Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/liquid-glass)
design; on macOS 13–15 it keeps the look those versions have. Following Apple's guidance:

- **Glass is for controls and navigation, never content.** It's on the Settings sidebar and
  window chrome (drawn by the system), the tour's bottom bar and its buttons, the Command
  Bar, and in the Agents window on its toolbar, the chat's message box and the automation
  editor's Save bar. Settings rows, the tour's groups, chat messages and the island's content
  stay on standard backgrounds.
- **The island stays black.** It reads as part of the notch, and an always-on glass surface
  would cost GPU time for no gain.
- **Standard components first.** Settings is a `Form` with `.formStyle(.grouped)` inside a
  `NavigationSplitView`, so the system draws its sections, rows, switches and sidebar for each
  macOS version. The Agents window is a `NavigationSplitView` too: a chat's title, details and
  actions are its toolbar (`navigationTitle`, `navigationSubtitle`, `toolbar`), search is
  `searchable` in the sidebar, Notes & Files is an `inspector`, and empty panes are
  `ContentUnavailableView`. SkyDock draws its own only where there's no system component (the tour's
  groups use `Color.groupFill`, the same fill as the system's sections).
- **One switch per feature.** The helpers in `DesignSystem.swift` (`prominentGlassButtonStyle()`,
  `glassButtonStyle()`, `bottomBar(_:)`, `glassSurface(in:fallback:)`) check `#if compiler(>=6.2)`
  so older toolchains still build SkyDock, and `#available(macOS 26.0, *)` for the runtime.
  Views don't check versions themselves.
- **Concentric corners.** A shape inside a rounded container uses the container's radius minus
  the inset between them (for example the Command Bar's selected row, or a command inside an
  approval card: 16 − 10 = 6).
- **Buttons are capsules.** Liquid Glass's controls are capsules, so on macOS 26 every bordered
  button in SkyDock's windows is too: `.capsuleButtons()` on a window's or a sheet's root sets
  it for everything inside, the glass buttons in bars are capsules already, and a sheet's
  buttons are large (`SheetButtons`), like the system's dialogs. macOS 13–15 keep their
  rounded bezel. Links (**Transcript**, **Show more**) stay links.
- **One card, one text box.** Window content uses `contentCard()` (the system's section fill
  and separator, 16-pt corners, like the message box and your messages); blocks inside an
  answer's text, such as code and tables, use 10-pt corners. A paragraph of input (a prompt,
  a note) goes in a `TextArea`: rounded, with a hairline that turns to the accent color while
  you type.
- **Accessibility comes from the system.** Glass follows Reduce Transparency and Increase
  Contrast on its own; don't add custom tints that would fight them.

The design an app gets depends on the SDK it records when it's linked. `scripts/build-app.sh`
names the SDK for the linker (SwiftPM alone records the deployment target, macOS 13, and the
app would run in the old design) and, with `MIN_SDK=26` as in CI, fails if the result is older.
CI builds releases with Xcode 26 on macOS 26 and smoke-tests them on macOS 15.

## Type

Always the system font (SF Pro, SF Mono for code, SF Pro Rounded for numbers that tick).
Use the macOS text styles, never point sizes:

| Style | Size | Used for |
|---|---|---|
| `.largeTitle` | 26 | Big readouts: the countdown, the stopwatch |
| `.title` / `.title2` / `.title3` | 22 / 17 / 15 | Page titles, stat values |
| `.headline` | 13 bold | Row titles in the tour, group titles in Settings |
| `.body` | 13 | Banner titles, countdowns in the notch |
| `.callout` | 12 | List rows, compact titles |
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

- **Part colors:** every part has its own built-in color (`FeatureArea.tint`, `DockTab.tint`),
  the same in its Settings tile, its tour tile, its island tab, its buttons and progress, its
  live activities and its Command Bar entries: Home rose, Shelf blue, Clipboard teal,
  Developer mint, AI agents violet, Timers orange, System purple, Quick Actions cyan, Notes
  brown, Mirror indigo, Volume & Brightness sky. A feature that lives in a tab takes that
  tab's color (Battery & Charging in System, Keep Awake in Developer). They're system colors
  where one fits, plus `rose` and `violet` (Apple's pink reads as red on the black island),
  all legible there. No part uses red, yellow or green: those are kept for status. There's
  no accent setting; Settings and the tour leave their controls to the accent color chosen in
  System Settings, as Apple recommends. Plain notices from scripts use `brandSky`, and so
  does a Pomodoro break.
- **Agents:** each agent has its brand color (`AgentKind.tint`; Gemini's symbol runs blue to
  purple to rose). When the agent's Mac app is installed, `AgentIcon` shows that app's icon,
  read from macOS; SkyDock ships no other company's artwork, and docs renders turn this off.
- **Status:** `.success`, `.warning`, `.failure` map to `systemGreen`, `systemYellow` and
  `systemRed`, which adapt to Light and Dark Mode. They always mean the same thing: green
  that something worked or is healthy, yellow a warning, red an error. The one other use of
  red is a destructive button, as Apple recommends. Yellow fills take dark text (the Command
  Bar's "press ↩ again" row); in light windows, yellow marks the icon and the words stay
  `.secondary`, because yellow text is hard to read on white.
- **Island hierarchy:** `islandPrimary` (100 %), `islandSecondary` (62 %), `islandTertiary`
  (52 %), `islandCard` (7 %), `islandCardEdge` (7 %), `islandFill` (8 %, hover and selection),
  `islandSeparator` (10 %), `islandCardHover` (12 %), `islandPressed` (18 %) and
  `islandStroke` (20 %, outlines such as swatches and the Shelf's drop zone). With Increase
  Contrast the ones after `islandPrimary` become 85 %, 68 %, 14 %, 28 %, 16 %, 30 %, 22 %,
  30 % and 45 %. Island views use these, never a raw `Color.white.opacity(…)`, so they all
  follow Increase Contrast.
- **Brand:** `brandDaybreak`, `brandSky`, `brandDeepSky`, `brandDusk`, `brandInk`,
  `brandNightTop`, `brandNightBottom`. Only for brand moments (tour, About, icon tiles).

## Spacing, shape and size

- Spacing on a 4-point grid: `DS.Space.xxs` 2, `xs` 4, `s` 8, `m` 12, `l` 16, `xl` 20, `xxl` 24.
- Corners are always continuous (`RoundedRectangle.continuous(_:)`): `DS.Radius.small` 6
  (thumbnails), `control` 8 (fields and small icon buttons), `group` 10 (the tour's groups;
  Settings sections are drawn by the system), `card` 16 (island cards). Labelled buttons and
  the selected tab are capsules, the shape macOS 26 uses for buttons.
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
- **Round buttons.** The tab bar and the tool buttons in Actions share one look: a 27 pt circle
  with the card fill and edge, and a 12 pt icon (`DockBarMetrics`). Tabs shrink only where the
  island is too narrow to fit them all. Tab icons are in their part's color; the open tab's
  icon fills in and its circle fills softly with that color. Pin, the only control, stays gray
  and sits last, after a hairline divider in a button-wide slot. With a notch, the row is split
  so both sides of the camera hold the same number of slots (six and six with every tab
  shown) and end the same distance from it; the row is the notch's height, and at least
  34 pt. The first and last buttons line up with the cards' edges. There's no Settings button:
  Settings opens from the menu bar icon, the Command Bar and ⌘,.
  Badge dots sit on the circle's rim with a black ring.
- **Fill the space, never cut a row.** Each tab is laid out for the island's fixed height:
  tiles and lists grow to fill it, and lists that can scroll show whole rows where they can,
  with a fade where they can't.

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
| `SettingsGroup`, `SettingRow`, `ToggleRow` | A section of a Settings form, and its rows |
| `PermissionRow`, `PermissionAccessControl` | A permission with its purpose, uses and Allow… button (Settings and the tour) |
| `SettingsTile` | White symbol on a colored tile (sidebar, tour) |
| `AgentIcon` | An AI agent: its app's icon when installed, otherwise its symbol in its color |
| `BrandSky`, `CloudBank`, `StarField` | The brand's sky and clouds (stars at night), for the tour and About |
| `BrandGlyph` | The menu bar icon, drawn as a vector template |
| `UninstallSheet` | Confirmation and step-by-step progress for Uninstall and Erase All Data |
| `StatusNote` | One line of status in a window (info, success, warning, error): the symbol in the status color, the words `.secondary` (red for errors) |
| `.detailChrome(title:subtitle:)`, `.sidePanel(isPresented:)` | An Agents window pane's toolbar and its inspector (a chat's Notes & Files, an automation's runs). While rendering snapshots they draw a header and a plain column instead. |
| `.capsuleButtons()` | macOS 26's capsule shape for every bordered button in a window or sheet |
| `SheetButtons`, `.sheetButtonSize()` | A sheet's bottom row: an optional note on the left, then Cancel and the main action, large on macOS 26 (`.sheetButtonSize()` for a row of its own) |
| `.contentCard(tint:radius:padding:)` | A card in a window's content; a status tint for a request or an error |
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

Snapshots are drawn offscreen, so a few things don't look quite as they do on screen:
switches, prominent buttons and the selected sidebar row can appear gray instead of their
color, and
pop-up buttons can appear empty. The window server draws Liquid Glass, so snapshots can't
capture it: while rendering, `LiquidGlass.isSuppressed` makes glass parts draw their macOS
13–15 look, Settings and the Agents window draw their sidebars as plain columns, and the
Agents window draws each pane's toolbar as a header above it. Check glass and toolbars in the
running app. Island snapshots have a
transparent area around the island; Settings, sheets and the tour are drawn on the window
background.

## Wording

SkyDock's notch is a "live island" or just "the island". Don't describe it with Apple's
product names or trademarks, and don't use Apple's SF fonts or artwork in static
images (the brand renders use Inter; see `Brand/README.md`).
