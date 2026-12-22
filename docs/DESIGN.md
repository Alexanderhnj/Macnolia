# Macnolia design system

How every screen is built. The code lives in `Packages/DesignSystem`; a Debug build has a live
gallery of every component (Debug menu, Design Gallery, ⌥⌘G, or launch with `--gallery`).

## 1. Colour

- **Brand: glacier blue** (`AccentHue.brand`, hue 0.585, saturation 0.62): clear sky to deep
  ocean glass, with frost (`AccentHue.frost`, 0.56 / 0.22) for the cool white of the petal tips.
  Deliberately less saturated than system blue, and never pink or purple. The app's
  `AccentColor` (selection, focus rings, standard controls) is the same blue.
- **One hue per module** (`AccentHue`, Palette.swift), derived around the brand. Cool modules sit
  next to it; the warm ones are its complements and mark the modules about your own files:

  | Module | Name | Hue / saturation |
  |---|---|---|
  | Home | glacier (brand) | 0.585 / 0.62 |
  | Caches & Toolchains | deep ocean | 0.625 / 0.62 |
  | Duplicates | harebell | 0.612 / 0.44 |
  | Performance | seafoam | 0.465 / 0.58 |
  | Updater | kelp | 0.37 / 0.50 |
  | Space Map | sand | 0.125 / 0.58 |
  | Old & Large | amber | 0.075 / 0.66 |
  | Uninstaller | coral | 0.034 / 0.62 |
  | Dev mode | electric cyan | 0.535 / 0.86 |

- The backdrop drifts between the hue and its near neighbours, so the brand backdrop
  stays between lagoon and ocean. Blues only drift toward teal, never lavender, and coral sits on
  an apricot ground, because a whole window of coral reads as pink. A finished scan or clean lets
  some fresh green in at the edges.
- The hue is set once per screen with `.moduleAccent(_:)`. Surfaces, buttons, segmented
  controls and badges read it from the environment, so a screen is one family of colour.
- Each hue has `color`, `soft` (text on dark), `deep` (text on light) and `prominent(scheme)`
  (the primary button tint). `prominent` darkens light hues (lagoon, seafoam, kelp, sand) until
  white text reaches 4.5:1; `deep` on white is at least 6.3:1 for every hue.
- Status colours: success green, warning amber, danger red. Used only for state, never decoration.

## 2. Surfaces

No grey boxes. Five named surfaces, all translucent over the living backdrop, faintly tinted
with the module hue, with a hairline edge. Use `.surface(_:)`.

| Surface | Use | Light | Dark | Radius | Shadow |
|---|---|---|---|---|---|
| window | the backdrop itself; content sits straight on it | nothing drawn | nothing drawn | 0 | none |
| panel | a large region holding other content (side lists, release notes) | white 40 % + hue 4 % | white 4.5 % + hue 5 % | 20 | soft, 18 pt |
| card | a raised block (a list of rows, a chart, a form) | white 58 % + hue 3.5 % | white 6 % + hue 4.5 % | 16 | soft, 14 pt |
| row | one line in a card; drawn only on hover or selection | hover white 42 %, selected 72 % + hue 12 % | hover 5 %, selected 9 % + hue 16 % | 10 | none |
| inset | a recessed well (notes, a path, a gauge track) | white 45 % + hue 7 % | black 18 % + hue 6 % | 10 | none |

- Edges: white 75 % hairline (light), white 9 % (dark). Selected rows get a hue edge.
- Reduce Transparency turns every surface nearly opaque; nothing else changes.
- Never nest a card in a card. A panel may hold cards; a card holds rows and insets.

## 3. Glass

Liquid Glass is for things you touch and things that float, not for content blocks.

- Glass: buttons (primary, secondary, destructive), the segmented control track, stat tiles,
  the sidebar selection, the breadcrumb capsule, the floating action bar, the status capsule,
  and Home's "More, if you want it" cards (each card is one button, so nothing glass sits inside it).
- Not glass: cards, panels, rows, lists, notes. They are surfaces (section 2).
- **Never let two glass shapes touch.** Neighbouring buttons keep at least 10 pt between them
  and are never put in a shared `GlassEffectContainer`, so they do not melt into each other.
