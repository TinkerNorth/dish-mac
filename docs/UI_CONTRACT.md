# The UI contract

The macOS twin of the desktops' `docs/QML_CONTRACT.md` and
`docs/QML_UI_KIT.md` (dish-windows, dish-linux): how the window is put
together, what a page may and may not do, and the rules a kit component
keeps. The tokens are in [`../DESIGN.md`](../DESIGN.md); the dataflow rules
behind all of it are in [`ARCHITECTURE.md`](ARCHITECTURE.md).

## The shell

[`ShellView`](../Sources/Dish/UI/Shell/ShellView.swift) is the main window's
content (`DishWindow.main`): a `NavigationSplitView` whose sidebar is the rail
and whose detail is the shell header over a `NavigationStack`. The default and
minimum window sizes come from `DishLayout` through `DishSize`. There is no
`Settings {}` scene; live screen streaming opens in the dedicated
video-player-style Play window (`DishWindow.play`, D-94, D-96).

Navigation is data. [`NavigationMachine.swift`](../Sources/Dish/Navigation/NavigationMachine.swift)
is a pure reducer; [`NavigationStore`](../Sources/Dish/Navigation/NavigationStore.swift)
applies its events, runs its effects and hands the split view and the stack
their bindings. Pages reach it as the `NavigationStore` environment object
and send it events; nothing else moves the window.

