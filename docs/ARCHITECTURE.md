# Architecture

A map of the codebase aimed at people working in it. It says which primitive to
reach for, where the code goes, and what the layering rules are. The protocol
contract lives in `satellite/docs/contract.md`; the macOS-side mapping is
[`contract.md`](contract.md). The design tokens are in [`../DESIGN.md`](../DESIGN.md); the window's shell,
page and kit rules in [`UI_CONTRACT.md`](UI_CONTRACT.md).

Data flows one way. A source of truth owns state, pure reducers and composers
derive from it, the UI binds and renders it, and the UI sends commands back to
the source. The UI never owns domain state, and nothing below the app module
imports SwiftUI or AppKit.

## The prime directive: the engine is independent of the UI

You could delete `Sources/Dish/` and write a different front end (a menu-bar
item, a command-line tool) without touching a file under `Sources/DishEngine/`,
`Sources/DishKernel/` or `Sources/DishCore/`. That is the test for every change,
and the compiler runs it: the four modules are SwiftPM targets whose dependency
arrows point one way, and `Tests/ArchitectureTests` pins which system
frameworks each one may import.

```
        ┌──────────────────────────────────────────────────────────────┐
        │  Dish          SwiftUI projection + AppKit glue               │
        │                binds state ▲             │ calls intents      │
        └────────────────────┼───────────────────────┼─────────────────┘
                             │                       ▼
        ┌────────────────────┴─────────────────────────────────────────┐
        │  DishEngine    sockets · REST · stores · the controller bridge │
        │                the composition root (AppContainer)           │
        └────────────────────┬──────────────────────┬──────────────────┘
                             │ built on             │ built on
        ┌────────────────────┴──────────┐ ┌─────────┴──────────────────┐
        │  DishKernel                   │ │  DishCore                  │
        │  StateSource · Composer ·     │ │  wire codecs · session     │
        │  Controller · Repository ·    │ │  crypto · protocol         │
        │  AsyncState (Foundation +     │ │  constants · policy        │
        │  Combine)                     │ │  reducers (Foundation +    │
        │                               │ │  CryptoKit)                │
        └───────────────────────────────┘ └────────────────────────────┘
```

## The module map

| Module | Role | Depends on | May import |
|---|---|---|---|
| `DishCore` | The pure protocol core: wire codecs, HKDF and AEAD, the protocol constants, the policy reducers (reconcile, backoff, close-notify, TOFU verdicts, the latency window, REST outcomes, the operator-approval verdicts and the approval poll's next step, the binding draft and its apply, a pad's dead zones), and under `Moonlight/` the Moonlight host protocol's pure half: the wire formats and the control seal, the PIN pairing, the host's XML replies and the RTSP text, and the session's rules: controller numbers, what a pad's arrival declares, the pad table the hot path reads (frames, the click's replay, touches, motion, battery), the session reducer and the telemetry conversions; under `Moonlight/Enet/` the ENet client the control stream rides on, a pure state machine with an injected clock; and under `DirectInput/` the pads Dish reads itself: the Switch report decoders, the generic HID descriptor parser and its per-report decode, the Direct model table, the input-source machine (which path a pad is forwarded from, its proof and the "Not responding?" check), the disconnect-burst rule, the player numbers, the per-model remap with its press-to-assign walk and the fixed table the reader applies, and the support capture's sequence and report | nothing | Foundation, CryptoKit |
| `DishKernel` | The dataflow primitives (below) | nothing | Foundation, Combine |
| `DishEngine` | Everything that does IO or owns state: discovery (one `BonjourScan` behind the satellite and Moonlight browsers), pairing, the REST control plane, the UDP data plane, the stores, the GameController bridge, the hot-path routers, under `Moonlight/` the host side's edges (the keychain identity, one-connection HTTP with mutual TLS, the pinning gateway, the host store, the one-connection-per-message RTSP handshake, the UDP control socket and media pinger, the control session that seals input onto the ENet link, the connection object that holds a host's pads and live session, the feedback router, and the host manager that probes, pairs, converges the bindings onto one session per host and forgets), the hub whose rows carry satellites and Moonlight hosts alike, and `AppContainer`, the one composition root: its coordinators run the intents, its six observable stores are all a page sees, and its observer bridge keeps the stores and folds the bindings into what each host is asked to carry | `DishCore`, `DishKernel` | Foundation, Combine, CryptoKit, Darwin, Network, dnssd, SystemConfiguration, GameController, CoreHaptics, IOKit, IOUSBHost, Security, os, AudioToolbox, CoreAudio, AVFoundation, CoreWLAN |
| `DishCrashUpload` | The Sentry SDK behind the Share crash reports switch, armed only by a build that carries an address; the one third-party import in the tree, kept out of the engine, which sees only the `CrashUploader` seam | `DishEngine`, `DishCore`, `Sentry` | Foundation, Sentry |
| `Dish` | The shell (the navigation machine and its store, the rail, the header, the pages), the SwiftUI views and kit, the theme, the localized words, the notification queue, and the AppKit lifecycle glue | all three and `DishCrashUpload` | Foundation, Combine, SwiftUI, AppKit, UserNotifications |

`ImportBoundariesTests` fails the build when a file imports outside its row;
`PackageGraphTests` fails it when a dependency points the wrong way.

Inside the engine the folders are the contract: `Network/` is the control and
data planes and the stores, `Input/` is the controller bridge and the hot
path, `Coordinators/` runs the intents, `UIState/` is the stores the pages
observe, `Adapters/` is the parts `AppContainer` is put together from,
`Models/` is the value types the UI binds, `Audio/` is the pad's own audio
(the routes, the engine, the codec and the HAL units), `Screen/` is a PC's
screen and sound, `Util/` is leaf helpers with no domain state. The engine's
UI-facing surface is `package`-visible; everything else stays `internal`, and
the tests reach it with `@testable import`.

## The kernel primitives

Five primitives in `Sources/DishKernel`, the Swift form of the set
dish-android, dish-linux and dish-windows share.

| You have… | Use |
|---|---|
| state owned from a socket, timer, cache or setting | `StateSource<S>`: exposes `state` read-only, mutates through `setState`, drops equal values, opt-in `start`/`stop` |
| one value purely derived from other state | `Composer<Out>` over one to four publishers: computes eagerly, recomputes on change, drops equal results; keep the transform a free function |
| a side effect driven by a state | `Controller<S>`: `start()` applies the current value and every change, idempotent; `stop()` tears down; implement `apply` |
| durable keyed storage | `Repository<K, V>` / `KeyedRepository`; `InMemoryRepository` is the reference, and every repository passes `RepositoryContract` |
| a request with a clear in-flight and terminal shape | `AsyncState<T, E>`: idle, loading, success or error, with the last good value kept as stale and a typed reason |

Notifications fire on the thread that called `setState`. The UI binds on the
main actor; the hot path never routes through the kernel.

Three more conventions are classes written per feature. A **Coordinator** owns
imperative, cross-cutting commands over several sources and re-exposes a
child's state by reference, never as a copy: `WifiConnectionManager` and
`ConnectionHub`, which predate the kernel, and those under `Coordinators/`. A
**Gateway** is an IO boundary with no domain state: `HTTPClient`,
`PairingClient`, `SatelliteClient`. A **reducer** is a pure free function in
`DishCore` for a `(state, event) -> result` decision.