- **Never put glass on glass.** The segmented control's sliding pill is a solid tint, not glass.
- macOS draws glass neutral grey while the window is inactive. That is system behaviour; do not
  fight it with extra tint.

### Older systems

Liquid Glass exists from macOS 26; Macnolia runs from macOS 15. Never call `glassEffect`,
`GlassEffectContainer`, `scrollEdgeEffectStyle`, `safeAreaBar`, `sharedBackgroundVisibility` or
`ToolbarSpacer` directly. Use the wrappers in `DesignSystem/Compatibility.swift` (`glass`, `glassID`,
`GlassGroup`, `scrollEdge`, `edgeBar`, `plainToolbar`), which fall
back to a material with a hairline. Launch with `--legacy-look` to see the fallback on a new system.

## 4. Type

| Role | Font |
|---|---|
| Hero number | SF Rounded 76 semibold, monospaced digits, rolling |
| Screen title | SF Rounded 24 bold |
| Supporting line | SF 12.5, secondary |
| Section header | SF 10.5 semibold, uppercase, tracked 0.6, secondary, with a rolling count |
| Row title / detail | SF 13 medium / SF 11 secondary |
| Size in a row | SF Rounded 14 semibold, monospaced digits, right-aligned, min 64 pt |
| Badge | SF 10 semibold |

Numbers that change use `.contentTransition(.numericText(value:))` with `Motion.count`.

## 5. Layout

- Spacing scale: 2, 4, 8, 12, 16, 24, 32, 48 (`Spacing`).
- Page grid (`Layout`): page margin 24, gutter 14 between columns, tiles and cards, row gap 2,
  card padding 12, side column 280–340 pt (36 % of the width, clamped), 84 pt kept free at the
  bottom for the floating action bar.
- The window is at least 980 × 660. Every screen must work at that size and at 1240 × 820.
  Headers wrap their stat tiles under the title when there is no room (`ViewThatFits`).

### Header anatomy (`ModuleHeader`)

Emblem (46 pt, orbiting symbols while working) · title · optional info button · optional one
line of state · stat tiles on the right (glass, rolling numbers, at most four).

### Row anatomy (`ListRow`)

28 pt icon · title (and optional one-line detail) · spacer · trailing size and control.
Minimum height 44 pt, 12 pt side padding, hover and selection from the row surface.

## 6. Controls

### Buttons (`.buttonStyle(.action(role, size))`)

| Role | Look | Rule |
|---|---|---|
| primary | glass tinted with the module hue, white text | **at most one per screen**, always bottom-right in the action bar (exception: `HeroButton`, the one centred button on Home and the landings) |
| secondary | clear glass | everything else a user might want next |
| tertiary | hue text, no glass, faint fill on hover | small, frequent, low-stakes actions in rows and headers |
| destructive | red-tinted glass | reserved for removal in phase 3; nothing uses it yet |

| Size | Height | Use |
|---|---|---|
| small | 24 | in rows, headers, footers |
| regular | 30 | in cards and panes |
| large | 38 | the action bar and empty states |

Icons always sit before the title. Pressed scale 0.97; disabled opacity 0.45 with a help text
saying why.

### Toolbar buttons (`.buttonStyle(.toolbarIcon)`, `ToolbarIcon { }`)

Every icon button in the window toolbar (sidebar, Back, Scan Again, Map Again, scope menus)
uses one style: a 28 pt glass circle, a 12 pt semibold symbol, icon only (the title stays for
the tooltip and VoiceOver). It is tinted with the chrome accent (`\.chromeAccent`): brand blue
in General, cyan in Dev; the symbol uses the accent's `deep` shade in light and `soft` in dark.
Wrap the item's content in `ToolbarIcon { }` and give the `ToolbarItem`
`.sharedBackgroundVisibility(.hidden)`, so each button is its own glass and never merges with
its neighbour. Pressed scale 0.92; disabled opacity 0.4.

### Sidebar and the hub switch (`SidebarView`, `HubSwitch`)

Five entries per mode (`AppModule.Hub`), 212 pt wide, each with a live figure on the right only
when there is something to do, or a pulsing dot while it works. An entry that holds more than
one screen (Files: Large & Old, Duplicates) shows a segmented control centred in the toolbar.
Above the disk gauge, one row in words leads to Developer Tools and back; ⇧⌘D does the same.

### Segmented control (`SegmentedControl`)