| Event | Effect |
|---|---|
| `select(Destination)` | Switch the rail destination. This **replaces** the stack, clearing any pushed page. |
| `push(Page)` | Push a page onto the destination on screen. |
| `pop`, `popToRoot` | Unwind the stack. The header chevron and ⌘[ send `pop`. |
| `toggleRail` | Collapse the rail to its icon strip or expand it; persisted under `ui_rail_collapsed`. The split view's own sidebar button sends it, so the rail never hides. |
| `guardLeave(Bool)` | The page on screen arms or releases its leave guard. |
| `leaveGuard(.stay / .leave)` | The page's answer about the move its guard is holding. |
| `external(.showDestination / .showPage)` | The menu-bar item and the keyboard commands: the window comes forward on what was asked for. A page shown from outside lands on the destination it lives in. |
| `openSetup(seedSlotId:)` | Select Home, then push the setup walk (`AppShell.qml`'s `openSetupWizard`), so its result lands on a Home row. A move like `select`: a guarded page is asked first. |
| `welcome(.skip / .finish)` | Lower the welcome; both complete it (`markWelcomeComplete`), and Finish goes on as `openSetup(nil)`. Ignored while no welcome is up. |
| `setupEnded(.applied / .exited)` | The walk ends on Home's root with its guard released: after its apply landed (also `markWelcomeComplete`), or by a blocker's Exit, which asks nothing. |
| `pairingCardOpened` | A satellite's pairing card opened: Connections comes up, unless the walk is on screen, which draws the card in its Destination step. |

The rail has four destinations in order (D-88).

- **Home** shows bindings, unbound controllers and available PCs. Add a binding sends `openSetup(seedSlotId:)`.
  Edit Binding (`Page.editBinding(slotId:preselectedConnectionId:)`) also
  opens from a controller or PC. An external request opens it on Home.
- **Controllers** lists attached and remembered controllers. A card opens
  `Page.controller(slotId:)`. Dead zones, Check the buttons and Help support
  this controller belong to this destination.
- **Connections** lists Satellite and Moonlight PCs. A card opens
  `Page.pcDetail(connectionId:)` on this stack.
- **Settings** holds global preferences, Help, Support Dish, licenses and
  Diagnostics. The inspector and support reports open from Diagnostics.

### The welcome

On a first run (`onboarding_welcome_completed` unset, read through
`OnboardingPreferenceStore` when the `NavigationStore` is built) the state's
`showingWelcome` is up and the shell draws `WelcomeView` over everything in
a `ZStack`, full-window, not a sheet: two multi-protocol pages
(`WelcomeMappers`: Page 0 intro + Page 1 live D-102 `FastTrackOnboardingView`
supporting 0-controller discovery and 1-click Play/Pair), their step dots,
Back / Skip / Next, Finish on the last, and Esc as Skip. The page index is the
view's own; every word, the dots and which way Next and Back turn come from
`welcomeState(page:)`. Skip and Finish send `welcome(.skip / .finish)`; the
store's effect persists the flag, so the welcome shows once.

### The header

The shell draws the header over every page from one `ShellState`
([`ShellMappers.swift`](../Sources/Dish/UI/Mappers/ShellMappers.swift)); a page
never draws its own title bar.

- **Back chevron** while a page is pushed, never at a destination's root.
- **Title**: the pushed page's, else the destination's.
- **Streaming pill**: the shell's own, present on every page while a
  controller streams, worded from the keep-awake reach ("Streaming · computer
  kept awake", "Streaming · display kept awake", or "Streaming" when the
  preferences hold nothing), with a **Configure** button that selects
  Settings. Do not add a second one.
- A chevron collapses the summary to actionable toolbar icons. Configure,
  recovery and armed microphone controls retain names and keyboard targets.
  The chevron speaks the summary. A ready PC alone shows no pill.
  The expanded popover keeps each PC's named commands.
- The **microphone** control mutes or unmutes every armed mic together.
  Live mics use the error tone and muted mics use the calm tone.
- **Status line**: the dashboard's headline and summary under their dot, or
  the page's own line where the desktops give it one (Support Dish, Open
  source licenses).

### The leave guard

A page with a draft arms the guard (`guardLeave(true)`) while it shows:
Edit Binding (`Page.editBinding`) when its draft changes,
asking "Leave without applying?" (Discard / Keep editing), and the setup
walk once it is past its first page (`setupLeaveGuarded`), asking "Leave
setup?" (Discard / Keep setting up). Any
move that would replace or unwind the stack from outside the page (a rail
click, the chevron, ⌘[, the menu-bar item) is then held as
`pendingLeaveGuard` until the page answers `.stay` or `.leave`; a request
from the menu bar still brings the window forward so the question is seen.
The page's own `push` is never held, and any move that runs releases the
guard: a page re-arms it when it shows again.

### One toast host

`NotificationOverlay` is registered once, at the shell, above every page. A
page never adds its own.

### Modals and inline cards

Only short confirmations macOS expects as alert sheets may be modal, raised
with `confirmationDialog` from a view state the model drives: today, Forget
(`requestForget` / `confirmForget` / `cancelForget`, the dialog's words from
`forgetDialog`) and the leave guards' "Leave without applying?" and "Leave
setup?", shown while `pendingLeaveGuard` holds a move. The setup walk's two
blockers (Connection lost, Controller unplugged) are not modal: a
`BlockerCard` stands in for the step until Start over or Exit. There is no `.sheet` anywhere under
`Sources/Dish`; "Applying binding…" is an in-page overlay (`ApplyOverlay`),
not a modal.

Everything else that would have been a sheet is either a **shell-owned
modal-free overlay** (`PairingOverlay`, `MoonlightPinOverlay`,
`CustomConnectionOverlay`, `MultiStreamJoinPopover`) or an **in-window
popover / trailing inspector** (`PlayCommandOverlayView` popovers,
`PlayDestinationPopover`, `CastCompanionPopover`, `GameInspectorView` via
`.inspector`). Minimizing `PairingOverlay` or `MoonlightPinOverlay` keeps the
pairing attempt alive inline on Connections and PC details.

## Pages

A page is `Sources/Dish/UI/Pages/<Name>Page.swift`, at most 200 effective
lines, with its sections as further `View` types in the same folder.

1. **One view state per page**, a struct of rendered values (localized
   strings, `DishTheme` tokens, flags, chip models) with an explicit case
   for every condition it draws: empty, content, missing. It is built by a
   pure mapper in `Sources/Dish/UI/Mappers/<Name>Mappers.swift` that takes
   `words: L10n = .app` last, tested in
   `Tests/DishTests/Mappers/<Name>MappersTests.swift`, one test per flow.
2. **A body is layout.** Layout, a `switch` over the view state, and intent
   calls. No string formatting, no `Date()`, no `NSPasteboard`, `NSWorkspace`,
   `UserDefaults`, `URLSession`, `Task.sleep` or Combine subscriptions, no
   engine lookups. Links open through SwiftUI's `openURL`; copies go through
   the scene's `pasteboard` environment value
   ([`Pasteboard.swift`](../Sources/Dish/Services/Pasteboard.swift)).
3. **Intents only.** A user action is a call on one of the six stores or an
   event to the `NavigationStore`.
4. **Lifecycle hooks forward.** `onAppear` / `onDisappear` call
   `settingsStore.pageAppeared(…)` / `settingsStore.pageDisappeared(…)` and
   nothing else: the Diagnostics source ticks, the inspector is armed,
   Settings re-reads the crash log and ticks the update clock, and the crash
   report reads the log there, not in the view.
5. **Every word is an `L10n` property**, the desktops' words and
   translations where they have one.

## View purity

A view is layout. The scene root hands the window six stores
(`PlaySessionStore`, `ConnectionsStore`, `ControllersStore`, `LibraryStore`,
`SettingsStore`, `DiagnosticsStore`), `NavigationStore` and
`DishNotificationCenter`, and no engine object besides; everything else a page
draws is a fact of one of those stores (`slots`, `connections`,
`micIndicator`, `micPermitted`, `pairing`, `bindingPageFacts`, …), turned into
the page's state by its mapper. `SettingsStore` carries the preferences
Settings draws and, in `pageFacts`, the global switches (`forwarding`) and the
update clock (`updateClock`, re-read every 60 s while Settings shows, so
"last checked 5 minutes ago" ticks with no clock in a view).
`DiagnosticsStore` carries the crash log's text, the Diagnostics source's
snapshot, the flight recorder's lines and the inspector's reading.
`ControllersStore` carries each visible slot's input path (`inputPaths`:
Standard or Direct, the reason, the proof, the "Not responding?" check, the
picks, a Direct pad's raw rate, the player number) and takes the intents
`startInputCheck` and `pickInputPath`. Every setter a page reaches is an
intent: Settings' are the cases of `SettingsMutation` (`themeMode`,
`rumbleForwarded`, `keepAwakeMode`, `checkForUpdatesNow`,
`skipAvailableUpdate`, …). A copy goes through the `pasteboard` environment
value, a link through `openURL`.

[`ViewPurityTests`](../Tests/ArchitectureTests/ViewPurityTests.swift) holds
every file under `Sources/Dish` that declares a `View` (or extends a known
`View`) to rules V1 to V15, line by line (a whole-line comment is not code):

| # | Rule | Caught by | Where |
|---|---|---|---|
| V1 | No clock | `Date()`, `TimelineView` | every view |
| V2 | No IO | `NSPasteboard`, `NSWorkspace`, `UserDefaults`, `URLSession`, `ProcessInfo.processInfo` | every view |
| V3 | No waiting | `Task.sleep`, `ContinuousClock`, `.sleep(for:`, `Timer.`, `DispatchQueue.` | every view |
| V4 | No subscriptions | `.sink(` | every view |
| V5 | No formatting | `String(format:`, `.formatted(`, any `…Formatter` | every view |
| V6 | Approved observable types only | `@Environment(Type.self)` allowlist; zero legacy Combine wrappers or `@Bindable` | every view |
| V7 | No engine objects | `wifi.`, `moonlight.`, `updates.`, `crashLog.`, `diagnostics.`, `diagnosticsLog.`, `inspector.`, `settings.`, `keepAwake.`, `theme.`, `background.`, `updatePreferences.`, `crashReporting.`, `input.`, `hub.`, `screen.` | every view |
| V8 | Stores expose facts and intents only | `<store>.<name>` resolves to a declared fact `var` or intent `func` | every view |
| V9 | No decision on store facts | `if` / `guard` / `switch` over a fact, a ternary on a store fact, or a lookup (`.first`, `.filter`, `.contains`, `.isEmpty`, `.count`, `.map`) on a fact | every view |
| V10 | No token picked | a ternary between `DishTheme` / `DishFont` tokens or `Color.clear` | pages |
| V11 | No boolean rules | `&&`, `\|\|` | pages |
| V12 | No fallback words | `??`, `.isEmpty ?` | pages |
| V13 | Window traits owned by scene | Reserved for iOS/tvOS size-class traits (fleet-aligned numbering) | scene |
| V14 | Narrow observable slices only | Zero reads of monolithic `shellFacts` | every view |
| V15 | Bounded view store fan-in | At most 20 distinct store member accesses per view file | every view |

"Pages" are every view but the components, which own their states (K2):
the kit, the brand glyphs (`BrandIcon*.swift`), the loaders
(`DishLoaders.swift`) and the theme's button styles (`Theme.swift`). A
choice a page would have made is a mapper's: a colour or a font is a
function returning the token (`selectionLook`, `signalRowFill`,
`licenseHeadingFont`), an enablement rule a flag in the state
(`InspectorBenchState`, `UpdateRowState.canCheck`), a fallback word the
state's string.

The allowlist is one entry: `DishLoaders.swift` may use `TimelineView` (V1),
because the loaders and `DishCrawl` (the wire's crawling dashes) animate on
the display's clock, which says nothing about the domain; the test fails if
the allowance is no longer needed. `DishApp.swift`, `AppKitLifecycle.swift`
and `Sources/Dish/Services` are the scene and its seams, not views: the
sweep checks they declare none, and they may read the clock, the pasteboard
and the engine's publishers directly. The scene drives
`.preferredColorScheme` from `shellFacts.preferences.theme`, so a theme
change republishes the model and the scene follows it.

[`NavigationCoverageTests`](../Tests/ArchitectureTests/NavigationCoverageTests.swift)
keeps the map whole: every `Destination` and `Page` case has its title
worded in `ShellMappers` (`destinationTitle`, `pushedPageTitle`), its
`Sources/Dish/UI/Pages/<Name>Page.swift`, its
`Tests/DishTests/Mappers/<Name>MappersTests.swift`, and a branch of the
shell's root or pushed switch.

## The Connections pages

Connections ([`ConnectionsMappers.swift`](../Sources/Dish/UI/Mappers/ConnectionsMappers.swift))
and PC details ([`PcDetailMappers.swift`](../Sources/Dish/UI/Mappers/PcDetailMappers.swift))
unify Satellite PCs and Moonlight hosts under `Paired` and `Found on network`
from `ShellFacts.connections` (`ConnectionsFacts`), `model.connections`,
`model.discoveredConnections`, and the open pairing card or PIN.

- **Connections** ([`ConnectionsMappers.swift`](../Sources/Dish/UI/Mappers/ConnectionsMappers.swift)):
  The fixed action bar keeps `Custom connection` and `Scan again` above
  the scroll area. One labelled progress bar stays there during a Satellite
  or Moonlight scan, including while filtering. Continuous browsing keeps
  the indicator visible only on an empty canvas. A blocked scan never
  shows progress. Pairing and PIN waits stay with their PC (D-90).
  Active Local Network priming (`Continue`) or denial (`Open System Settings`)
  renders as a semantic blocker card. When empty and permitted, the page draws
  an unboxed zero-state discovery canvas (`Looking for PCs on your network…`
  or `No PCs found yet`). When populated, `Paired` and `Found on network`
  render unified `HomePcCard` grids for both Satellites and Moonlight hosts
  (pushing `Page.pcDetail(connectionId:)` on open), alongside inline satellite
  pairing and Moonlight PIN cards. What this Mac holds of a PC picks its
  section, and its chip never does, so no card moves while a pairing or a
  reconnect runs. A PC of this Mac's list that it holds no key for stands under
  `Found on network`, after the ones only a scan knows: it reads `Found`, with
  `Pair`, while it is there and `Offline` while it is not. One that turned this
  Mac away stays under `Paired` as `Needs pairing`.
- **PC details** ([`PcDetailMappers.swift`](../Sources/Dish/UI/Mappers/PcDetailMappers.swift)):
  The page shows the PC's identity, Copy address, Edit address, slot use,
  capabilities, lifecycle actions and a Forget confirmation. A bound
  controller opens Edit Binding. Bind a controller opens the same editor
  with this PC selected. A Moonlight PC has an app picker.
  `PcDetailTelemetryLeaf` reads live measurements independently of the
  page, including latency, active controllers, missed acknowledgements
  for Satellite and reports sent for Moonlight.
  The Satellite card and details show a driver warning only when the
  session reports `backendUnavailable`. Diagnostics distinguishes an idle
  bus from an unavailable driver.

## Bindings and controllers

### Home inventory (D-89)

One scroll area skips empty sections. Active bindings includes saved,
waiting and failed routes. Each card retains the route, battery and most
important status. Emulate as shares a row with the slot. To PC and From PC
show the live features as monochrome icons. A dash means the direction is
empty. An ellipsis replaces whole icons, and VoiceOver and Edit binding
give the full lists with their destination. Rates keep latency and include
input and motion where supported. Each Hz reading has its source glyph
and spoken label. The four rows fit a 340 pt card at
218 pt Default or 250 pt Large.

A paused route mutes the saved details and replaces rates with Paused.
The card body and Edit binding open the same editor. Context commands
keep the other actions. Available controllers reuses the hardware cards
for unbound physical controllers, connected first. Available connections
reuses the saved PC cards. Connected PCs sort by this client's confirmed
live bindings, most first, then connected or ready PCs with none, followed
by disconnected PCs. Ties keep inventory order. Discovery and known-full
online PCs stay in Connections. Add a binding is Home's primary toolbar
action beside the native window title (D-90). When space is tight the plus
keeps the same tooltip and spoken name. When all sections are empty a
single large action starts the same setup flow.

### Actions

- **Home** ([`HomeMappers.swift`](../Sources/Dish/UI/Mappers/HomeMappers.swift))
  preserves retry and unbind commands in the binding context menu.
  When a PC refuses an Apply, the attached controller keeps one paused
  card on Home after the editor closes. Try again sends the submitted
  destination and type with the controller's current settings. Edit
  Binding opens those choices for revision. Unbind removes the retry.
- **Controllers** ([`ControllersMappers.swift`](../Sources/Dish/UI/Mappers/ControllersMappers.swift))
  draws `HomeControllerCard` for each attached or remembered controller.
  Hardware status stays separate from the binding line. Supports lists the
  features the input path can provide. Bind and Open Binding go to the
  editor. Direct offers live below the inventory. Both card grids use
  `RovingCardGrid` for keyboard navigation and expose commands for the
  focused card.
- **Controller settings** ([`ControllerMappers.swift`](../Sources/Dish/UI/Mappers/ControllerMappers.swift))
  apply immediately. Open Binding goes to the editor. Input path, motion,
  rumble, touchpad or trackpads, Light bar and the available audio controls
  belong to this controller. The page lists capabilities and offers tuning,
  button checks and support tools where the hardware permits. A remembered
  controller that is offline can be forgotten.
- **Edit Binding** ([`EditBindingMappers.swift`](../Sources/Dish/UI/Mappers/EditBindingMappers.swift))
  starts a `BindingDraft` with the chosen PC, the current destination or a
  single ready PC. Destination and Emulate as update the draft. What reaches
  your game shows the selected combination and offers Switch to Direct or
  microphone access where applicable. Opening Controller settings keeps
  the draft on the stack. Returning restores the draft without overwriting
  any hardware changes. Unbinding in Controller settings clears the PC
  in the editor for that controller. Undo restores the binding. The
  editor follows a slot ID change when the input path changes.
  Bind or Apply calls `applyBinding`. The overlay follows `ApplyProgress`.
  Cancel during an apply stops the watch and restores the previous binding.
  A failed apply leaves the draft available to correct. Unbind asks first
  while streaming.

- **Dead zones & motion** ([`DeadZonesMappers.swift`](../Sources/Dish/UI/Mappers/DeadZonesMappers.swift)):
  the pad's stick and trigger flats as `SliderRow`s over 0 to 30 % with
  their readouts, `setStickDeadzone` / `setTriggerDeadzone` on every move,
  `resetDeadzones` back to the defaults, and the pad's own motion switch.
- **Check the buttons** ([`CheckButtonsMappers.swift`](../Sources/Dish/UI/Mappers/CheckButtonsMappers.swift)):
  `pageAppeared(.checkButtons(slotId:))` opens the walk on the pad's lane
  (`ShellFacts.buttonCheck`); `pageDisappeared` closes it. The desktops'
  press-to-assign, guided: "Step 3 of 19", "Press the button you want as
  A" (A B X Y LB RB Back Start Guide L3 R3, the d-pad, then "Pull the
  trigger you want as …", then "Push the left stick up" / "… right stick
  up" for each Y direction), and the pad's next raw change becomes that
  control and is stored at once; the table under the prompt reads every
  control's source in the desktops' words ("Button 3", "Hat 0", "Axis 2 ·
  analog", "Button 7 · digital", "Unassigned"), the asked-for row in the
  accent. Skip (`skipButtonCheckStep`), Reset to defaults
  (`resetButtonCheck`, the model's own order again, the stored remap
  dropped) and, once every control is checked, Check again
  (`restartButtonCheck`), over the desktops' "Stored for this controller
  model" note. A pad Dish reads with a fixed decoder or through macOS is
  "Not remappable"; one that left says to connect it.
- **Help support this controller** ([`HelpSupportMappers.swift`](../Sources/Dish/UI/Mappers/HelpSupportMappers.swift)):
  `pageAppeared(.helpSupport(deviceKey:))` opens the device the key names
  (`SupportTarget`: "057e:2019", or "named:<product>") alongside macOS
  (`ShellFacts.supportCapture`); `pageDisappeared` closes it. It looks for
  the device, then walks fourteen steps ("Leave the controller untouched",
  "Press A", …, "Pull the left trigger", "Move the left stick up"), each
  with its count of distinct reports seen, Next (`nextSupportStep`) and
  Skip (`skipSupportStep`). The result is read-only text (VID:PID,
  product, manufacturer, transport, the report descriptor as hex, each
  step's reports as hex) with Copy through the `pasteboard` value and "Open
  a GitHub issue" through `openURL` (dish-mac's new-issue page with the
  title filled in; the user pastes the body). Nothing is sent from the app.

## Diagnostics and the inspector

Diagnostics opens with Report a problem, Ask a question and Save
diagnostics. The first two push Contact support
([`SupportReportPage`](../Sources/Dish/UI/Pages/SupportReportPage.swift),
[`SupportReportMappers.swift`](../Sources/Dish/UI/Mappers/SupportReportMappers.swift))
on a category: `pageAppeared(.supportReport)` watches the Diagnostics
source and prepares the report (`ShellFacts.reportPreparation`: each live
host asked, the Mac's conditions read); the page keeps a
`SupportReportForm` (the category, the words, the controller, suggested
until picked) and draws `supportReportPageState`. Preview file shows
`supportReportPreview`; Continue in Mail, held while the hosts are asked,
writes `writeSupportReport` and hands it with `supportReportMail` (the words
first) to the scene's `diagnosticsMailer` value, `NSSharingService(named:
.composeEmail)`; with no mail app the message goes to the clipboard
(`supportReportMailText`), the file to a save panel, and the page says
where each went and that it goes to support (`noMailNote`). Save diagnostics writes
`writeDiagnosticsBundle`, with no report, to a save panel.
A controller database card shows the bundled version, the version in force
and the last check; a pad's card adds its record, the record's chip, its
issues, and for a Direct pad its hardware check and last write
(`recordLines`). The inspector's bench is two cards, Feedback tests and
Audio tests, drawn from `inspectorBenches`: the core's `benchItems` over the
pad's capabilities (`ControllerCapabilities.benchCarriage`) decides which
items the path carries, and an item it cannot carry has no row, never a
button that does nothing. A feedback row is a label and a button per test
(`BenchRowState`, `runFeedbackTest`); every feedback button waits while the
pad runs one (`ShellFacts.benchRuns`), and the card says why when no row
shows. The audio card has a row each for the speaker's tone
(`playTestTone`), the haptics lanes' (`playHapticsTone`) and the
microphone meter (`startMicMeter`, `stopMicMeter`), each where the pad's
route reaches it; a tone waits while either plays. The inspector ends with
"Did it work?" (`outcomesState`, `answerTestOutcome`), asked once the test
has ended. Settings' controller database section words the switch and Check
now as the privacy policy does.

## The setup walk

Set up Dish ([`SetupPage`](../Sources/Dish/UI/Pages/SetupPage.swift),
[`SetupMappers.swift`](../Sources/Dish/UI/Mappers/SetupMappers.swift)) is the
guided path to a new binding. It opens as a pushed page. Its state is a pure
`SetupWizardState`
([`SetupWizard.swift`](../Sources/DishCore/Reducers/SetupWizard.swift), in
DishCore): the step (Input · Destination · Type · Session · Feel · Review),
the three stages its pips draw, the draft (a `BindingDraft`), the chosen
host's kind (Session is stepped over, both ways, for a satellite), whether
that host was ever live, the blocker and whether the apply landed; events in
(`pickPad`, `pickDestination`, `edit`, `next`, `back`, `padPresent`,
`hostLive`, `startOver`, `applied`), effects out as data (`scan` as
Destination comes up, `apply` on Review's next). `SetupWizardCoordinator` runs
it and `ConnectionsStore` shows it (`setupPageFacts`): `startSetup(seed:)` on
`pageAppeared(.setup)`, then `pickSetupPad`, `pickSetupDestination`,
`editSetup`, `setupNext`, `setupBack`, `startSetupOver`, and `endSetup` on
leaving. Its draft is mirrored into the binding facts. Review shares
`applyBinding` and `ApplyOverlay` with Edit Binding. Done sends
`setupEnded(.applied)`.

- The pips (`StepPips`) are pinned above, the footer below: ‹ Back, Cancel
  (and Esc), the step's position ("Step 2 of 3 · Destination") and Continue ›
  or Bind; the header's line is "Nothing is changed until the last step".
- **Input** lists the attached pads, or waits with "Plug your controller in".
  **Destination** lists the paired satellites and Moonlight hosts to pick
  and the satellites a sweep heard, each with Pair… and its pairing card in
  the row, exactly as Connections draws them; before the first scan ever it
  is the priming card, with nothing to pick it is "No PCs found yet" with Get
  Satellite ↗, Rescan and, after a refusal, Open System Settings. **Type** is
  the Emulate picker; **Session** the Moonlight app picker; **Feel** the
  pad's switches on the draft; **Review** the binding drawn and "What
  carries".
- A pad unplugged or a host that was live and dropped raises a blocker in
  the page; Start over sends `startOver`, Exit `setupEnded(.exited)`.

## Kit rules

A kit component lives in `Sources/Dish/UI/Kit/` and is drawn from any page's
state. The desktops' C1 to C8, adapted:

| # | Rule |
|---|---|
| K1 | **Two pages that would draw the same thing use a kit component.** One that has a variant is still a kit component. |
| K2 | **A kit component owns its own states.** A page never sets an opacity to say disabled, paints a hover wash or draws a focus ring around one. |
| K3 | **A kit component never reads the domain.** It imports SwiftUI and Foundation only and observes no model (`ImportBoundariesTests.testAKitComponentReadsNoDomain`); it takes values, tokens and closures, and the page hands it its state. |
| K4 | **One name per colour.** A tinted colour is its own `DishTheme` token, never a token times an alpha (`ThemeTokenTests`). |
| K5 | **Colours stay tokens.** A component passes `Color` tokens through and never builds one from components or hex. |
| K6 | **Every state a component can be in is reachable from a mapper test.** A state no test builds is not shipped. |
| K7 | **Tokens only.** A kit component sets no raw spacing, padding, corner, frame or glyph size; each is a `DishSize` or `DishSpace` token (`ThemeTokenTests.testAKitComponentSetsNoRawSize`). |
| K8 | **Glyphs are never recoloured by state.** `BrandIcon` tints by the brand palette; state colour lives in the dot and the chip. |

Today's kit: `ShellHeader` (with `StreamingPill` and `MicChip`), `RailItem`,
`EmptyStateCard` (with an optional hint and actions), `TwoColumnLayout`,
`PairingCard`, `PinCells`, `ScanHeader`, `StateChip`, `CapabilityChip`,
`FlowLayout`, `BindingStrip`, `ApplyOverlay`, `SliderRow`,
`TelemetryFooter`, `StepPips` (the welcome's dots and the walk's pips),
`BlockerCard` and `RailAction`.

## Keyboard

| Keys | Action |
|---|---|
| ⌘, | Settings |
| ⌘1, ⌘2, ⌘3, ⌘4 | Home, Controllers, Connections, Settings |
| ⌘[ | Back, enabled exactly while a page is pushed |
| ⌥⌘O | Toggle Play Command Overlay (D-96) |
| ⌃⌘F | Toggle Play Full Screen |
| Esc | Skip on the welcome; Cancel in the setup walk, through its leave guard; D-96 precedence / Hold Esc 1.2 s in the Play window |
| Return | Next or Finish on the welcome; Continue › or Bind in the setup walk |