Where the kernel is wired today: `WakePipeline` composes the streaming count
(a `Composer<Int>` over the hub's bindings and summaries), the pad activity
(`ControllerActivitySource`, a ticking `StateSource<Bool>`) and the keep-awake
preference into a `Composer<WakeState>` that `WakeStateController`, a
`Controller<WakeState>`, follows with IOKit assertions; the preference stores
(`ThemePreferenceStore`, `BackgroundPreferenceStore`, `KeepAwakePreferenceStore`,
`UpdatePreferenceStore`, and `DeadzonePreferenceStore` under the desktops'
`deadzone:<id>`) are `StateSource`s over `UserDefaults` under the
fleet's keys, and each attached pad gets its stored dead zones as it
attaches (`observeDeadzones`); `TelemetrySource` turns the processor's
per-pad tally and the router's send count into the rates Home and
Controllers show, ticking while one of them is on screen; the Edit Binding
page's draft is the pure `BindingDraft` reducer and its one apply
the pure `reduceApply` over `ApplyProgress`, fed by `BindingApplyWatch` (the
host's words and the 8 s budget); `ControllerTypeStore` and `MotionBackendStatusStore` are
`StateSource`s keyed by binding, the first written by the Emulate picker and
read as each descriptor is built (and kept across restarts in the binding
memory, below), the second written from every apply result;
`PairingAttempts` is a `StateSource` keyed by satellite that holds what the
pairing card shows (the client PIN, the approval phase, the typed PIN's
rejections), written by the two pairing paths and ended when a session takes
over or the user cancels;
`UpdateChecker` is a `StateSource<UpdateState>` that runs the
pure `UpdateMachine` reducer and performs the effects it returns; the
notification queue is a `StateSource<[DishNotification]>`; `DiagnosticsSource`
is a `StateSource<DiagnosticsSnapshot>` that re-reads the session facts at
1 Hz while the Diagnostics page shows, and `DiagnosticsLogStore` keeps the
flight recorder's lines that `DiagnosticsRecorder` derives by diffing the
rows and the slots; `composeSlots` and `routeSnapshot` are the pure transforms
behind the slot list and the hot-path table. The coordinators still publish several properties each; moving them
onto single-state sources is listed under limitations.

## Capturing a request: `AsyncState<T, E>`

A `bool busy` or an optional that drops failures cannot tell empty from still
loading, and cannot say why something failed. `AsyncState` keeps the last good
value through a refresh (`toLoading`) and a failure (`toError`), flags it
`stale`, and carries a typed reason the UI localizes. Use it for a catalog
fetch, a scan or a one-shot connect; a lifecycle with more than four states is
a reducer FSM instead.

## Capturing a lifecycle: the reducer FSM

A session is Idle, Linking, Live, Faltering or Stale. The rules that make that
robust: the decision is a pure function of state and event, every pair is
handled (an exhaustive `switch` with no `default`), effects come back as data
and the coordinator performs them, and one notify follows every change. The
reducers in `DishCore/Reducers` are the pure half; `WifiConnection` holds the
state and `WifiConnectionManager` performs the effects.

## Unidirectional flow: the rules

1. **One owner per piece of state.** It lives in exactly one source and is
   exposed read-only. Nobody else stores a copy.
2. **Derive, do not mutate.** Downstream values come from a pure transform.
3. **Effects as data, executed at the edge.** A reducer returns what to do; a
   coordinator or a `Controller` does it.
4. **One notify, then rebuild.** The UI rebuilds from the snapshot; no
   per-field back channels that can miss a transition.
5. **Distinct-until-changed everywhere.** Every state value is `Equatable`.
6. **Commands flow the other way, explicitly.** The UI calls an intent on
   one of the six stores (`Sources/DishEngine/UIState`), which hands it to the
   coordinator that runs it; Settings sends each change as a
   `SettingsMutation`. The resulting state flows back out as a store's fact
   (`slots`, `connections`, `bindingPageFacts`, …), which a page's mapper
   turns into its view state. A view holds no engine object: the scene root
   hands its pages the stores, `NavigationStore` and the toast centre and
   nothing else, and the preferences, the update clock, the crash log, the
   Diagnostics source, the flight recorder and the inspector reach a page as
   facts of `SettingsStore` and `DiagnosticsStore`. `ViewPurityTests`
   enforces it, rule by rule
   ([UI_CONTRACT.md](UI_CONTRACT.md), "View purity"); the scene
   (`DishApp.swift`) and its seams (`Sources/Dish/Services`) are not views
   and wire the engine's publishers to the notifiers directly.
7. **The engine vends data, the app vends words.** A failure is a
   `ConnectionFailure` case; `failureText` in the app is the one place it is
   worded, `L10n` is the one place a key becomes a word, and the String
   Catalog is the one place it is translated. The derivations between a
   model value and what a view draws (a chip's text, a dot's colour, a
   battery glyph, a connection's title and its `ip • UDP port` line, which
   the engine vends as name, address and port) are pure functions under
   `Sources/Dish/UI/Mappers`. A
   decision the fleet shares, such as the capability solver's verdicts or
   the motion indicator's fold, is a reducer in `DishCore`; the mapper only
   builds its inputs from the slot's facts and the user's switches and words
   its output.
8. **A kit component reads no domain.** Anything under `Sources/Dish/UI/Kit`
   (the pairing card, the PIN cells) takes only its view state, tokens and
   closures; a host view beside the page maps the engine's value into that
   state and forwards the closures as intents. `ImportBoundariesTests` pins
   it: a kit file imports only SwiftUI and Foundation and observes no model.
9. **Navigation is data.** `Sources/Dish/Navigation/NavigationMachine.swift`
   is a pure `reduceNavigation(state, event)` over the rail's destination,
   the pushed pages, the rail's collapse, the leave guard and the welcome
   gate; it returns its effects (`persistRail`, `activateWindow`) as data and
   `NavigationStore` runs them and hands `NavigationSplitView` and
   `NavigationStack` their bindings. A rail selection replaces the stack, a
   page pushes onto it, and a page that arms the leave guard gets first
   refusal of every move that would take it off screen. The window, the
   menu-bar item and the keyboard commands all go through it.
10. **A page's lifecycle is an intent.** A page's `onAppear` and
   `onDisappear` forward `pageAppeared` / `pageDisappeared` through
   `SettingsStore` to `AppLifecycleCoordinator`, which starts and stops the
   Diagnostics source, arms and disarms the inspector, re-reads the crash
   log, and ticks the update clock while Settings shows; the view does
   nothing else there.
11. **A failure is told in one place.** A pairing attempt's failure is keyed
   to its satellite (`ConnectionEvent.pairingFailed`); while that
   satellite's pairing card is open the card shows it, and
   `DiscoveryAndPairingCoordinator` hands only the others to the toast.

## Threading and the hot path

Every controller event takes one path, and takes no lock on it.
GameController calls a pad's handlers on that controller's own serial
`userInteractive` queue (`com.tinkernorth.dish.input.<slot id>`, one per slot,
kept across a re-attach), handed to it as its `handlerQueue` before any
handler is installed, so no event waits behind the main thread or another
pad. The handler samples the pad into the core's `PadSample`
(a pad GameController vends without the extended profile is read through
`physicalInputProfile` instead: `GameControllerInput+Profile` resolves the
core's `ProfileLayout`, the generic table of Apple's `GCInput…` names or the
N64's, against the pad's elements once at attach, so the handler walks fixed
arrays into a `ProfileSample` whose C buttons rail the right stick; no set,
array or string is built per report), `wireReport` turns it into a `GamepadReport` (up-positive sticks, as XUSB and
every other client have them), and the pad's `PadFeed` takes it: a report
that repeats the last one published is dropped there, the dead zones come
from an atomic word, the record the inspector and the telemetry read is
written under a seqlock, and the report goes to the route the feed holds
(a `SatelliteClientSink` with the connection's live client and the pad's
controller index, or a `MoonlightPadSink`, and the switches in force, all
resolved on the main actor and handed over through a mailbox). A pad's
extended buttons ride the same `GamepadReport` as one word (`extButtons`),
latched and recorded with the rest of the report, and the INPUT frame is 13
or 17 bytes by the session's settled protocol version, read once per report
from the client's atomic word as the touchpad frame's shape is. The client then leaves the report in a 128-byte-aligned unified cell of its
session's bounded ring (`DatagramRing`: 256 × 1536 B = 384 KiB) and takes
the turn on `TurnQueue` inside `SatelliteSender` to seal and call `sendto`
directly on the calling thread, so reports leave with zero wake-up hops.
When another thread already holds the turn, the caller returns without
waiting and the current holder drains its report up to `maxPerCall` before
handing any remainder to the `.userInteractive` overflow sender thread via
`DispatchSemaphore` (0 Hz idle sleep). Cold or lower-QoS traffic (the 2 s
heartbeat and battery reports) uses `sendDeferred` so low-QoS threads never
hold the turn across `sendto` ahead of input threads. Because only the turn
holder draws counters and seals, datagrams leave in strict monotonic counter
order (matching Satellite's `counter <= lastCounter` replay guard), and
CryptoKit's sealed box is the one allocation (0 Dish-added allocations,
pinned by `HotPathAllocationTests`).
The receive loop blocks on
`Darwin.poll()` over the UDP socket and a non-blocking wake pipe so socket
teardown wakes in under a millisecond without stalling the main actor. The routes are built on the main actor whenever the table is,
and again when a connection's client comes or goes, never per report. No
`Task`, no `await`, no main-actor hop, no
Combine on that path. The handler installs are `nonisolated`, so the compiler
refuses a handler that reaches for main-actor state; the slot bookkeeping
(attach, detach, the published slot list) stays on the main actor. Session material is one `SessionGeneration`,
guarded by `TurnQueue`: a re-key runs exclusively between two datagrams via
`alone`, discards old-session queued items, swaps key and token, restarts
the counter and bumps the session stamp in one step.

A pad bound to a Moonlight host leaves its feed for a `MoonlightLaneSink`
(pre-resolved `MoonlightPadLane` with zero per-report lock lookup), writes
its plaintext frame directly into a 128-byte-aligned cell of
`MoonlightOutboundRing`, and takes the turn on `TurnQueue` inside
`MoonlightControlSession`. The calling thread claims the next control
sequence, seals with AES-128-GCM into a preallocated scratch buffer, queues
the reliable command into `EnetClient`'s preallocated retransmit slab, and
flushes up to `maxPerCall` commands in one coalesced UDP datagram via
`UdpControlTransport` with zero wake-up hops and 0 Dish-added allocations
(`HotPathAllocationTests`). Contended callers return without waiting while
the holder drains and coalesces their reports, waking the `.userInteractive`
RX/service thread via its non-blocking wake pipe only on overflow. Cold and
lower-QoS traffic (`Arrival`, atomic weight-2 `Replug`, `.utility` battery
reports, and video `IDR`/`RFI`/`FEC` control packets) uses deferred hand-off
so low-QoS threads never hold `taken`. RX `poll()`, inbound AES-GCM
decryption, and event/link callbacks run strictly outside `taken`.
`LockLawTests` pins zero locks on every Moonlight hot role.

The return paths run the other way in one hop: a `RumbleCommand` or
`LightbarCommand` arrives on the receive queue, which resolves and gates it
against the `FeedbackRoutes` its handlers captured when the routing last
changed (the slot bound to the connection's controller index,
`SatellitePadKey`, behind that controller's rumble switch, and the global
light-bar switch) and posts it to the pad's `FeedbackPad`, where the newest
command of each kind waits. One serial queue, `dish.feedback`, at the input
queue's quality, takes it and drives the actuators it owns (`PadActuators`:
each slot's controller, its haptic engines and their players, its light, its
triggers and its player index); the main actor is not on the way. The queue
also keeps the game's newest light bar, player and trigger effect per pad
(`BenchSurfaceState`), so an inspector test that holds one of those
surfaces (`FeedbackBenchRunner`) leaves the game's values waiting and puts
the newest back when it ends. The audio messages find their pad the same way: `PadAudioTable` lives on the
main actor and publishes an immutable `[PadAudioHandlers?]` snapshot into
`SatelliteClient`'s lock-free handler mailbox, so `MSG_SPEAKER_AUDIO` and
`MSG_HAPTIC_AUDIO` dispatch on the receive thread with zero locks.

## Performance laws

Every steady-state, startup, idle-power, and UI scaling invariant is pinned by
`LockLawTests`, `PerformanceGuardrailTests`, `MapperScalingPerfTests`, and
`DishBench --smoke`:

- **Zero Keychain or JSON churn on 1 Hz ticks.** `CertPinVault`,
  `ConnectionStore.remembered()`, and `BindingMemoryStore.bindings()` maintain
  in-memory write-through caches so `ConnectionHub.rebuild` and 1 Hz ticks make
  zero `SecItemCopyMatching` IPCs and zero `JSONDecoder` runs.
  `ConnectionStore.migrateLegacyKeys()` runs once behind a sentinel flag, and
  `DevicePreferenceStore` skips `Host.current().localizedName` IPC when
  `device_name` is already stored.
- **High-frequency telemetry stays off structural snapshots.** Per-host RTT
  (`latencyMs`) and reconnect countdowns (`retryInSeconds`) live in
  `HostTelemetryStore` (`ConnectionsStore.hostTelemetry`), observed strictly by leaf
  views (`LiveTelemetryLeaves.swift`). Structural `ConnectionSummary`
  publications, `MenuBarMenu`, `AudioPipeline`, and card grids never rebuild on
  1 Hz RTT jitter. Each store publishes granular `*Facts` slices; no view reads
  the aggregate `ShellFacts`.
- **Zero-lock receive and direct UDP sends, zero-alloc audio/USB.**
  `SatelliteClient.sendReport` (via `SatelliteClient+IO.sendEncrypted` and
  `SatelliteSender`) and `MoonlightControlSession` both leave hot input frames
  in preallocated 128-byte-aligned cells and seal/send directly on the calling
  thread via `TurnQueue` with no lock, no producer wait, and 0 Dish-added
  allocations (`HotPathAllocationTests`; Moonlight coalesces up to `maxPerCall`
  ENet reliable commands per turn into a single UDP flush),
  `PadAudioTable`
  publishes lock-free handler snapshots, `OpusEncoder`/`OpusDecoder` reuse
  preallocated PCM/packet scratch buffers, `UdpControlTransport` uses atomic
  in-flight tracking with no lock on `Input`/`MoonlightUdp`, and
  `IOUSBHostOutputPipe` reuses DMA-mapped `interface.ioData` buffers keyed by
  report length (guarded against `close()` before `interface.destroy()`).
- **Idle power and window-minimization pause.** `NSWindow.didMiniaturize` /
  `didDeminiaturize` (plus hide, close, and sleep) pause `TelemetrySource`,
  `DiagnosticsSource`, `InputInspector`, `HostTelemetryStore`, foreground
  discovery, and `DishLoaders` `TimelineView` animations (capped at 30 FPS and
  stopped on populated idle `ConnectionsPage`). Background timers carry explicit
  leeway and stay disarmed when idle (`IOKitHidPadReader` reconcile/streamWatch,
  `ControllerActivitySource`, and per-pad `IOPSCopyPowerSourcesInfo` battery
  timers).
- **Single-pass startup and 100+ card scaling.** Launch compares tiny
  `ControllerDb` manifests first and decodes only the active locale (+ `en`)
  from the winning source; `THIRD_PARTY.md` loads lazily on `LicensesPage`;
  `PadAudioFunctionSource` queries CoreAudio off the main actor, unregisters
  its exact listener block on `stop()`, and drops stale in-flight background
  refreshes via a generation counter. Card mappers hoist `slotsById`,
  pre-filter search queries before constructing `HomePcCardModel`, skip dead
  legacy cards on `ControllersPage`, isolate roving focus `@State` into child
  content views, avoid `[Item.ID]` allocations in `RovingCardGrid`, and cache
  layout measurements via `Layout.Cache` in `TwoColumnLayout` and `FlowLayout`.
- **Observability and Release builds.** `PerfSignposts` (`OSSignposter`) wraps
  startup phases, `ConnectionHub.rebuild`, and page mappers at zero cost when
  unattached. `scripts/build-app.sh` builds with `-cross-module-optimization`
  and `-g`, and `bundle.sh` extracts `Dish.dSYM` beside `Dish.app` (outside
  `.build/`) via `dsymutil` and strips DWARF debug sections (`strip -S`) before
  signing so `CrashHandler`'s local `backtrace_symbols_fd` stays symbolicated.

## Direct input: the HID reader beside GameController

Nintendo's Switch Pro (057e:2009), N64 (057e:2019) and SNES (057e:2017)
pads are read by Dish itself, by model: macOS lists the N64 pad and
delivers none of its input. A gamepad GameController does not support
(`GCController.supportsHIDDevice` still no after four checks over about
30 ms, as SDL waits) and whose report descriptor the core can decode is
read the same way. Valve's Steam Controllers (2015: 28de:1102, receiver
1142; 2026: 1302, receivers 1304 and 1305; over Bluetooth LE 1106 and 1303,
each a model of its own) are read by their own decoders, but only once the
user picks Direct (`DirectRule.optIn`). An 8BitDo
Ultimate 2 in X-input mode (2dc8:310b), an Xbox 360 pad on a vendor-class
USB interface that neither GameController nor IOHIDManager sees, is read by
a second reader over IOUSBHost (below). Everything else stays on
GameController.