The only segmented control. A glass capsule, same heights as the buttons, with a tinted pill
that slides between options on `Motion.pill`. Used for Performance tabs, the Space Map view,
the Uninstaller tabs, sort orders and the Settings background-effects choice. For filters and
choices with more than four options, use a standard menu `Picker` instead.

### Badge (`Badge`)

The only small capsule: 18 pt high, tint at 15 % behind text in the tint (darkened in light
mode so pale hues stay readable). Tiers (Safe, Review), sources (App Store, Homebrew, Sparkle),
states (Keep, Clone, Low).

## 7. Formats (`Formats`)

| Kind | Format | Example |
|---|---|---|
| Size | decimal units like Finder; zero is "0 bytes" | 12.3 GB |
| Count | number and noun, singular or plural | 1 file, 12 files |
| Date | relative, with the absolute date on hover (`DateLabel`) | 3 days ago |
| Path | home as `~`, truncated in the middle, reveal button on hover (`PathLabel`) | ~/Library/…/Cache |
| Duration | one decimal under 10 s, whole seconds under 90 s, then minutes | 0.4 s, 31 s, 2 min |

All numbers follow the Mac's locale (decimal comma in Danish).

## 8. States (`StateView`)

One component for the three non-list states, centred, with the module emblem
(`ModuleEmblem`: a magnolia in the module's hue with its tile at the foot):

- **empty**: emblem with a green check, one line ("No duplicates"), optional action.
- **loading**: the flower opening and closing, one line, a detail line that rolls, optional progress.
- **permission**: emblem with a lock, one line, the one action that fixes it.

## 9. Motion

| Token | Spring | Use |
|---|---|---|
| settle | 0.48 / 0.86 | state changes |
| pill | 0.38 / 0.78 | sliding selection (sidebar, segmented control) |
| morph | 0.62 / 0.80 | one state of a page turning into the next |
| pop | 0.32 / 0.68 | press feedback |
| count | snappy 0.35 s | rolling numbers |
| stagger | 55 ms per item, capped at 12 | rows arriving |

Reduce Motion replaces springs with short ease-outs and stops the backdrop and particles.

### The magnolia (`Magnolia`, `PetalMark`)

The app's one illustration, and it always means something: `open` from 0 (a bud) to 1 follows
real progress, `mood` says what is going on (resting sways, searching breathes, shedding lets
petals go), and a new `burst` value throws a handful of petals. It leans toward the pointer and
drops a few petals when clicked. Nine petals, drawn once as bitmaps and moved as layers by the
window server, so it costs the app nothing per frame. Brand blue on Home, the module's hue
elsewhere. Reduce Motion shows it still. `PetalMark` is the single petal used for progress.

### Launch splash (`LaunchSplash`)

On a cold launch the main window opens on the magnolia, which unfolds while "Macnolia" sharpens
in under it. After about 1.7 s the flower flies into the sidebar logo and the app fades in under
it. A click or any key skips to the end; Reduce Motion shows the open flower and the name still,
then fades. It runs once per launch and never in tests (`--no-splash` turns it off; Debug
`--splash-stage=bud|bloom|word` holds a stage).

## 10. Backdrop and particles

- `ParticleField(ground:)`: the whole backdrop in one Metal draw under the window, toolbar
  included. The ground is a slow blend of the module's hues; over it magnolia petals drift down
  at three depths through fine pollen, and pollen streams toward the active element while
  scanning (`.ambienceFocus()` marks the target). It runs on its own thread, so the app does
  nothing per frame.
- `FluidBackdrop`: the same colours as a still gradient, for Reduce Transparency and Dev.
- What it may cost: 30 frames a second at rest and 60 while something moves fast, half of that
  while another app is in front or in Low Power Mode, none while the window is hidden. Petals
  are soft, so they render at 0.7 of the screen's resolution.
- Setting **Background effects**: Full, Subtle (fewer, slower particles), Off (no particles,
  only the slow colours). Paused when the window or the menu bar panel is hidden.
- Dev mode's default style is **Flow** (`FlowField`, Flow.metal): 9 pt monospaced characters
  on a grid, each picked from a brightness ramp (` .:-=+*#%@`, with a few `/ \ | < > { }`)
  driven by a warped sum of sine waves, so the field reads as ASCII-art fluid. Idle: slow
  drift. Scanning: faster, turned around the scan control, with two spiral arms travelling in.
  Done: one wave rings out from the control. One full-screen draw with a glyph atlas made once;
  measured 1.0 to 1.6 ms GPU per frame at 2x on 1240 x 820 to 1800 x 1120 windows, under the
  2 ms cap (above it the layer drops to half resolution). Reduce Motion draws a still frame.
- Legibility: Flow is drawn at a third under the sidebar and at a tenth under every panel and
  card (`.surface(.panel/.card)` report their frames through `BackdropMaskKey`) and under text
  that sits on the backdrop directly (`.backdropMask()`, used by module headers and landings).
  Rain and Grid remain as alternatives; the old Glyphs style is gone.
- **Automatic per module** is the default style in both modes (Settings keeps the manual
  choices). General: petals everywhere, galaxy for Space Map. Dev: rain for
  Simulators and Dev Processes, grid for Worktrees and What Grew, flow for the rest. The
  particle layer crossfades over 0.9 s when the style changes.
- Pointer and clicks: idle motes part around the pointer (130 pt soft radius) and brighten a
  little; the effect fades two seconds after the pointer rests. A click sends a small burst of
  motes from the click point. Reduce Motion turns both off.
- Never frozen: a one-second watchdog restarts the particle view's display link if frames stop
  while it should run (sleep, screen change, Space switch), and window presence is checked
  again on wake, screen change, activation and every two seconds.
- One shared state drives every style and both modes (`Ambience`, `ParticleMode`), so the
  backdrop tells the story of a run: **idle** (calm drift), **gather** (1.6 s pull into the start
  button when a landing is pressed), **scanning** (streams or spirals into the scan scene's
  motif), **done** (one bloom out from it), **acting** (a steady pull while an action sheet
  works), **settled** (a soft ring and a calm fade once the action has finished). The action
  sheet reports its stage through `flowStageObserver`; nothing else has to wire it.

## 11. Icons

Files, folders and apps show the icon macOS shows for them; symbols are for actions and ideas.

- **Real icons (`FileIcon`, `SystemIcons.swift`).** Every row that names a file, folder, app or
  disk uses `FileIcon(path:size:)`: Space Map rows and tooltips, Old & Large, Duplicates (the
  kept copy and each copy's folder), Similar Photos, Uninstaller, Updater and Dev lists.
- **Where an icon comes from (`IconSource.decide`, tested).** Special folders (Home, Desktop,
  Documents, Downloads, Applications, Library, Movies, Music, Pictures, Public, Developer,
  Trash, iCloud Drive, external disks under `/Volumes`) get their system icon, read from
  CoreTypes.bundle. Elsewhere the file gives its own Finder icon (an app's icon, a custom folder icon).
- **No permission prompts.** Without Full Disk Access, paths inside places macOS guards (Desktop,
  Documents, Downloads, iCloud and other cloud folders, Containers, Mail, Messages, Photos
  library, Trash, external disks) get an icon from the content type alone, so the file is never
  opened. With Full Disk Access every file gives its own icon.
- **Cost.** Icons load off the main thread and are cached (3,000 file icons; system and type
  icons are shared). A row shows the type icon until the real one arrives, never an empty box.
- **Small-file and cloud tiles.** "Small files" groups keep their symbol tile; a cloud-only
  file gets its icon plus a small iCloud badge.
- **Symbols stay for** actions (reveal, Quick Look, close, expand), states (lock, check, warning),
  module headers, the sidebar and Dev toolchain rows.
- **Toolchain logos.** Xcode, Node, Docker, Homebrew and similar logos are trademarks with
  usage rules, so Dev rows use SF Symbols and the tool's name instead. Where a tool is an
  installed app (Xcode, Docker Desktop, Android Studio), its real app icon from `FileIcon` is fine.

## 12. Copy

- One title per screen: the module name.
- At most one short supporting line, and only when it carries information (a state such as
  "Checked 2 minutes ago", a count), never a description of the module.
- Labels are nouns or short verbs: "Scan Again", "Export Report", "Untick All".
- Numbers carry their units.
- Details go in the info popover next to the title, or in the review panel. Never on the page.
- Never show the same fact twice on one screen (a tier badge is not repeated in a tier section;
  a stat tile number is not repeated in a card).
- No marketing tone, no exclamation marks, no "magic", no "boost".
- Safety wording stays, tightened, in the review panel: what an item is, what happens after it
  is gone, why it is blocked.

## 13. Flow sheet (`FlowSheet`)

On Home a clean runs on the page itself (section 14). Everywhere else, every action that changes something (Move to Trash, Quit, Shut Down, Free Up Memory, the Smart
Dev Clean plan) uses one sheet that morphs through three stages, so the list the user agreed to stays in view.

| Stage | Badge | Title | Total | Rows | Buttons |
|---|---|---|---|---|---|
| confirm | the action's symbol | "Move 24 items to the Trash" | what will be freed, "to move" | one `FlowRow` per area, expandable to items | Cancel, one primary |
| working | turning ring; on the window, the magnolia letting petals go | "Moving to the Trash" + the item in hand | rolling, "moved so far", hue progress bar | each area waiting, working, done | Stop |
| done | green tick, bounces once; on the window, the open magnolia | result in plain words | counts up from zero | each area done or left alone; items left alone listed with the reason | Show Receipt (tertiary), Put Back All, Done |

- Backdrop: window colour, a glow of the module hue (green once done), and a legibility scrim
  (white 28 % light, black 10 % dark). Rows sit in one `card`; the note sits in an `inset`.
- `FlowRow`: 30 pt icon (symbol badge or the app's real icon), title, detail, state mark, and the
  size in a fixed 84 pt right-hand column, so sizes line up.
- `FlowNote` says where things go and whether they can come back. One per stage, two at most.
- Detail text uses `FlowText.detail` (primary at 72 %), not `.secondary`: it stays above 4.5:1
  on the sheet in light and dark. `FlowText.faint` (58 %) is for chevrons and waiting rows only.
- `FlowProgressBar` and `FlowSpinner` keep the module hue in an inactive window, where system
  spinners turn grey.
- `TickBox` is the app's checkbox in result lists and sheets: a clear edge on any surface, filled
  with the module hue, a dash for a partly ticked group.
- The Design Gallery's last page plays the sheet with made-up rows (`--gallery-page=3`,
  `--flow-stage=confirm|working|done`). In the app, `--demo-clean` (Debug) plays a made-up run
  over the real plan; it never touches a file.

## 14. Home

One page (`HomeScreen`) with one flower, one number and one button. It never turns into a
different screen; the same page moves through its states.

1. **Looks by itself** when the app opens (Settings > Scanning turns that off; Low Power Mode
   skips it). It only reads and stays offline. The flower opens as areas finish, the number
   counts what is safe to clean, and one petal per area fills in (`PetalProgress`).
2. **Ready.** The number, a bar of the disk now and after, and **Clean**. "See what goes" opens
   the full list (`IncludedPage`): groups, then items, then each item's reason and path.
3. **More, if you want it.** At most four cards for what needs a decision (the Trash, caches
   of open apps, the largest Your call groups), each with its size and what it costs in plain
   words. Adding one moves the big number. Below 100 MB a group stays in the list only.
4. **Clean.** Safe files start at once, since the page already showed them. Anything added opens
   one sheet first (`CareSheet`) that lists it. "Show the list before every clean" in Settings
   makes it always ask.
5. **Done.** What came back, the disk before and after, what went and what was left alone.

## 15. Module flow: Landing, Scanning, Results, Review, Action

Every module follows the same five steps, so the user always knows where they are:

1. **Landing** (`ModuleLanding`, wrapped by `ModuleGate`), only where starting costs something
   or can ask for access. It shows a half-open magnolia in the module's hue, its name, one line
   and one `HeroButton` (copy in `AppModule.landing`). A module where looking is free opens
   straight on its work: Performance and Memory always, Space Map, Large & Old and Uninstaller
   once Full Disk Access is on (without it macOS would ask about folder after folder).
   Duplicates and Updates keep their button: one reads whole files, the other goes online.
2. **Scanning.** Pressing the button opens the flower, the backdrop gathers into it, and the
   module's **scanning scene**
   takes the whole content area (`ScanStage` + `ScanScene`): an animated motif of its own
   (rings for Space Map and What Grew, bars for Old & Large, pairs for Duplicates, app tiles for
   Uninstaller, a turning ring for Updater, folders for Projects and Worktrees, devices for
   Simulators, a radar sweep for the rest), one line on what is checked, live counters, the item
   in hand, and Cancel where the work can stop. Under Reduce Motion the motif is a still frame.
3. **Results.** Shown only once the scan is done: no half-built lists. `ScanStage` waits a
   260 ms beat after the last result, then reveals the results top-down with a soft mask
   (0.75 s); Reduce Motion swaps at once. A module that already has results from this session
   opens straight on them, with its Rescan button.
4. **Review.** The recommended choice is preselected only where the tier is Safe; "Your call"
   items are never ticked for you.
5. **Action.** One primary button, bottom right in the floating action bar, opens the shared
   **action sheet** (`ActionSheet`, `ActionStore`, built on `FlowSheet`) with an `ActionPlan`:
   the lines it works on, its verb, a note on where things go, and a next step.
   - *Live* actions run once confirmed: Quit (picked dev processes), Shut Down (booted
     simulators), Update All (App Store, Homebrew command to the clipboard, or the app's own
     updater), Free Up Memory (its own sheet).
   - *Removal* actions (Move to Trash, Uninstall, Hibernate, Remove, Apply Plan, Clean) are
     reviewable but locked: the action bar shows a **Cleaning off** badge and the sheet's
     primary reads **Cleaning Is Off** with a lock until cleaning is switched on.
   - *Hand-picked* removals (Old & Large, Duplicates, Similar Photos, Uninstaller, Space Map)
     are marked with `ActionPlan.pickedByHand` and run through `ChoicePlan` + `ChoiceChecker`:
     the file's identity is captured when picked and checked again just before it moves, links
     and changed files are left alone, protected places are refused, folders are walked first,
     and every run writes a receipt so Put Back All works.
   - Space Map marks every item **Safe to remove** (a safe-tier rule covers it), **Your call**,
     or **Protected** (no remove action at all), colours the map by mark by default (Kind is
     the other colouring) and shows the reason for the selected item under the header.
   - What Grew's one action is Take Snapshot.
6. **Result.** The sheet's done stage is the result screen: done and left-alone counts, a
   before-and-after bar, the total counting up, lines left alone listed first with their
   reason, Put Back All for removals, and one next step (another module) beside Done.

Rules: one primary button per step, and it is always bottom right; the primary button is a solid accent capsule (white text at
4.5:1 even in an inactive window); copy is one short line, never a paragraph. The Design
Gallery's page 4 (`--gallery-page=4`) shows a landing, page 5 the scanning motifs. In Debug,
`--action-preview` opens the action sheet on a made-up plan (`--action-live` for a live one,
`--demo-clean --action-run` to play it through to the result).

### Performance result

A short check scene (two samples, the login-item list, about three seconds), then one
headline state with the top fix, then six equal cards in a 3 × 2 grid: Memory (judged by
pressure, not fullness), Processor, Storage, Login & Background, Heat & Battery, Since Restart.
Each card has a status mark, one figure, one line on what it means and one action. Rules live
in `PerformanceHealth` (ScanEngine) and are tested.

### Removed-app offer

When an app disappears from /Applications or ~/Applications (watched while Macnolia runs, and
compared with the last list at launch), a banner at the top offers to review what it left.
Only bundle-id matches in places only apps write count; nothing is ticked. A notification is
posted only when notifications are on and macOS already allows them.

## 16. Checklist for a new screen

1. `.moduleAccent(module.accent)` at the root.
2. `ModuleHeader` with at most one supporting line and at most four tiles.
3. Content in cards or panels on the page grid; rows with `ListRow` or `.rowSurface`.
4. Empty, loading and permission states with `StateView` / `ModuleStatus`.
5. One primary button, bottom-right; everything else secondary or tertiary.
   Belongs to an entry in the sidebar (`AppModule.Hub`), with a short `tabTitle` if it shares one.
6. Sizes, dates, counts, paths and durations through `Formats`.
7. Check light, dark, Reduce Transparency, Reduce Motion, 980 × 660 and 1240 × 820.
8. Anything that changes files or stops processes goes through the action sheet (`ActionPlan`).
9. A new module gets landing copy in `AppModule.landing` and sits inside `ModuleGate`.
10. Scanning shows a `ScanScene` inside `ScanStage`; results appear only when the scan is done.