- **The reader.** `IOKitHidPadReader` owns one `IOHIDManager`, matching the
  Nintendo and Valve models by identity, every device of those two vendors
  (so a row the data serves later meets its pad at the next attach: the
  matching is set once, as the reader starts) and every game usage, all with
  `GCSyntheticDevice` false, scheduled on the run loop of a thread of its own
  (`com.tinkernorth.dish.hid`), never the main one. Each candidate
  (`hidPadCandidate`, decided from the device's properties alone) is opened
  with `kIOHIDOptionsTypeNone` as it arrives, a Steam Controller only once
  claimed: Dish reads the reports alongside macOS and never seizes the
  device. What is ever sent: the Switch start sequence, and a claimed Steam
  Controller's own reports (both below). Gamepad usages need no Input
  Monitoring permission and no entitlement. A device whose collections
  include a keyboard, a mouse or a touchpad does: IOHIDFamily marks it
  `RequiresTCCAuthorization` and `IOHIDDeviceOpen` asks for Input Monitoring
  before it opens, which is why the 2026 Steam Controller, whose one
  interface carries its keyboard and mouse, and either pad over Bluetooth,
  whose one device does, are opened only on the user's pick. Asking blocks until the user answers (`IOHIDRequestAccess` waits on
  TCC with no timeout), so the reader reads the standing with
  `IOHIDCheckAccess` first (`claimStep` in DishCore), opens only when no
  prompt can come of it and asks on a queue of its own, never on its
  thread. Arrival and removal hop to the main actor; a pad GameController
  turns out to read is released again.
- **The Switch start sequence.** A Switch-family pad on USB streams its full
  0x30 reports only once its link runs at 3 Mbit with its timeout off: the
  USB handshake (`80 02`), the switch to 3 Mbit (`80 03`), the handshake
  again (`80 02`), the timeout disable (`80 04`), then subcommand `03 30`,
  full report mode, and subcommand `40 01`, the IMU enable, the order
  Linux's hid-nintendo and SDL send. A Pro sent dish-android's three packets
  (the handshake, the timeout disable and the report mode) stays silent, and
  a Pro never sent the IMU enable streams every IMU word as zero. macOS's
  driver leaves the Pro and the N64 silent (a pad that streamed before was
  most likely started by Chrome's own Nintendo support), so a lane that
  reads Switch reports marks the time of each full report, and
  `SwitchStreamWatch` (DishCore) decides on a 250 ms tick on the reader's
  thread: a pad that streams is never started; a silent one waits out a
  one-second grace for Apple's own handshake, then gets the six packets, one
  per tick, so starting one pad never stalls another's reports, and a
  sequence once started is finished, since the Pro streams from its fourth
  packet and the two subcommands after it configure that stream; a stream
  that stops for two seconds gets them again; sequences that bring nothing
  repeat every three seconds, then every ten. Rumble over HID goes only to
  the 2026 Steam Controller.
- **Steam Controllers, on the user's word.** Reading one turns its keyboard
  and mouse emulation ("lizard mode") off, so its machine settles on
  `.offered`, the lane stays closed and Controllers shows its model's offer
  card (`DirectOffer`, one per model, so a receiver's four slots make one).
  Use Direct picks Direct for the model (stored in `usb_path_choices`, so
  the next connect is claimed at once); the paths `claim` each lane and the
  reader opens it there. A refused open (`ClaimRefusal`: Input Monitoring,
  or busy) goes back to the main actor and the offer says why; Standard is
  the hand-back, which `unclaim`s. Each lane's writes run on a
  `SteamOutput` queue of their own, never the reader's thread, from the
  core's `SteamPlan`: the 2015 pad is quieted (the desktops' clear mappings
  and settings) and restored on every release (default mappings, default
  settings, the right pad's mouse), since its settings persist until it
  reboots, and `willTerminate` restores every claimed pad before the app
  exits; the 2026 pad gets lizard mode off and its IMU on, lizard mode off
  again every three seconds while it is read (its firmware's watchdog turns
  it back on, which is also how it is restored), and its haptic rumble
  report, re-sent every 40 ms inside the firmware's safety stop until the
  host's hold ends. A receiver's slot is a pad only while its controller is
  there: the lane marks it on the first state report or connect event (the
  2015 receiver is asked with `ID_DONGLE_GET_WIRELESS_STATE`), the output
  configures a controller fresh from a boot, and a disconnect releases what
  it held before the slot hides.
- **A Steam Controller over Bluetooth LE, as SDL reads it on macOS.** SDL's
  macOS backend (`src/hidapi/mac/hid.c`) reads both pads through
  IOHIDManager, not CoreBluetooth: macOS's HID-over-GATT device carries
  Valve's reports beside the pad's keyboard and mouse, so the reader opens
  it like the cable's, the one device being the controller (SDL takes any
  Bluetooth device of the model). The 2026 pad's reports and writes are its
  cable's, its state on report 0x45. The 2015 pad's input report 3 carries
  one 18-byte segment of a packet, and `decodeSteamControllerBle` assembles
  the segments (SDL's `WriteSegmentToSteamControllerPacketAssembler`) into a
  buffer the lane made once and reads the state packet's chunks, those it
  leaves out keeping what they last said, through the cable's mappings; its
  quiet sequence is SDL's reset and sensor enable and its restore the
  cable's, each one segment on feature report 3. Its slot ids are its own
  (`hid:28de:1106`, `hid:28de:1303`), and so is its stored pick.
- **One device, one lane.** IOHIDManager hands back a separate device
  reference for every matching rule a device satisfies, so a Nintendo pad,
  which matches its model rule and the game-usage rule, arrives twice and
  leaves twice. `HidEntryRegistry` keys the reader's devices by IORegistry
  entry ID: the first reference opens the lane, a second is ignored (also
  after the pad was released to GameController), and the device ends once
  whichever reference reports the removal. Once a second the reader also
  checks its lanes against the devices the manager still lists and ends any
  whose device is gone, so a missed removal cannot leave a ghost pad.
- **A lane per device.** `HidPadLane` holds the report buffer IOKit writes
  into, sized from `kIOHIDMaxInputReportSizeKey`, the decoder and its state
  (the Switch sticks' reach, or the descriptor's `HidGamepadLayout`), the
  last report seen and published, and a lock-guarded raw counter. The
  callback decodes in place (no `Data`, `Array` or `String` per report) and
  publishes through the processor under the pad's slot id (`hid:057e:2019`,
  `#n` for identical pads) only when the report changed something and only
  while the pad's source is Direct; motion every report that carries it,
  and the pad's battery posted to the main actor on change, which sends the
  lower of it and the Mac's (`lowestBattery`) at once and on the 30 s
  heartbeat, the Mac's alone for a pad that reports none. The first second's count
  is logged once per attach as `DEVCAPS DIRECT`.
- **An XUSB pad, through IOUSBHost.** `XusbPadReader` reads on a queue of
  its own (`com.tinkernorth.dish.xusb`, in the HID reader's lock-law role)
  over a bus seam. In the app `IOUSBHostXusbBus` watches every USB device,
  asking the reader as each arrives whether it reads its model by the data
  in force then (`xusbReads`: the table's XUSB rows and the data's `auto`
  Xbox 360 rows), and every interface (IOUSBHostInterface matching
  takes only the USB class specification's key combinations), selects a
  device's first configuration when none is selected (a vendor-class device
  arrives unconfigured: Apple's composite driver configures device classes
  0 and 7 and the interface-association class only, and macOS's own
  XboxGamepad.dext gives Microsoft's pads a device-level personality for
  it), and hands over each interface. The reader opens the ones
  `xusbPadCandidate` names (the FF/5D/01 triple and an XUSB row of the
  model table or of the data in force as the interface arrives) for itself
  alone, reads the first interrupt IN endpoint a
  report at a time into a `HidPadLane` whose decoder is the core's
  `decodeXusbReport` (`XusbReadLoop`: the completion made once, the report
  decoded in place in the pipe's buffer, then the next read), and gives the
  lane an `XusbOutput` on the first interrupt OUT endpoint, which writes the
  core's rumble report on a queue of its own and the stop when the host's
  hold ends and before Dish quits, since the pad holds a level until it is
  sent another. From the lane on it is a Direct pad like any:
  `whenMacOSCannot`, its GameController probe always no, the same slot,
  feed and return paths, no motion, no extended buttons, no player lights
  and no support capture. An interface another client holds refuses the
  open; the paths hear the arrival and a `busy` refusal, so the pad never
  shows, and its unplug ends it like any. `DirectPadReaders` hands the
  paths' one reader seam to both readers.
- **A Steam Controller's trackpads route by the slot's pick.** The Steam
  decoders hand the lane raw pad samples beside the report (`SteamPads`:
  live, x, y, click; the 2015 pads through SDL's ±15° shell rotation), and
  the core's `routeSteamTrackpads` composes them by the pick and the model:
  the 2015 right pad as the right stick with its click as R3 (`stick`), both
  pads on the one touch surface, left half and right half (`pad`), the right
  pad as the cursor and left button with the left pad's click as the right
  button and its vertical travel as the wheel (`mouse`), or the clicks on the
  extended-buttons word alone (`off`); every position lands in at most one
  wire field and every click in exactly one. The pick reaches the lane as
  one atomic word (`useTrackpadPick`), written on the main actor whenever
  the slot list is rebuilt from the preferences in force
  (`effectivePreferences`: the store's pick where the model offers it, else
  the model's default, held to the emulated type's surface and the host's
  mouse grant; the slot list, the wire and the lanes read that one
  resolution) and read per report. The surface leaves through the pad's
  feed as a `TouchpadSample` only when it changed or the wheel turned,
  with the POINTER frame's right button and `scrollV`, and is lifted once
  when the lane stops forwarding; nothing is allocated per report.
  `LockLawTests` runs a Steam lane in `pad` beside the Switch Pro's.
- **One machine per pad.** `InputPaths` runs the core's input-source machine
  on the main actor for every pad, Direct lanes and GameController pads
  alike, and runs its effects: the gate's route, the slot list, the stored
  pick (`usb_path_choices`, `UsbPathChoiceStore`), the flight recorder. Its
  per-slot `SlotInputPath` facts (path, reason, proof, check, picks, raw
  rate, layout guessed, whether it can be remapped, rumble carriage, player
  number, disconnect burst) reach the UI as `inputPaths` in the facts of
  `ControllersStore`; its intents are `startInputCheck` and `pickInputPath`.
  The button walk (`ButtonCheck`) and the support capture
  (`SupportCaptureService`) are the paths' own objects too, so the composition
  root gains no property: they publish into `DiagnosticsStore`
  (`buttonCheckFacts`, `supportCaptureFacts`), start and end with their pages
  (`pageAppeared`), and take their intents from that store.
- **The hot path never hops per report.** Each pad's `PadGate` is the one
  word its hot path reads: which source is published, and a "tell me" bit
  per source. The main actor raises both bits while the machine needs an
  event (the pad is unproven, or a "Not responding?" check runs). A change
  that finds its source's bit raised lowers it and posts one event to the
  main actor, so a check hears each source at most once however fast the
  pad sends; nothing else on the path touches the main actor. The word is
  under an unfair lock: Swift's `Atomic` needs macOS 15.
- **A stored remap is a fixed table on the hot path.** "Check the buttons"
  writes a generic pad's remap per model under `joystick_remaps`
  (`JoystickRemapStore`, the desktops' `JoystickRemapStore` fields, with
  Guide as one extra field they ignore). `InputPaths` turns the model's
  entry into a `HidRemapTable` (DishCore: each declared button's wire bits
  in a `SIMD16`, the hat flag, the trigger sources, the stick axes and their
  Y inversion, no collection) and swaps it into each lane of the model
  whole, behind a lock, when the store changes and at arrival. The lane's
  decode reads the declared sources (`HidRawState`: the button bits by
  declared index, the d-pad, the six axes) and the table maps them to the
  wire; with no table the lane reads the model's own button order as
  before. Nothing is allocated per report on either road. The walk itself
  (`RemapAssign` in DishCore, the desktops' `withAssignment` and their
  capture gates) listens through the same `PadGate`: while its page shows
  the gate is open, the lane keeps the pad's rest, and a raised wish posts
  the next raw change once (a button newly held, the d-pad moved off
  centre, an axis crossing out past 16000 from rest); the walk raises the
  next wish as each control lands, and nothing else hops to the main actor.
- **"Help support this controller" opens the device, never seizes it.**
  `SupportCaptureService` (main actor, owned by `InputPaths`) drives the
  core's `SupportCapture` sequence. Its `IOKitHidReportCapture` runs one
  session at a time on a thread of its own
  (`com.tinkernorth.dish.hid-capture`): an `IOHIDManager` matching the
  device the page names (its USB identity, or the product name
  GameController shows, among the game usages), `GCSyntheticDevice` false,
  the first match opened with `kIOHIDOptionsTypeNone` alongside macOS and
  Dish's own reader. The report callback copies each report into a
  `HidReportRing` of 64 preallocated 128-byte slots (a repeat of the last
  report is not written), so the hot path builds nothing; the service drains
  the ring every 100 ms on its own timer, not a view's. The descriptor
  (`kIOHIDReportDescriptorKey`, the operating system's copy), product,
  manufacturer, transport and interface number are read once as the device
  opens; never its serial number. Beside the ring's slots, its first twenty
  reports are kept whole, repeats included, each stamped with its uptime on
  arrival; the service takes them as the person moves on from "At rest" and
  places them on the wall clock (`restReports` in the core). The result is
  text on the page, and the same capture in `usb-descriptors-v1`'s terms
  (`bundleCapture`, the text as its `guided`) for the diagnostics file,
  where it takes the device and configuration descriptors of the pad's USB
  device that Diagnostics read: nothing is sent, and the issue link opens
  with only its title filled in.
- **R7: a Nintendo controller GameController lists is a carrier.** A
  `GCController` whose product category names a Direct-by-model pad ("Switch
  Pro Controller", "Switch N64 Controller", the SNES pad's) gets no input slot
  and publishes nothing, so no pad is read twice; its handlers stay
  installed and only tell its pad's machine of a change during a check. When
  exactly one such controller and exactly one HID device of the model are
  connected it carries the Direct pad's rumble and player lights: it is
  filed under the Direct pad's slot id in `controllersById`, so the return
  paths reach it unchanged; otherwise the slot's facts say why rumble is
  unavailable. A Standard pick (offered only for a Pro GameController shows)
  hides the Direct slot and attaches the carrier again as an ordinary pad.
- **A carrier with no lane falls back to Standard.** R7 must never leave a
  pad silent: when Dish's reader has no lane of a carrier's product ID (it
  missed the device, a Switch Pro over Bluetooth that did not match) the
  pad would get input nowhere. Each carrier has a `CarrierStanding`
  (DishCore, `standCarrier`): `waiting` from its arrival, publishing
  nothing; `followsLanes` once a lane of its model is there (R7 as above);
  `fellBack` when the 2 s settle window (`CarrierFallbackRule.settleMs`, on
  the paths' injected scheduler) closes with no lane. A fallen-back carrier
  is read through GameController under a stand-in machine of its own, whose
  decision (`PadPathFacts.fellBackToStandard`) is Standard with the reason
  "Dish couldn't read it directly, so macOS reads it" (or "Your pick" for a
  stored Standard), so it is proven, checked and numbered like any pad. The
  standing is sticky for the connection: a lane of the model that arrives
  later joins on Standard too (its machine takes over from the stand-in,
  the carrier keeps publishing, the lane publishes nothing), so nothing
  flaps and nothing is read twice; only a reconnect or the user's pick
  ("Use Direct", now that a lane decodes it) moves it.

## The controller database

The fleet's list of controllers (dish-website `docs/controller-db.md`) ships
in DishCore's resources under `controllers-v1/`, byte for byte with its
manifest, and is read through `CoreResourceBundle`, which asks the app's
`Contents/Resources` first as `ResourceBundle` does. `decodeControllerDatabase`
turns `controllers.json` into immutable `ControllerRecord`s (the
`platforms.mac` rule applied), `ControllerStrings` holds the words with `en`
as the fallback, and `ControllerIndex` maps `vid:pid` to record. The check's
decisions are pure (`controllerDbGate`, `manifestStep`, `installStep`);
`ControllerDbSource` (a `StateSource<ControllerDbStatus>` with the index as a
second source) performs them over the `ControllerDbGateway`
(`ControllerDbHTTPClient` in the app), keeps the download in
`ControllerDbCache` (a `Repository` swapped whole), and is switched by
`ControllerDbPreferenceStore`. The index reaches `InputPaths`, which hands
`ServedDirectModels` to both readers (the table first, the data after it,
read as each pad attaches)
and checks each Direct pad's hardware against its record's `expect`, and
`DiagnosticsSource`, which matches every pad to its record and its issues.
Each Direct lane carries a `DirectWrites` mailbox its writers post the last
write's verdict into; the paths take it on the Diagnostics tick.
`PadOutcomesStore` keeps the answers to "Did it work?", and
`diagnosticsBundleFacts` folds what the page renders into the core's
`dish-diagnostics.v1` builder, whose file the app hands to the person's mail
app through `DiagnosticsMailer`. A support report adds the second cut:
`ReportPreparationSource` (a `StateSource` of an `AsyncState`) asks every
live satellite whose probe names 2.3.0 or later for its own view through
`WifiConnectionManager.connectionSnapshots` (the `HTTPClient` gateway,
two seconds; the core's `satelliteAnswersDiagnostics` and
`hostSnapshotVerdict` decide) and reads the Mac's conditions through the
`DeviceConditionsReading` gateway (IOKit power sources, `ProcessInfo`,
CoreWLAN without the network's name, and IOKit's count of
`AppleUSBHostController` services for `usbHost`, decided by the core's
`usbHost(controllerCount:)`); `sessionFacts` reads each session's
slots, the apply answers `SlotApplyStore` keeps, the ack, the RTT window and
the client's `WireTally`; `PadFeedback` keeps each pad's `FeedbackTally`.
Both tallies are relaxed counters the hot path bumps and never reads.

What the file says of a pad's hardware is read off IOKit without opening
the pad (`Input/HidHardwareDetail.swift`, `Input/UsbRegistry.swift`,
`Input/UsbDescriptors.swift`): the version (`kIOHIDVersionNumberKey`) and the
interface number from the HID device's own properties, and, for a pad on
USB, the `IOUSBHostDevice` found at most three parents up the service plane:
its entry's id and each `IOUSBHostInterface` child by its number and class
triple. The census reads that once per device, the HID reader as it attaches
a Direct pad (USB only, on its own thread), the XUSB bus as an interface
arrives, and the XUSB reader adds the addresses of the pipes it opened.
`DiagnosticsSource` then reads each USB device's raw descriptors once, on the
main actor, through the `UsbDescriptorReading` seam: the device descriptor
rebuilt from the `IOUSBHostDevice`'s registry fields and every configuration
descriptor through IOUSBLib's device interface, which hands them over as
received from the bus without the device being opened (IOUSBHost's own
objects need an exclusive session, which macOS's drivers hold for a pad).
A HID pad's interrupt endpoints come from the configuration in force, and
the configurations ride the capture. `descriptorSha256` and the capture's
`device` are null: the rebuilt device descriptor is not yet proven equal to
the bus's (`Tests/PARITY.md`).
The IOKit classes read for the file are `IOHIDDevice` (properties),
`IOUSBHostDevice` and `IOUSBHostInterface` (registry entries),
`IOUSBDeviceInterface100` (IOUSBLib, never opened) and
`AppleUSBHostController` (counted for `usbHost`).

## Satellite driver status

`ServerCapabilitiesDTO` reads availability only for an identified backend
with an explicit answer. The connection owns that reading and the driver's
reply to each controller request. When a session PUT returns mixed results,
an explicit backend refusal takes precedence. A subsequent successful
apply clears a previous refusal. A re-key updates this verdict. It settles
an outstanding registration only when it carried the same request. The
first answer from either PUT completes the request, so a delayed reply
cannot undo the result or confirm another pad's edit.

`WifiConnection.localSessionId` identifies one attempt from linking to
disconnect, even when a reconnect reuses the satellite's connection ID.
Disconnect clears the readings and invalidates outstanding replies.
Controller results also require the same slot ID and descriptor that went
out with the request. Each retry gets a new request ID, even with an
identical descriptor. A delayed renewal can update driver status only for
requests that are still current.

`hostBackendOf` in DishCore combines those facts with the heartbeat's bus
state and active count. `ConnectionHub` exposes the warning on a live PC,
and Diagnostics can also show the idle state. The support file keeps the
original heartbeat fields. See the enriched heartbeat section of
`satellite/docs/contract.md` and the cases in `SessionFactsLiveTests` and
`WifiConnectionManagerDataPlaneTests`.

## Several pads on one satellite

A satellite session carries up to the host's reported limit, capped at 16
by `SatelliteSlots.maxPerSatellite`. `WifiConnection` keeps each pad's index,
type, capabilities, family, switches and confirmation status in a
`SatelliteSlotTable`. A pad takes the lowest free index when it attaches
(`SatelliteSlots.lowestFreeIndex`) and keeps it until unbound.
`WifiConnection.editSlots` publishes once per edit and queues only the
indices whose descriptor appeared, disappeared or changed. In a live session
`syncSlots` sends a PUT to `/api/connections/{id}/controllers/{idx}` for each
queued descriptor and a DELETE for each vacated index. The session PUT
(open, re-key, reconcile) carries the whole set in index order.
The heartbeat's bitmap is checked against every confirmed index,
and a drift is healed by the GET and the whole re-PUT. `ConnectionHub.bind`
lets the satellite take the pad before the binding table publishes, so the
routing table, the audio bindings and the return paths that follow the table
already know the pad's index. A full satellite refuses another pad.

Each slot has its own descriptor, switches, route, return paths and audio
lanes (handlers and microphone sequence by index). The session, token,
counters, host-feature grant and host audio verdict belong to the
connection. The session requests mouse control if any pad selects it.

## Bindings across restarts

The hub remembers every binding, one record per pad and of one kind: a
satellite binding under `wifi_binding_list` (`BindingMemoryStore`, the
satellite's id and the type picked, nil for the pad's own), a Moonlight one
under the fleet's `moonlight_binding_list`. A bind and a type change write
it; the user's Unbind and a Forget of the host drop it; a pad that leaves, or
that its satellite refuses, keeps it. `BindingCoordinator` follows the pads,
the satellite pool and the Moonlight records, and asks the hub for the
bindings due (`takeDueStandingBindings`): a remembered binding whose pad is
attached and unbound and whose destination is known here, tried once while its
pad stays attached, then again when it returns. Each is bound through the same
`bind` intent a page uses, its pick written first.

An explicit Apply records the previous choice before asking the PC.
When a satellite refuses it, `BindingCoordinator` restores the saved choice and
releases the active route. `BindingFacts.rejected` keeps the attempted
destination and type in memory for each attached pad, independently of
the editor draft. Home reads that fact for Try again. A retry uses the
normal apply watch. Unbind, forgetting the PC and detaching the controller
remove the matching retry.

The main actor owns every published property. `LifecycleSignals` carries the
host's sleep and wake into the engine as publishers, so the engine never
imports AppKit. Losing focus is not a signal: `GCController.shouldMonitorBackgroundEvents`
is set at the first connect, so input keeps arriving while another app is in
front and nothing is released when Dish stops being frontmost.

The HID census (`Input/HidDeviceCensus.swift`) is the one IOHIDManager in
the app, behind the `HidCensusReading` seam: it matches usage page Generic
Desktop with Joystick, GamePad and MultiAxisController and
`GCSyntheticDevice = false` (Apple's only supported way to leave out the
devices macOS 14 and later synthesise), is never opened, and is scheduled on
the main run loop only while the Diagnostics page shows, re-read on its 1 Hz
tick and on every match and removal. It reports each device's name, ids,
transport and `GCController.supportsHIDDevice` (cached per device, as
GameController.h asks); a test hands `DiagnosticsSource` a fake. The
transport is IOKit's `Transport` word with the Bluetooth link kept in it:
`Bluetooth` is classic HID, `BluetoothLowEnergy` and the spaced `Bluetooth
Low Energy` are HID over GATT. A GameController pad takes the transport the
devices matched to it by name agree on (`transport(forPadNamed:)`, the same
carriers `hardwareId(forPadNamed:)` reads).

## Project layout

Eight modules and seven test targets, every one built with warnings as errors
(`Package.swift`; only the test-support `LegacyFileKeychain` target is
compiled with warnings suppressed, as its header explains):

```
Package.swift
Sources/DishCore/          the pure core: ProtocolConstants, Wire/ (codecs, crypto), Reducers/,
                           DirectInput/, Moonlight/, ControllerDb/, Measurement/, Update/,
                           Resources/controllers-v1/ (the bundled controller database)
Sources/DishKernel/        StateSource, Composer, Controller, Repository, AsyncState
Sources/DishAtomics/       C atomics for the hot paths (macOS 13 has no Synchronization module)
Sources/DishEngine/        AppContainer, the composition root, with Adapters/, Coordinators/ and UIState/, and
                           Network/, Input/, Audio/, Moonlight/, Screen/, ControllerDb/, Diagnostics/,
                           Measurement/, Update/, Models/, Util/
Sources/DishCrashUpload/   the Sentry SDK behind the crash-reporting switch
Sources/DishTokens/        the generated design tokens
Sources/Dish/              the app: DishApp.swift (@main), Scene/, L10n/, Navigation/, Notifications/,
                           Services/, UI/ (Shell/, Pages/, Kit/, Mappers/), Resources/Localizable.xcstrings
Sources/DishBench/         the frame-path bench (tools/bench/README.md)
Tests/DishCoreTests/       interop vectors, reducers, decoders
Tests/DishKernelTests/     every kernel primitive
Tests/DishEngineTests/     unit and live suites; Support/FakeSatellite/
Tests/DishTests/           the funnel, the mappers, the AppKit glue
Tests/DishCrashUploadTests/ the crash uploader behind its switch
Tests/DishBenchTests/      the bench's scenarios and reports
Tests/ArchitectureTests/   the rules a compiler cannot read, and the documents' facts
Tests/Support/             DishKernelProbes, DishTestSupport, LegacyFileKeychain
Tests/PARITY.md            what the other clients have, and what is confirmed on hardware
Resources/Dish.svg         the fleet's app mark; Dish.icns is rendered from it
packaging/                 Dish.entitlements, update-policy.json
scripts/                   one script per gate, called by CI and by ci-local.sh
```

## How to add a feature

1. **Name the state.** A request takes `AsyncState`; a lifecycle takes a
   reducer in `DishCore` with an exhaustive test.
2. **Write the pure core first**, red then green, in `DishCore` or as a free
   function in the engine. No IO.
3. **Own it in a `StateSource`** in the engine, or a coordinator method for a
   cross-cutting command. Feed world signals in; expose state out.
4. **Derive the UI shape in a `Composer`** when more than one upstream
   contributes; a side effect becomes a `Controller`.
5. **Project it in the store its page observes** (`UIState/`) as a `package`
   fact that the observer bridge keeps, plus the intent that hands it to a
   coordinator, and bind it in SwiftUI with every state rendered: loading,
   error, empty and content.
6. **Localize at the edge.** A new word is an `L10n` property with its
   catalog entry and five translations; the engine gets a case, not a
   sentence, and the view gets the property, not a literal.
7. **Wire it once in `AppContainer`**, the only composition root, and update
   [`../Tests/PARITY.md`](../Tests/PARITY.md) in the same change.

## Known limitations and not yet implemented

Each entry names the decided shape, so a change lands on it.

- **Dish reads the pad alongside the frontmost app, never instead of it.**
  Background monitoring lets input reach Dish while another app is in front,
  and that app still sees the pad too. Taking the pad for Dish alone is not
  possible through public API: an Apple frameworks engineer confirms an app
  cannot take a controller away from the OS's game controller support
  (Apple Developer Forums thread 775975), and seizing the HID device
  (`kIOHIDOptionsTypeSeizeDevice`) would blind GameController; the Direct
  reader opens its pads without seizing them for the same reason. macOS 15.4 broke background monitoring for every
  app; 15.5 fixed it.
- **A closed lid still sleeps the Mac.** `IOPMLib.h` says
  `kIOPMAssertionTypePreventSystemSleep` is deprecated and "not supported in
  any OS X releases"; the user-idle assertions keep-awake holds do not reach
  the lid, and Apple's clamshell mode needs external power and a display.
  Sleep releases every held input and closes every session cleanly (a
  satellite's with its `DELETE`, a Moonlight host's through the session's own
  stop with its pads kept); wake reopens them, scans again, and, when the lid
  closed on a stream, says so once.

- **Controller audio is unverified on a pad.** `Audio/` is the route:
  `PadAudioFunctionSource` reads the HAL's USB devices, `padAudioRoutes`
  matches them to pads by family, `ControllerAudioEngine` decodes the
  speaker and haptics lanes through the core's `AudioJitterWindow` and plays
  them on a HAL output unit at the device's own width, and `MicCapture`
  encodes the pad's microphone in 20 ms windows. Opus is AudioToolbox's
  codec, so there is no FEC, DTX or PLC control: a concealed window is
  silence. The engine is proven over fake ports and the fake satellite; no
  DualSense was attached where this shipped from.
- **The coordinators publish several properties each.** `WifiConnectionManager`
  and `ConnectionHub` should become single-state sources with composers over
  them; the hot-path tables stay as they are.
- **The crash log is local and the handler is process state.** `CrashHandler`
  holds its buffers in one process-wide `let`, because a C signal handler
  takes no context; the install step is its only writer. The report is
  redacted by `CrashReport` in the core and sent only by the user's browser.
- **Diagnostics shows the facts it holds.** The page reads what the engine
  already acts on; the input inspector (pushed from a controller's card)
  adds the live input, the stick drift and range tests and the bench, every
  feedback and audio item the pad's path carries and nothing it cannot
  (`benchItems` over the pad's capabilities), and the HID census lists the
  game devices GameController does not claim. The radios section the
  desktops show is not there yet.
- **A pad neither path can read is listed, not read.** The census shows it
  in Diagnostics, with "Help support this controller" to record what it
  sends for an issue. A pad GameController does not vend is read Direct when
  its descriptor decodes, with its layout marked guessed unless the model is
  in the verified table, and "Check the buttons" to correct it. The N64 profile table's names for the C
  buttons, Z, ZR and Capture are Apple's undocumented ones, so each row
  tries the plausible names and the attach logs (`DEVCAPS PROFILE`) what
  bound, what is missing and what no row claims.
- **The update check downloads nothing.** It reads the release manifest,
  says so once per version and opens the release page; installing stays
  manual, as on the other desktop clients.
- **Trigger effects play the API's shapes.** GameController exposes feedback,
  weapon, vibration and slope shapes; the firmware's galloping mode has none
  and resets the trigger, and the bow and machine modes play their nearest
  shape.

## Testing

- **The pure core is the contract.** Every reducer and codec has a test that
  pins the decision space with no mocks, in `Tests/DishCoreTests`; the
  cross-repo interop vectors are hex-exact with the sibling suites.
- **The kernel is tested as a kernel.** `Tests/DishKernelTests` pins each
  primitive; the probes and `RepositoryContract` under
  `Tests/Support/DishKernelProbes` are shared by every test target, and so is
  what needs XCTest itself, under `Tests/Support/DishTestSupport`: a test's
  own settings and the one wait.
- **The engine is tested against a real listener.** `FakeSatellite` is an
  in-process satellite with its own independently written crypto, asserted
  against the same vectors; the control-plane, data-plane and `Integration*`
  suites drive the real manager and client over loopback with bounded waits,
  never sleeps. `IntegrationLiveSatelliteE2ETests` runs against the real
  satellite binary through `scripts/e2e_local.sh`, locally and in CI's
  `e2e.yml` lane, which builds the satellite from its pinned release tag.
  `IntegrationMoonlightFakeHostTests` drives the Moonlight manager over the
  real sockets against `FakeMoonlightHost`, a loopback host that answers the
  probe and the five pairing phases as Sunshine and Wolf do, hands out its
  ports over RTSP, and opens every sealed control packet with the launch's
  key, so the suite reads what a host would have read.
- **The rules are tested.** `Tests/ArchitectureTests` reads the tree: import
  boundaries, the dependency graph, license headers, suppressions, mutable
  statics, the lint thresholds, the version mirrors, the view purity rules
  (`ViewPurityTests`) and the navigation's coverage (`NavigationCoverageTests`:
  every destination and page has its title, its page file, its mapper tests
  and its branch of the shell's switch).
- **The app layer is tested where it decides.** `Tests/DishTests` covers the
  AppKit signal mapping, the close-to-background rule (with a recording
  announcer in place of the notification centre), the mappers (Home's bindings and filtered inventories,
  Controllers' hardware cards, Edit Binding and its apply overlay, the dead
  zones, the capability table, the Diagnostics lines, the crash report) and the
  notification queue.
