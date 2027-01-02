# Changelog

All notable changes to the Dish macOS client are documented in this file. The
format is loosely based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project follows
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The version number has one source, the [`VERSION`](VERSION) file, which
`bundle.sh` writes into the app's `Info.plist`. `version-consistency.yml` fails
a pull request whose `VERSION` and `CHANGELOG.md` heading disagree, and
`release.yml` fails the tag build when the tag and `VERSION` disagree.

Cross-repo coordination: changes to the wire protocol or the pairing flow that
need matching updates in `satellite`, `dish-android`, `dish-windows` or
`dish-linux` are marked `[wire-coordinated]`. Releases tagged in lockstep across
the repos share a version number.

---

## [Unreleased]

### Added

- **Protocol 8 multi-stream, pure `DishCore` reducers, D-110 Video/Audio split, and `HotPathGuardTests` `[wire-coordinated]`.**
  Adds pure `DishCore` reducers (`ScreenSessionReducer`, `PlayOverlayStack`,
  `InputOwnershipReducer`, `StreamSettingsDomain`, `AudioChannelLayoutMath`,
  `AppLifecycleState`), Protocol 8 multi-stream REST alignment (direct HTTP 201
  media open, Guest `GET /api/screen` immunity, `GET /api/screen/displays`,
  `GET /api/screen/streams`, `DELETE ?stopApp=false`, explicit 409 conflict
  banner, `SCREEN_NOT_GRANTED`-only 403 revocation), sibling `Video stream`
  and `Audio stream` dark-cinema popovers with all four live audio routes and
  isolated Video/Audio Save & Reset, RFC 7845 Vorbis PCM16 remapping,
  `MPEG_7_1_C` Side-before-Rear + ITU-R BS.775 fold-down, persistent 3-bank
  Opus decode, zero-underrun C POD local mute, CoreAudio HAL buffer
  save/restore, `@MainActor`-only `CAMetalLayer` coordination (`PictureRenderControl`)
  with 203-nit PQ HDR cursor, HEVC SPS zero-reorder patching preserving HDR10
  VUI bits, `NAV-MAC-1..12` navigation/Escape refinements, and `HotPathGuardTests`.
- **Host pipeline status, 10-bit HDR10, and per-stage telemetry (D-95) `[wire-coordinated]`.**
  PC detail `Screen and sound` shows a read-only `Host pipeline` row
  summarizing the PC's active display strategy, dynamic range, and sound
  strategy (with a muted note when the PC uses software encoding). Adds
  10-bit HEVC Main10 (`P010`) VideoToolbox decode and HDR10 BT.2100 PQ
  Metal rendering with automatic SDR tone-mapping fallback, additive
  Protocol 6 `VIDEO` per-frame capture/encode timings and `0x04` HDR10
  flag parsing, optional `0x07` `CURSOR` decoding, and a lock-free
  14-field `ScreenTelemetrySnapshot`.
- **Protocol 6 screen, sound, and apps streaming `[wire-coordinated]`.**
  Pair with a Satellite 2.6 or later PC to launch apps, stream encrypted
  H.264/HEVC video with VideoToolbox and zero-copy Metal rendering, and
  play 5 ms Opus PC sound on your Mac over your local network.
- **Home Play cards and PC detail Screen and sound.** Home puts Play cards
  first for every PC that grants its screen, with live tiles while not
  connected or connecting, automatic binding of connected unbound
  controllers (with Undo when the card stays in view), per-app polite close
  confirmations, Cast TV target routing, and live resolution, frame rate,
  and latency figures.
- **Dedicated Play window, Play menu, and background PC sound.** Open a PC's
  screen in its own dark-chrome window (`1280 × 720` default, `480 × 270`
  minimum) with native macOS full screen, an auto-hiding floating Play pill,
  a top-level Title Case `Play` menu, display-sleep hold that lapses after
  ten minutes of a still picture, and background PC sound controls in the
  menu bar, Dock menu, and system Now Playing (`PC sound` / `Dish`).

### Changed

- **Home shows what is playing and what is available.** Check each
  binding's live features and rates, or see why it is paused. Open the
  card to edit it. Unbound controllers and available PCs follow your
  bindings. Add a binding stays in the Home toolbar as you scroll.
- **Scan progress stays above the PC list.** Connections and Setup keep
  the search in view as you browse. Controllers also keeps its status
  above the list while checking a binding.
- **Session controls can shrink to icons.** Use the chevron to switch
  between shortcuts and the full session summary.
- **Controllers shows what each controller supports.** Open a controller
  to adjust its input path, light bar or other features. Changes take
  effect immediately, even when you still have a binding draft open.
- **Connections brings each PC's details together.** Check the live
  connection, copy or edit the address, or choose Bind a controller to
  start a binding with this PC selected.

### Fixed

- **Moonlight ENet input reports leave directly on the calling thread.**
  `MoonlightControlSession` now serializes `EnetClient`, outbound AES-128-GCM
  sealing, and outbound control sequence state strictly under `TurnQueue` over
  a 128-byte-aligned `MoonlightOutboundRing` and preallocated `EnetClient`
  retransmit slab, flushing up to `maxPerCall` commands in a single coalesced
  UDP datagram per turn with 0 Dish-added heap allocations and zero hot-thread
  locks while keeping RX `poll()`, inbound decryption, and callbacks outside
  the turn. Cold and `.utility` senders (`Arrival`, atomic weight-2 `Replug`,
  battery, `IDR`/`RFI`/`FEC`) hand off deferred so low-QoS callers never hold
  the send turn, teardown hardens `stop()` against racing `VERIFY_CONNECT`
  with bounded `TERMINATION` ACK waiting and key/buffer wiping, and `DishBench`
  adds Moonlight `S9` (idle 1000 Hz) and `S10` (contended 2×1000 Hz + 100 Hz
  rumble) scenarios.
- **Controller input reports leave directly on the calling thread again.**
  `SatelliteSender` replaces unconditional hand-off to a background sender
  thread with a lock-free `TurnQueue` over a 128-byte-aligned unified-cell
  ring, removing the per-report thread wake-up from input latency while keeping
  contended producers wait-free and routing cold battery and heartbeat traffic
  through `sendDeferred` so lower-QoS threads never hold the send turn.
  Heartbeat ping timing and missed-ack counts are also stamped before the
  ping datagram leaves so fast loopback and LAN acknowledgements pair cleanly.
- **A Mac set up from another one is a device of its own.** Migration
  Assistant, a Time Machine restore and a cloned disk copied Dish's identity
  too, so a PC took both Macs for one: each connection closed the other's
  session, and the two could not be paired side by side. Dish now notices
  that it runs on another Mac and starts over there as a new device. Your
  PCs stay in the list, each to be paired once, and the Mac you copied from
  stays paired. An update changes nothing. A copy made before this
  version cannot be noticed: reset Dish by hand, once, on one of the two Macs
  (`PRIVACY.md`, "Reset everything").
- **A PC on your network is reached directly when your Mac uses a proxy.**
  With a web or SOCKS proxy set in macOS, Dish asked the proxy for PCs on
  your network too, which a proxy outside it cannot reach. With a proxy file
  that could not be fetched, as on a work Mac at home, a Moonlight PC could
  not be reached. The update and controller database checks still go through
  the proxy, and the update check no longer sends GitHub's cookies back or
  says which language your Mac uses.
- **A PC no longer reads `The PC forgot this device` when it did not.** Dish
  said so of every PC on your list it held no key for. Such a PC now stands
  under `Found on network`, with `Pair` while it is there and `Offline` while
  it is not. One that did turn this Mac away stays under `Paired` until you
  pair it again, and Dish no longer tries to reconnect to it by itself.
- Waiting for someone to approve this Mac at the PC ends after two minutes,
  and waking a PC after 35 seconds, also when the PC stops answering; either
  could take several minutes.
- After an update macOS no longer asks about Dish's Moonlight key when Dish
  starts. It asks when you connect to a Moonlight PC.
- Forgetting a PC also removes its pairing key when Dish was renamed since
  it paired.
- Dish no longer quits when a controller is pulled out just as its microphone
  is being opened.
- **The Round 4 clean-up.** Holding Esc in the Play window releases the mouse
  and the keyboard while a menu is open, too, and a new stream no longer
  starts with the sound route and channels of the one before it. A game
  without artwork shows two letters at most, leaves out a leading The, An or
  A, and no longer takes a hyphen or a colon for the start of a second word;
  an install smaller than 1 MB reads `512 kB`, as macOS writes it. An address
  with a number above 255, such as `192.168.1.300`, is refused before Dish
  tries it, and a Moonlight host that announces an oversized answer fails at
  once, not after five seconds. Saving a diagnostics file over an older one
  keeps the older one when the new one cannot be written, and reading this
  Mac's name no longer holds up the window on a slow network.
- Home keeps a paused binding card when a PC refuses a controller.
  Try again sends the same PC and controller type. A refusal leaves the
  last saved binding intact.
- The header no longer shows a Satellite PC as streaming when it has
  no controllers bound on this Mac, including after a refused binding.
- A delayed session renewal can no longer bring back a driver warning
  after a controller retry succeeds or hide a newer refusal.
- **An idle PC no longer looks like it needs a driver.** Diagnostics
  distinguishes an idle virtual controller bus from a failed driver.
  An explicit refusal or a bus that closes while controllers are active
  still triggers a warning.
- A late reply from a previous session can no longer replace a newly
  connected controller's status.
- A session refresh can confirm a pending binding. A delayed reply can
  no longer undo that confirmation.
- Unbinding a controller clears its previous PC in Edit Binding and
  dismisses any completed setup result for that controller.
- Explicitly disconnecting a PC no longer auto-reconnects when Dish returns
  to the foreground or wakes from sleep, until you connect again or restart
  Dish.

## [1.5.1] - 2026-12-01

The app behaves as 1.5.0 did; this release carries the newer crash reporter.

### Changed

- **The README's table of apps says where Dish for iOS is.** Its first
  release is an unsigned IPA on GitHub and is not on the App Store yet; the
  table said "Not yet released".
- **sentry-cocoa 9.36.0** (from 9.35.0), the crash reporter behind the Share
  crash reports switch. This release of it registers its Mach exception
  handler differently. With the uploader armed, a crash still writes Dish's
  own crash log and still ends the app with the real signal: checked for a
  memory fault and for an abort. `THIRD_PARTY.md` and the Licenses page name
  the new version.

## [1.5.0] - 2026-12-01

The app behaves as 1.4.0 did, apart from its Licenses page; this release
brings the build, the checks and the documents to the fleet's standard.

### Changed

- **The README is written for someone setting Dish up.** It starts with the
  download, the exact steps to open an app without a Developer ID on macOS
  15 and later and on 13 and 14, the four steps from Satellite to playing,
  what works with which controller and what is not yet confirmed on a real
  pad, the permissions macOS asks for, and the three things that can leave
  the Mac. The developer material it carried moved: the project layout to
  `docs/ARCHITECTURE.md` (corrected to seven modules and seven test
  targets), the rumble and light bar return paths to `docs/contract.md`,
  the code signing policy to `SECURITY.md`. `DocumentFactsTests` checks that
  every relative link in it resolves, that it names the version in
  `VERSION`, and that it carries the family's shared text word for word.
- **The release's bill of materials names what the app carries.** Syft does
  not look inside `dish-mac.zip`, so the product SBOM named nothing but the
  product itself. `scripts/write-sbom.sh`, called by `stage-zip.sh` on pull
  requests and tags alike, writes `dish-mac-components.spdx.json` from the
  tree the build used (sentry-cocoa from `Package.resolved`, the ENet commit
  the Swift port follows, the bundled controller database), and the shared
  `_release_harden.yml`, now the fleet's newer copy, folds it into the
  product SBOM and has Grype scan that SBOM. A test fails when the document
  misses a component `THIRD_PARTY.md` says reaches the user.
- **Shared security and release hardening.** `_security.yml`,
  `_release_harden.yml` and the three scripts they run are the fleet's
  byte-identical copies. Pull requests run the release's scan, SBOMs,
  checksums and signing as a dry run on the PR-built zip, and
  `scripts/ci-local.sh` runs the pin lint, the allowlist gate, OSV-Scanner 2.7.1
  (which now reads `Package.resolved`) and gitleaks with pinned binaries. cosign
  3.1.4 signs a release as one `<file>.sigstore.json` per file, and the signing
  identity becomes the shared workflow's, `_release_harden.yml@refs/tags/X.Y.Z`;
  `SECURITY.md` has the recipe for both forms, run against 1.4.0. The app
  checks no signature, so already-installed versions are not affected.
- **Tools and CI at one pin, one path.** SwiftFormat 0.64.7 and SwiftLint
  0.65.1 are pinned once, in `scripts/tools.sh`, which the local script and
  the workflow share; `ci-local.sh` runs the same scripts as `macos-ci.yml`
  (the bench's smoke run, coverage, the hardened-runtime signature and its
  launch included; `--with-lock-stats` adds the lock-statistics lane). Every
  workflow selects Xcode 26.6 by version, the end-to-end lane runs against
  Satellite 2.3.0, CodeQL blocks and uploads, and the release is created as a
  draft and published only after the measurements are on it.
- **Dependency review runs on every pull request**, now that the repository's
  dependency graph and Dependabot alerts are on, and `main` is protected:
  CONTRIBUTING names the checks a pull request needs. The provenance recipe in
  `SECURITY.md` drops cosign's deprecated `--new-bundle-format` flag, run
  against 1.4.0 with cosign 3.1.4.
- SwiftLint's `trailing_comma` and SwiftFormat's `redundantSelf` and
  `unusedArguments` rules are on. Two rules stay off as fleet style choices
  (`opening_brace`, `blankLinesAtStartOfScope`), each with its reason in the
  config.

### Fixed

- **The Licenses page names what the app links.** `THIRD_PARTY.md`, in the
  repository and in the app's Licenses page, names
  sentry-cocoa 9.35.0 and says the app links one package; `SECURITY.md` names
  protocol 4, the advisory signing gate and all six clients. A test now ties
  each of those facts to the code.
- `packaging/Dish.entitlements` held `--options` inside an XML comment, which
  is not valid XML: a Developer ID signature would have failed with "Failed to
  parse entitlements". The pull-request signing step found it.

---

## [1.4.0] - 2026-11-23

### Added

- **The controller database, bundled and kept current.** The fleet's one
  list of controllers (dish-website's `/controllers/v1/`, dbVersion 1, 272
  records) ships inside the app, byte for byte with its manifest, and is read
  by one decoder into immutable records and an index from `vid:pid` to
  record; a file of another schema is refused, a record that does not decode
  is left out alone, unknown fields are ignored. Ten seconds after launch and
  every six hours, Dish asks `dish.tinkernorth.com` for the manifest with
  `If-None-Match`; a newer version is downloaded, each file checked against
  the manifest's SHA-256 and size, parsed, and swapped into
  `~/Library/Application Support/Dish/controllers-v1/` whole. A failure at
  any step keeps the data in force. Settings has "Check for controller
  updates automatically" (on by default; off, nothing is sent) and "Check
  now", with the version in force and the last check's time and result.
- **The Mac's Direct table is checked against the data.** A test walks every
  row of the Direct model table and requires a record of the same identity
  whose family is the row's decoder (and, for a HID pad, whose button order
  is the row's), and the other way round for every family the table reads
  whole; the Joy-Cons, their charging grip and the PDP Afterglow are named
  as identities the Mac declines.
- **Served rows reach the Direct path.** Where the HID reader classifies a pad
  by its USB identity, it reads the table first and the active data after
  it, so a newer list can teach it a pad of a family it already decodes. A
  served row still waits for GameController's answer as today, and a record
  that needs a family or an operation this build lacks is inert: its name
  and issues show, nothing else applies. Both readers take the data in force
  as each pad attaches, so a row that arrives while the app runs applies at
  the pad's next attach: the HID reader's matching meets every device of the
  vendors it reads by identity, and the XUSB bus asks the reader as each USB
  device arrives. The XUSB reader takes the data's `auto` Xbox 360 rows, so
  the 43 such wired pads of dbVersion 1 beyond the Ultimate 2 (Logitech's
  F310, F510 and F710 in XInput mode, Mad Catz, PDP, Hori, PowerA, Razer and
  others) are read Direct from this release on; an opt-in Xbox 360 row is not
  applied, since the reader has no claim to wait for, and Microsoft's own Xbox
  360 Controller stays with macOS's XboxGamepad driver.
- **Diagnostics at every level.** A controller's Diagnostics card shows its
  record's id and name, the record's standing as its chip (Verified, Layout
  guessed, Flagged), the issues the data lists for this transport on this
  Mac, and for a Direct pad its hardware check (what IOKit showed at attach
  against the record's `expect`) and its last write (the report, the route,
  the time and IOKit's answer). Diagnostics shows the bundled version, the
  version in force and the last check.
- **The inspector tests every item the controller's path carries.** Beside
  rumble (weak, strong, both), the test tone, the microphone meter and the
  stick tests, the inspector tests trigger rumble (left, right, both, on an
  Xbox controller's impulse triggers), the light bar (red, green, then blue),
  the player LEDs (players one to four), the adaptive triggers (both held at
  full resistance for two seconds) and the DualSense's HD haptics (the test
  tone on its haptics lanes), with dish-android's strengths and times. An
  item shows only where the controller's path carries it; what the path
  cannot carry is absent, and `Tests/PARITY.md` says why. A test drives the
  controller from this Mac alone, bound to a host or not; the light bar, the
  player LEDs and the triggers go back to what the game set when it ends, and
  a value the game sends during the test is the one put back. The test tone
  is dish-android's: 660 Hz then 880 Hz, each with a 10 ms fade.
- **"Did it work?" after each inspector test.** Every test asks once it has
  ended, and the answer carries the time it ended; the answers, twenty a
  controller, are kept for the run and carried in the diagnostics file under
  the contract's names.
- **Diagnostics by email.** The report (below) writes
  `dish-diagnostics-dish-mac-<yyyyMMdd-HHmmss>.json` (`dish-diagnostics.v1`)
  and opens a message to `support@tinkernorth.com` in your own mail app, with
  your words and then the page's summary as its body; nothing is sent until
  you press Send. The summary in the mail names each host by the file's
  alias, "Host 1", "Host 2", and carries no host's address, port or name,
  while the page keeps showing the real names. When no mail app takes the
  message, it goes to the clipboard, the file is saved where you pick, and
  the page says where the file is and that both go to support.
  "Save diagnostics" saves the file alone where you pick. A served manifest
  that names any path but the database and a language's strings, or a file
  over 4 MB, is refused before anything is requested, and the cache writes
  nothing else, so a manifest cannot place a file outside it. The file holds the app, the Mac's model and
  macOS, the data's standing, each controller's record, path, hardware,
  hardware check, last write and answers, the last support capture on the
  controller it was taken of, the hosts as "Host 1", "Host 2" and the flight
  recorder with every host named by its alias; never a pairing key,
  fingerprint, address, Wi-Fi name or host name.

- **Report a problem and Ask a question.** Two buttons on Diagnostics open
  one page: what it is about (not
  recognised, no rumble or feedback, connection or latency, controller
  audio, something else, a question), "What happened, and what did you
  expect?", the controller it concerns (the first attached pad is
  suggested; its Help-support capture rides along as `capture`), what the
  file will hold, "Preview file" with the JSON itself, what it never holds,
  and "Continue in Mail". The person's words go first in the mail and into
  the file as `report`; the subject is `Dish support: <category> · Dish for
  macOS <version> on <model>`, the prefix English in every language so the
  mailbox can filter on it. Every word is in all six languages.
- **Each host from both ends.** Opening the report asks every live
  satellite whose probe names 2.3.0 or later for its own view of the
  connection (`GET /api/connections/{id}/diagnostics`, the session's proof,
  two seconds), and embeds it under `hosts[i].snapshot`. An older satellite
  is not asked and gets the `satellite-capabilities` stand-in from what its
  probe and catalog said, with `snapshotError` `olderSatellite`;
  `unknownConnection`, `unauthorized`, `badReply`, `timeout` and `offline`
  carry the stand-in too, and a refusal never touches the pairing. Every
  string and key of a host's document names hosts by their aliases. A
  Moonlight host carries `moonlight-serverinfo`: its app version, never its
  name. Beside it, `hosts[i].session` is the Mac's own
  view: each slot as asked and as the satellite answered (type, backend,
  result, touchpad mode), the last heartbeat ack, the round trip, and every
  message kind counted each way.
- **Every controller path, input and output.** Each controller in the file
  carries `input` (frames, rate, the last report published), `output` lane
  by lane (count, newest value and time, rumble's target and the last
  Direct write, the speaker and haptics voices from the audio plan), and
  `bluetooth` (HID, never an address); a lane the Mac cannot count is null.
- **The Mac's conditions.** A report's file carries the battery and
  whether it charges, the thermal state, Low Power Mode, and the Wi-Fi
  band, signal and rate through CoreWLAN, never the network's name.
- **The Bluetooth link and the USB host, measured.** A Bluetooth pad's
  `bluetooth.transportLayer` is the link IOKit's transport word names
  (`Bluetooth` is `classic`, `BluetoothLowEnergy` and the spaced form hidapi
  meets are `le`, any other word null), kept in the census's transport value;
  a GameController pad takes the transport of the HID devices matched to it
  by name, and none when twins on different links share the name. A report's
  `device.usbHost` is true when IOKit lists a service of class
  `AppleUSBHostController`, false when it lists none, null with no answer.
- **A controller's hardware, as IOKit gives it.** Each controller's
  `hardware` carries `bcdDevice` (`kIOHIDVersionNumberKey`), its USB
  device's interfaces from the IORegistry's `IOUSBHostInterface` entries,
  and its endpoints: an XUSB pad's pipes, a HID pad's interrupt IN and OUT
  from its configuration descriptor. The controller carries `rateHz` and its
  USB audio function's channels and refusal. `firmware`, `probe` and
  `descriptorSha256` are null: the fleet's hash covers the device descriptor
  as the bus delivered it, the Mac can only rebuild that one from the
  registry's fields, and a rebuild not yet proven byte for byte against the
  bus could read as other firmware; the reasons are in `Tests/PARITY.md`.
  Nothing opens the pad to read them.
- **The support capture rides the file as `usb-descriptors-v1`.** The pad's
  last Help-support capture carries `configuration` (its USB configuration
  descriptors as hex, from IOUSBLib), `device` as null for the same reason
  as the hash, `strings` (the manufacturer and product as text, never the
  serial number), `guided` (the guided capture's text, each step's
  reports), its HID report descriptor with `source` `os` (IOKit's copy) and
  its interface number, and `restReports`: its first twenty reports,
  repeats included, with when each arrived, taken
  as the person moves on from "At rest".

### Changed

- **The privacy policy** gains "Controller database updates" and
  "Diagnostics by email", with the report, a host's own view of the
  connection and the Mac's conditions, effective 2026-11-22.
- **Hot path: what the diagnostics record.** Each satellite datagram sent
  and each one opened bumps one relaxed counter of its kind (`WireTally`).
  Each feedback command a host sends is posted to its pad as before, and the
  post now also records it in the pad's `FeedbackTally` on the receive
  thread: a clock read and three relaxed atomic operations (the newest value,
  its time and the count), no lock and no allocation. Each Direct write
  records its verdict (`DirectWrites`): one small allocation, a mailbox
  exchange and a clock read, on the XUSB output queue, on the Steam output
  queue, and on the HID reader thread once per start step. Nothing on these
  paths reads what they record.
- **The feedback queue keeps the game's light bar, player and trigger
  effect.** Each drain on the pad's feedback queue stores the game's newest
  value of its surface in a value the queue alone owns, and holds it back
  while an inspector test holds that surface; the drain takes no lock and
  allocates nothing for it. The inspector's own writes go straight to the pad, so the diagnostics file's
  output lanes count only what the hosts sent, a rumble test included.
- **The privacy policy** names the inspector's microphone test: it opens a
  controller's own microphone for up to eight seconds when you start it, to
  show a level meter, and what it hears is not recorded, kept or sent. The
  test is older than this release; the policy had not named it.
- **The microphone prompt names both uses.** With no satellite and the mic
  switch off, the inspector's microphone test can be what first opens a
  controller's microphone, so macOS's prompt can come from it; the prompt
  now says Dish sends the microphone to the satellite only while the
  controller's mic switch is on, and that the inspector's test shows its
  level on this Mac and sends nothing.
- **The controller database check sends less and cannot hang.** Its
  requests name one language for every Mac instead of yours, and a transfer
  that has not finished in a minute ends as offline, so a server that
  trickles bytes no longer holds "Check now" and the six-hour check off.
- **A newer controller list keeps a record whose issue names an OS version
  as text.** An issue's `os` may give a platform's version as a number or as
  a version string; "26.1" now matches macOS 26, where before the whole
  record was left out. A version that reads as no number matches no macOS.

### Fixed

- **A controller's microphone reaches the host it was moved to.** The
  microphone's frames went to the host its input had opened for, so a pad
  moved straight from one satellite to another, or bound to a host while the
  inspector's microphone test listened, sent its host nothing until its
  microphone closed. A move now opens the microphone again for the new host.

## [1.3.1] - 2026-11-19

### Fixed

- **A controller's microphone, speaker and haptics are promised to the
  satellite only when the Mac will carry them.** The descriptor claimed each
  audio lane from the pad's audio function and the controller's switches
  alone, while the voices and the microphone opened only once the satellite's
  probe had also said it carries that direction, and never for an output or a
  microphone the system refused to open. The satellite trusts the claim: for
  the haptics lane it sends the game's haptics as audio instead of turning
  them into rumble, so in that gap a game's haptics went silent. The claim now
  reads the same rule as the voices, `audioPlan`: the function, the switch,
  the probe's word on the direction, and an endpoint the system opened. A
  refused endpoint takes its caps off the descriptor until the pad's device
  changes, and the satellite turns the haptics into rumble meanwhile. A
  session's end withdraws the probe's word from every descriptor, so the next
  session's opening request promises no audio until its own probe answers. The
  probe is read when a session opens, so a direction switched on reaches a
  connected Mac at its next session, as it did for the voices before.

## [1.3.0] - 2026-11-15

### Added

- **A Steam Controller paired to the Mac over Bluetooth can be read
  directly.** Both Steam Controllers, the 2015 one and the 2026 one, now get
  a card on the Controllers page when they are paired over Bluetooth, as
  they already did on a cable and through their receivers. Use Direct turns
  their keyboard and mouse off and makes them a controller, with their
  trackpads, motion and extra buttons, and the 2026 one's rumble; macOS asks
  for Input Monitoring first, because over Bluetooth the controller is also
  a keyboard. Dish remembers the choice apart from the cable's. Over
  Bluetooth the 2015 controller has no rumble and sends no battery level, so
  the Mac's level is sent for it, as on its cable. Not yet tried on a real
  controller over Bluetooth.
- **An Xbox Elite controller's back paddles reach the host.** On a Satellite
  that speaks protocol 4, the four paddles of an Xbox Elite Wireless
  Controller Series 2 read through macOS now travel as extra buttons, under
  the names SDL gives them: P1 and P2 are the right hand's upper and lower
  paddles, P3 and P4 the left hand's. macOS addresses the paddles only while
  the controller is on its default profile; on any other profile they press
  the buttons they are mapped to. An Xbox controller without paddles sends
  what it sent before, and a DualSense Edge's back buttons still stay as they
  were. Not yet tried with a real Elite.
- **The controller inspector shows a controller's extra buttons.** Its live
  input now names a back paddle, the Misc 1 button (a Switch Pro
  Controller's Capture, the 2026 Steam Controller's "..."), a trackpad or
  trigger click and a stick or grip touch as you press them, after the usual
  buttons. With a Steam Controller's trackpads set to Mouse, its right click
  and a turn of its scroll wheel show under the touchpad. Before, the
  inspector showed only the buttons an Xbox controller has.
- **The 8BitDo Ultimate 2 Wireless works with its switch on X-input.** In
  that mode the controller speaks the Xbox 360 protocol, which macOS has no
  driver for, so a Mac never saw it and only D-input worked. Dish now reads
  it directly over USB: its buttons, sticks and triggers reach the host, and
  the host's rumble reaches its motors and stops when the game's does, and
  when Dish quits. It has no motion sensors or extra buttons to send. If
  another app or a driver already holds the controller, Dish leaves it
  alone. Not yet tried on the controller itself.
- **A Steam Controller's trackpads are yours to route.** A Steam Controller
  Dish reads directly now has a Trackpads pick on Configure binding, and its
  chip on Home: Right stick (the 2015 pad's default, its right trackpad as
  the right stick and its click as the stick's, as before), Pad (the two
  trackpads side by side on the emulated controller's touchpad, each click
  the touchpad's click), Mouse (the right trackpad moves the host's mouse
  and clicks its left button, a click on the left trackpad is the right
  button and a swipe along it turns the wheel) and Off (the clicks reach
  the host as extra buttons alone). The 2026 pad has a real right stick, so
  it starts on Pad when the emulated controller has a touchpad and on Off
  otherwise; the mouse is only ever chosen, and a pick the host or the
  emulated controller cannot carry shows as Off rather than as something
  else. A trackpad or a click lands in one place on the wire, never two.
  Not yet tried on a Steam Controller.
- **The DualSense Edge is a controller type: the DualSense with four back
  buttons.** A Satellite that speaks protocol 4 offers it in the Emulate
  picker, last in the list; it is never picked for you, a DualSense is still
  emulated as a DualSense. Choose it and the four back buttons a Steam
  Controller sends reach the game as the Edge's back and Fn buttons. "What
  carries" gains an Extra buttons row that says whether the pad sends them
  and the chosen type renders them, and when the type does not, points at
  the DualSense Edge. Not yet tried against a host that offers the type.
- **The Steam Controllers' extra buttons and the Switch Pro's Capture button
  reach the host.** On a Satellite that speaks protocol 4, a controller Dish
  reads directly now sends the buttons an Xbox pad does not have: the 2015
  Steam Controller's two grips, its full trigger pulls and a click on its
  left trackpad while a finger rests on it (an empty-pad click stays the
  stick's click); the 2026 Steam Controller's "..." button, its four back
  paddles, both trackpad clicks, both trigger clicks and the touches on its
  sticks and grips; and the Switch Pro Controller's Capture button. What the
  host makes of them depends on the controller it emulates: today a Switch
  Pro renders Capture, and a type with back buttons follows. A DualSense Edge
  read through macOS shows Dish no paddles, so its back buttons stay as they
  were. None of this has been tried on a pad yet.
- **Room on the wire for a controller's extra buttons.** `[wire-coordinated]`
  Protocol 4. Dish now speaks Satellite protocol 4: on a session that settled
  on it, every controller report carries a second word for the buttons an
  Xbox pad does not have (back paddles, the Steam Controller's "..." button,
  trackpad and trigger clicks, the capacitive touches), and a controller that
  sources them says so in its capabilities, shown as "Extra buttons" on
  Diagnostics. This update adds the word and the claim; the controllers that
  fill it follow. An older Satellite keeps working at protocol 3 and sees
  exactly what it saw before.
- **Steam Controllers can be read directly, when you ask.** Both of Valve's
  Steam Controllers, the 2015 pad (wired or on its wireless receiver) and the
  2026 one (wired or on its Puck or receiver), are offered on Controllers
  rather than read at once, because reading one turns its keyboard and mouse
  off. Use Direct reads it, remembers the choice for the model and keeps its
  keyboard and mouse quiet while Dish reads it; Stop reading directly, or
  quitting Dish, gives them back. Its sticks, triggers, buttons and motion
  reach the host, the 2026 pad's battery competes with the Mac's, and the
  host's rumble drives the 2026 pad's motors (the 2015 pad has none). A
  receiver shows a pad for each controller connected to it. The 2026 pad
  also acts as a keyboard, so macOS asks for Input Monitoring first, and a
  refusal shows on its card with a way to System Settings. Neither
  controller has been tried with Dish yet.

### Changed

- **A pad sends the lower of its battery and the Mac's.** When two batteries
  compete, the host now hears the lower one, as on the other Dish clients: a
  pad that reports its own charge, wireless or on a cable, is compared with
  the Mac, an unknown level counts as the higher, a tie goes to the pad, and
  the charging state travels with the reading that wins. A pad that reports
  no charge of its own sends the Mac's, a pad read directly included, which
  before sent no battery at all. The controller's card still shows the pad's
  own reading, and the Mac's battery is still read away from the main thread.
- **A 2026 Steam Controller's battery byte above 100 reads as unknown.** The
  pad's battery report carries a percent, and a value past 100 used to show,
  and be sent, as a full battery. It now counts as an unknown level, as the
  other Dish clients count it: the host hears the Mac's battery in its place
  and the controller's card says the level is unknown.

### Fixed

- **Dish keeps the same Moonlight certificate from one launch to the next.**
  It filed its certificate under a label of its own and looked it up by that
  label, but the keychain files a certificate under the name it was issued
  to, so the lookup never found it and every launch made a new certificate
  around the same key, dated that launch. A host paired on one launch was
  shown a different certificate on the next. Dish now finds the certificate
  by the key it belongs to, the certificate its first launch stored. A host
  you paired on a later launch was given one of the later certificates, so
  if it no longer recognises Dish after this update, pair it once more;
  from then on it stays paired. This also settles the identity test that
  failed whenever its two loads fell in different seconds.
- **The privacy policy says when the Mac's battery is sent.** Since a pad
  sends the lower of its battery and the Mac's, the Mac's internal battery
  level and charging state, read from IOKit's power sources, reach the
  satellite or Moonlight host a controller is bound to whenever they are the
  lower, not only for a pad that reports no battery, as the policy said. It
  now says what is read, from where and when it is sent.
- **The privacy policy names Input Monitoring.** A controller that is also a
  keyboard or a mouse, as a Steam Controller read directly is, can only be
  read once macOS grants Dish Input Monitoring, yet the policy said Dish
  asked for no permission beyond those it listed. It now lists Input
  Monitoring and what Dish reads with it, says a model's Direct pick can be
  kept by its Bluetooth id, and says how Dish finds its Moonlight
  certificate in the keychain. Its effective date moves to 2026-11-15.
- **The 2026 Steam Controller's rumble and lizard-mode tests no longer race
  the clock.** The output that re-sends the pad's rumble every 40 ms and
  turns its keyboard and mouse off again every 3 s took its ticks from
  dispatch timers, and the tests slept and polled around them, so a busy
  build machine could run one tick late and fail the suite for a pad that
  was behaving. The ticks now come through a seam the tests drive by hand,
  the tests assert the exact reports written, and the pad is sent the same
  reports at the same cadence as before, with one refinement: a new rumble
  command restarts the 40 ms count from itself, as SDL counts it, instead of
  from the last tick.
- **The pad record's torn-read test no longer depends on who runs first.**
  The test that checks the window never reads a pad's record half written
  let the pad's thread write a fixed number of reports while the window
  read alongside, and on a busy build machine the writer finished before
  the window got one read in, so the test checked nothing and failed. The
  window now decides how long the run is: the pad's thread writes until the
  window has read the record twenty thousand times beside it.
- **The audio output test no longer depends on the Mac's default output.**
  It used to play silence into whatever the Mac's sound output was set to,
  and a DisplayPort monitor's speakers can refuse to start for minutes after
  the display wakes, which failed the test on a developer's Mac though Dish
  never plays a pad's audio to a monitor. It now plays into a USB output,
  the kind every pad's audio is, or into the Mac's own or a virtual one.
- **The launch check leaves the developer's own Dish alone.** It launched the
  app under a throwaway preferences home, but on macOS 27 the preferences
  daemon honours that home for reads alone, so the launch's first-run writes,
  a fresh device identity among them, could land in the developer's real
  preferences. The check now keeps the app off the daemon, so it reads and
  writes nothing but its own.
- **A Switch Pro Controller on a cable reaches Dish.** Plugged into a Mac,
  the Pro stays silent until something starts it, and Dish's start left it
  silent: Dish sent it the handshake, the timeout disable and full report
  mode every few seconds, and the pad never answered with its input. Dish
  now switches the pad's link to 3 Mbit and repeats the handshake before the
  timeout disable, as Linux and SDL do, and the Pro streams within about
  two seconds of Dish opening it. The N64 and SNES Online pads get the same
  start.
- **A Switch Pro Controller's motion reaches the host over a cable.** Dish
  started the pad but never switched its motion sensors on, so every motion
  reading it sent for the Pro was zero. Dish now sends the switch-on Linux
  and SDL send once the pad streams, and at rest the pad's accelerometer
  reads gravity. Which way each axis points is not yet checked on a pad.
- **The 2026 Steam Controller's motion reaches the host once per sensor
  sample.** A state report can carry the sensor sample the report before it
  carried, and Dish sent the host a motion sample for every state report
  whose sensor words were not all zero, so one sample could arrive several
  times. A sample now goes out once, when the report's sensor tick is new,
  as SDL and the other Dish clients send it, and a pad at rest whose sample
  reads all zeros on a new tick is sent as the stillness it is rather than
  dropped.
- **Dish's window keeps working while macOS asks about the keychain.** Each
  release is signed on its own, so the first time a new version reads a
  satellite's pairing key, macOS asks whether Dish may use it. Dish asked
  on the thread that draws its window, so the window froze until the
  question was answered, at launch and again whenever the key was read.
  The key is now read in the background, and the window keeps drawing
  while macOS waits for the answer. The key stays in the login keychain,
  as before.

## [1.2.1] - 2026-11-11

### Fixed

- **Dish opens on your Mac.** Every download from 1.0.2 to 1.2.0 quit the
  moment it started, on every Mac and whatever the security settings: the app
  looked for its text in a folder that only exists on the machine that built
  it. It now reads it from inside `Dish.app`, and every build, the released
  one included, is launched once with no build files around it before it can
  be published.

## [1.2.0] - 2026-11-02

### Changed

- **The frame path and the receive path take no lock.** Every report from a
  GameController pad or a Direct pad now reaches `sendto` without a lock, a
  main-actor hop or a heap allocation of Dish's own: each pad has a feed whose
  route, dead zones and record cross threads in atomic words and mailboxes,
  each controller's handlers run on a queue of their own, a report that repeats
  the last one is not sent again, and the satellite client seals in a stack
  buffer under a send gate that keeps the session's datagrams in counter order,
  for the main actor's battery reports too. The receive loop reads into one
  buffer, opens each datagram where it lies and runs at the input queue's
  quality, and the satellite's rumble, light bar, trigger effects and player
  lights reach the pad in one hop to a feedback queue that owns the actuators
  and reuses a motor's player while the level repeats. `LockLawTests` holds
  the Input, HidReader and Receive threads to no lock at all, and the release
  measurements now fail on one. The before and after numbers are in
  `tools/bench/README.md`.
- **A Moonlight session's crypto runs outside its lock.** The control
  session sealed every packet it sent and opened every packet the host sent
  under the one lock its ENet client needs, so a pad's report could wait
  for the host's rumble to be decrypted, the keepalive to be sealed or
  another pad's seal. Each packet now claims its control sequence from an
  atomic counter and is sealed before the lock, the host's packets are
  opened after it, and the lock holds only the ENet bookkeeping. The bench
  measures the Moonlight path as scenario S7 against a loopback host and
  `LockLawTests` pins the locks it takes; the before and after numbers are
  in `tools/bench/README.md`.

## [1.1.0] - 2026-10-27

### Added

- **Nintendo and unrecognised pads are read directly from their HID
  reports.** The Switch Online N64 pad, which macOS lists but passes no input
  for, the Switch Pro and the SNES Online pad are read by Dish's own HID
  reader, on a thread of its own and alongside macOS (the device is never
  seized; the one thing sent to a Switch pad is the start sequence that
  makes it stream, as on Android). A gamepad GameController does not
  support is read the same way when its report descriptor decodes, its
  layout marked guessed unless the model is a verified one. Each pad's path
  (Standard or Direct) lives in one machine per pad, is proven by a real
  input change, and has a five-second "Not responding?" check behind it;
  GameController's own controller for a Nintendo pad gets no input slot, so
  no pad is read twice, and carries the pad's rumble and player lights when
  the pairing is unambiguous. A Switch Pro GameController shows can be sent
  back to Standard, remembered per model under `usb_path_choices`.
  Diagnostics names each pad's path, its reason and a Direct pad's report
  rate, and the flight recorder logs every path decision, check verdict and
  disconnect burst.
- **A Nintendo pad Dish's reader misses still works.** A Switch Pro, N64 or
  SNES pad macOS lists but Dish's own reader never opened (a Bluetooth pad
  that did not match, say) is read through macOS once a 2 s settle window
  passes with no Direct reader of its model, "Dish couldn't read it
  directly, so macOS reads it", and stays that way for the connection: a
  reader that turns up later moves nothing, so the pad never flaps between
  paths or is read twice, until it reconnects or you pick Use Direct.
- **A pad says how Dish reads it.** Each Controllers card, the pad's node on
  Home and its Diagnostics card show "Standard" or "Direct" with one reason
  line, and "Press any button on this controller" until a real input proves
  the path. Where both paths work (a Switch Pro macOS shows), the card has
  the desktops' Input path control; the N64 pad, which only Direct reads, is
  never offered Standard.
- **A pad that seems silent can be checked.** "Not responding?" on the card
  and in the inspector asks for a press of A and counts down five seconds
  while it watches both paths, then says what it found and offers its one
  way on: Use Direct, Help support this controller, or "Check the cable or
  the Bluetooth connection, then try again".
- **Identical pads can be told apart.** Each card and Home node names its
  pad's player ("Player 1", by connection order), and a card's outline
  lights while its pad reports input, read four times a second from the
  processor's tally.
- **A pad that keeps disconnecting says so.** Three drops of one pad within
  a minute raise one warning toast per burst, and its Diagnostics card says
  "Keeps disconnecting".
- **An unrecognised pad's buttons can be checked.** A generic pad Dish
  reads whose model is not a verified one wears the desktops' "Layout
  guessed" chip on its card and in Diagnostics. The chip, or the card's
  menu, opens "Check the buttons": it asks for one control at a time ("Press
  the button you want as A", through the d-pad and both triggers, then each
  stick pushed up for its direction), and the next press becomes that
  control, with Skip and Reset to defaults. Each answer is stored per model
  under `joystick_remaps`, in the desktops' shape, and applies from the
  pad's next report.
- **A pad Dish can't read can be reported.** "Help support this controller",
  on a Direct pad's card menu, as the check's finding when nothing Dish can
  decode arrived, and on each Diagnostics "Other input devices" card, walks
  fourteen short steps ("Press A", "Pull the left trigger", "Move the left
  stick up", each one skippable) while it records what the pad sends,
  opened alongside macOS and never seized. It ends with a plain-text report
  (the pad's USB ID, name, maker, connection, its HID report descriptor and
  the reports of each step), a Copy button and "Open a GitHub issue", which
  opens dish-mac's new-issue page with the title filled in for you to paste
  the report into. Nothing is sent unless you paste it.

## [1.0.2] - 2026-10-26

The first published build. 1.0.0 and 1.0.1 were tagged the same day and never
published: the release workflow was refused before it started, then stopped
at its provenance step. The two fixes below are the only difference from
1.0.0.

### Fixed

- **The release workflow starts.** Its security gates, hardening and publish
  jobs are granted the permissions the shared workflow asks for (the first
  tag was refused before it ran), and a dispatch run names the zip after the
  tag it releases, not the branch it ran from.
- **The release's provenance is generated.** The SLSA generator is pinned by
  commit, as every action in the workflows is, and a commit pin only works
  when the generator is built from that source (`compile-generator: true`, as
  the other clients have it); without it the generator refused the ref and
  the release stopped before it was published.

## [1.0.1] - 2026-10-26

Tagged, never published: its release stopped at the provenance step. 1.0.2
carries it.

## [1.0.0] - 2026-10-26

Tagged, never published: its release workflow was refused before it started.
1.0.2 carries it.

### Added

- **A satellite carries up to four controllers.** Bind a second, third and
  fourth pad to the same satellite, as on the desktops: each holds its own
  controller slot on the satellite for as long as it stays bound (the lowest
  one free when it was bound), with its own type, its own switches and its
  own rumble, light bar, trigger effects, player LEDs, speaker, haptics and
  microphone. Home says which one a pad holds ("slot 2 of 4"), the
  satellite's card lists every pad it carries, and Diagnostics shows each
  pad's slot. A fifth pad is not offered.
- **Bindings survive a restart.** Each controller's binding to a satellite
  (with the type picked for it) is kept, and so is each binding to a
  Moonlight host, which was written before but never read back. When Dish
  starts, a remembered binding is made again as soon as its controller is
  plugged in and its satellite or host is known, whichever comes last, and
  a controller that is unplugged and plugged back in is bound again the
  same way. Unbinding or forgetting the host ends it.
- **Pairing asks the satellite's operator first; the PIN stays typeable.**
  Pairing opens the satellite's row into a pairing card instead of a PIN
  sheet. The card shows a four-digit code and files it with the satellite at
  once, and the satellite's operator approves it there; the card says
  "Waiting for approval on the satellite…" for about two minutes, then
  "Approved — connecting…", "The operator declined the pairing." or "No
  approval — the code expired.", and after a decline or an expiry offers a
  new code. The satellite's own rotating four-digit PIN can be typed into
  four cells on the same card at the same time (a pasted PIN lands whole),
  and whichever lands first opens the session and stops the other. A refused
  PIN is explained on the card, and from the third refusal on it adds that
  the code changes when the satellite's screen is refreshed. A row that
  needs pairing gets a Pair button; Cancel, or leaving the Connections page,
  stops the request.
- **Moonlight hosts get their own page.** A "Moonlight hosts ›" row on
  Connections opens it. Each host says its trust in words (Paired,
  Remembered, Not paired), how many controllers it carries, its tier, the
  app its session starts and the way out of where its session stands, with
  Forget behind ⋯. A host mDNS misses is added in an inline "Add a host by
  address" form, and the PIN a host asks for shows as a card inside that
  host's row ("Type 0451 into the Moonlight or Sunshine page on PC.", with
  Cancel and New code) instead of a sheet.
- **Forgetting asks first.** Forget on a satellite or a Moonlight host asks
  "Forget Den?", says the pairing key goes (a Moonlight host also keeps its
  own record of this device until it is removed there), and names every
  binding it drops, the remembered ones of controllers that are unplugged
  included.
- **Home draws the signal path.** A boxed row per controller: the pad, a
  wire captioned with the measured report rate and the link's latency
  (dashed and idle until the link is live, crawling while it comes up), and
  the host with its address, its link chip and the slot the pad holds
  there; under it the binding as chips, the emulated type first and the
  controller's own switches clickable in place, and an Edit button into
  Configure binding. A pad with nowhere to go is a ghost "Bind…" card, "Set
  up a controller" opens the first such pad, and the events, sends and total
  sent per second are pinned under the page, as on the desktops.
- **Controllers get their cards.** A card per pad: its dot and name, its
  family and measured rate (GameController keeps the transport to itself),
  "Bound · host ›" or "not bound · Bind…", the Gyro, Touchpad, Lightbar and
  battery chips, the microphone's live or muted button, the motion rate and
  "Dead zones…".
- **A binding is configured on its own page.** Configure binding holds every
  answer as a draft (the destination among the paired satellites and
  Moonlight hosts, the motion, rumble, touchpad, microphone and speaker
  switches, the type it is emulated as, and "What carries" for that choice)
  until one Apply writes them together. "Applying binding…" shows its steps
  over the page ("Binding", "Applying on the host", then done or why not),
  may be cancelled while the host's link is still coming up, and gives the
  host eight seconds to answer, as the desktops do. Leaving with changes
  unapplied asks "Leave without applying?" first; Unbind is on the same bar.
- **Dead zones are per pad.** "Dead zones & motion" sets a pad's stick and
  trigger dead zones on sliders with live readouts, applied to the pad at
  once and kept under the desktops' key, with "Reset to defaults" and the
  pad's own motion switch. The 10 % stick and 5 % trigger floors stay the
  defaults.
- **A welcome on the first run.** The desktops' four pages cover the window
  until they are left: what Dish is, how it reaches the host, Satellite to
  install there (with its download page) and the walk Finish opens. Back,
  Skip, Next and Finish, step dots, and Esc as Skip; Skip and Finish are
  both remembered, so it shows once.
- **Set up Dish walks a binding through from scratch.** The desktops' wizard
  as a page on Home: Input, Destination, Type, Session (for a Moonlight host
  only), Feel and Review, in three stages with their pips, "Nothing is
  changed until the last step", and one Bind on Review through the same
  apply Configure binding uses. Destination lists the paired hosts and the
  satellites a sweep heard, with Pair… opening the pairing card in the row.
  Leaving past the first page asks "Leave setup?"; a host that drops or a
  pad that is unplugged stops the walk with Start over and Exit. It opens
  from the rail's Set up action, Settings ▸ Setup & help, Home's empty state
  and "Set up a controller", and a pad's ghost "Bind…", which answers the
  first page with that pad.
- **Help & FAQ is a page.** Settings ▸ Setup & help ▸ Help & FAQ opens the
  desktops' questions under Concepts, Best performance, Troubleshooting and
  About Dish, folded until opened, with "Walk me through setup", the privacy
  policy and the source.
- **macOS's Local Network prompt is explained before it appears.** Until the
  first scan ever, Connections and the walk's Destination step say "macOS
  will ask to let Dish find satellites on your network" with "Show me the
  prompt", which runs the scan that raises it. A refused network's empty
  state and toast carry "Open System Settings" (Privacy & Security › Local
  Network).
- **Every GameController pad is adopted, the N64 included.** A pad the
  framework vends without the extended profile is read through its physical
  input profile: Apple's documented element names for a generic pad, and for
  the Nintendo Switch Online N64 pad Android's table (A, B, L, R, Start; Z
  and ZR pull the triggers fully, Home is Guide, Capture is Back, the C
  buttons drive the right stick, the control stick is the left). Nintendo's
  pads are their own family, emulated as the Switch Pro by default.
- **Guide reaches the host.** A pad's Home button presses the XUSB Guide
  button on a satellite and on a Moonlight host. XUSB has no Share button
  and no paddles, so those stay unmapped, as on the other clients.
- **Input keeps flowing while Dish is in the background.** A pad keeps
  driving the host while another app is in front, and Dish no longer
  releases every button when it stops being the active app. Diagnostics
  shows "Background input: On" on each controller. Dish reads the pad
  alongside the frontmost app; taking it away from that app is not possible
  through public API. macOS 15.4 broke background input for every app;
  macOS 15.5 fixed it.
- **Diagnostics lists the input devices macOS leaves out.** "Other input
  devices" shows a card per game device on the Mac that GameController does
  not claim, with its hardware ID and connection, and a controller's card
  shows its USB ID when it can be found.
- **A closed lid is said, once.** When the lid closed on a stream and put
  the Mac to sleep, the wake shows "Streaming paused while the lid was
  closed", and Settings ▸ Power says that closing the lid still sleeps the
  Mac unless a display and power are connected: macOS has no API that keeps
  a lidded Mac awake.

- **Moonlight hosts.** Sunshine, Apollo and Wolf as hosts beside the
  satellites, as the other three clients have them: found over mDNS
  (`_nvstream._tcp`) or added by address under their own header on the
  Connections sheet; paired with the PIN the dish mints and the user types
  into the host's page (five phases, mutual TLS after, the host's
  certificate pinned, a host that already trusts this device recorded
  without a PIN, a cancel or a forget mid-flight writing nothing); and one
  session per host owned by the bindings: the first controller bound opens
  it (the probe, `/launch` or `/resume`, the RTSP handshake, the media
  pings, the ENet control stream), later ones announce their own pad, up to
  four, and the last leaving closes an app the host started for us. Each pad
  is plugged in as the Xbox, PlayStation or Nintendo type picked for it, or
  the one that fits (a pad with motion is a PlayStation pad); buttons,
  sticks, triggers, motion at the rate the host asks, touches and the
  battery go up, rumble (body and triggers, folded per motor) and the light
  bar come back under the controller's switches. The rows read the trust
  the records hold and the session's standing, with the way out of where it
  stands (pair, re-pair, reconnect, retry, close the app the host holds),
  the app picker per host, and every refusal in the host's own words as a
  banner, and in Diagnostics each host's session, the app it runs, the
  control link's round trip and every pad's reports. The identity is an RSA
  key born in the keychain; the protocol pieces are pinned byte for byte
  against Wolf's captures. Not yet verified against a live host (see PARITY).
- **Controller audio.** A DualSense's or DualShock 4's own audio over its USB
  audio function through Core Audio (contract §Controller audio, §Controller
  haptics): the host's speaker and haptics lanes decoded from Opus
  (AudioToolbox) through the fleet's jitter window and played on the pad at
  its own width, the haptics on channels 3–4; the pad's microphone captured
  in 20 ms windows, encoded and sent while the controller's mic switch is on,
  the session live, the host granting it and the system permitting it, with
  one sequence that never restarts within a session. Mic and speaker switches
  on the slot card (the mic off until asked), a mic chip per controller and
  one in the header that mutes or unmutes every armed mic at once, the game's
  mic lamp as a chip, the microphone permission in the chip's warning, and
  the Diagnostics lines for the host's grant and each pad's route, lanes and
  counters. Not yet verified on a pad.
- **The descriptor's audio claims** (`mic`, `speaker`, `hapticAudio`) follow
  the pad's route and switches, and re-send while live when the route changes.
- **"What carries" knows the pad's audio**: the pad layer is the pad's
  family, the link layer its USB audio function, and the row says why this
  Mac routes none (Bluetooth, two pads of a name, two devices of a name).
- **Crash reports, opt-out, like the other clients.** An official release
  build that crashes sends one anonymous report to Sentry with "Share crash
  reports" on (the default, under the fleet's key); the switch closes the
  SDK at once and restores Dish's own handlers, so the next crash writes
  only the local log, which is written either way and still reviewed,
  redacted, before any issue is filed by hand. The SDK (sentry-cocoa,
  pinned) lives in its own module behind the engine's `CrashUploader` seam,
  arms only with the address `bundle.sh` writes from the release secret,
  tracks no sessions, breadcrumbs or network, and names no user or host.
  Settings says beneath the switch when a build cannot send anything.
  PRIVACY.md and THIRD_PARTY.md say the rest.
- **The controller inspector.** From a controller's Diagnostics card: its
  input as the host sees it (the buttons held, the sticks and triggers after
  the dead zones, the report rate), motion in degrees per second and g and
  the touchpad's fingers, the two stick tests the other clients run (a
  3 second drift test and an 8 second range test, read from the sticks as
  the pad sends them, before the dead zones, with the suggested dead zone
  and the gate's circularity error), a rumble bench that buzzes the motors
  whatever the rumble switch says, and the two audio tests: a test tone on
  the pad's speaker and a microphone meter that listens for eight seconds
  and sends nothing.
- **Mouse mode on the host.** The touchpad's per-controller pick, Off, Pad
  or Mouse, on the slot card; the descriptor declares `touchpadMode` through
  the fleet's ladder (the pad render needs a type that offers `ds4`, the
  mouse a host that advertises mouse control, a blocked pick declares off
  and never the other routing); the session PUT asks for
  `hostFeatures.mouseControl` whenever a bound pad is picked as the mouse,
  the probe is read before the first PUT so the first descriptor is right,
  and a pick flipped mid-session converges the grant through the re-key
  path without a teardown. The pick is kept beside the older on/off row, so
  an upgrade keeps every switch. "What carries" routes the touchpad to one
  of its two rows.

- **Protocol 3.** Every pairing and session request offers version 3 and
  settles on what the satellite speaks (contract §Versioning): an older
  satellite still gets a working session at its own version with a soft
  "Satellite update recommended" chip on its row, and a satellite that is too
  new or too old says so in plain words instead of a bare mismatch. A session
  settled on version 2 or later streams the 19-byte pointer frame.
- **Adaptive triggers and player LEDs on a DualSense.** The host game's
  trigger effects (feedback, weapon, vibration, bow and machine shapes) play
  through GameController's adaptive-trigger API, and the player indicator
  follows the game's assignment. Modes the API has no shape for reset the
  trigger.
- **The pad is emulated as itself.** A DualSense, DualShock 4 or Xbox pad binds
  as the catalog type that emulates its family; anything else takes the first
  type the satellite offers.
- **The capabilities probe.** `GET /api/server/capabilities` is read at
  session open and kept per satellite, ready for the capability table.
- **Light, dark and system appearance.** Settings gets a Theme picker; every
  `DishTheme` token carries a light value taken from the Linux client's
  palette, and System follows the desktop.
- **Runs in the background.** Closing the window keeps controllers streaming
  behind a menu-bar item that shows the dashboard headline, reopens the
  window and quits; the first close says so once, in a system notification.
  Switching it off in Settings restores quit-on-close.
- **Keep-awake modes.** Off, While playing (held only while a bound
  controller is being used, with a stillness window of 1 to 180 minutes) and
  While connected, each with an optional display hold. The default is While
  playing with the display left alone, the fleet's keys and defaults.
- **The update check.** At startup and every few hours Dish reads the release
  permalink's `latest.json` (schema 1, product `dish-mac`), says once per
  version when a newer build exists, lets you skip a version, and warns when
  the running build is below the supported floor. One switch turns it off;
  the manual check stays. `release.yml` produces the manifest and
  `packaging/update-policy.json` holds the floor.
- **About.** Settings links the help pages, the support page, the privacy
  policy and the license note, and prints the running version.
- **The Emulate picker.** A bound slot shows the types its satellite offers
  and the one the pad is emulated as. Auto is the family's own type; a pick
  re-sends the descriptor over the per-slot route and holds for this run,
  as on the other clients. The catalog is read before the first PUT, so a
  DualSense is a DualSense from the first contact, not the second.
- **"What carries".** Every bound slot folds the pad, this Mac, the emulated
  type and the satellite's probe into the fleet's eleven capability rows,
  each Supported, Off, Not available (naming the first layer that refuses)
  or Pending while the host is unread.
- **The satellite's word on motion.** The apply result's motion sink and
  backend status drive the gyro chip: streaming, host can't receive, server
  can't deliver.
- **The link tier.** Satellite rows wear the fleet's "Fastest" cue.
- **Per-controller switches.** Each controller's motion, rumble and touchpad
  chips are its own switches, beneath the global ones in Settings, kept in
  the fleet's keys (`motion_preferences`, `rumble_preferences`,
  `touchpad_preferences`); the light bar stays global, as on the other
  desktop clients. The switches in force fold both and reach the descriptor,
  the hot path and the rumble return path through one routing table.
- **Diagnostics.** A window, from Settings or the menu bar, with each
  satellite session's own account of itself (the settled and offered
  protocol, the epoch and the controller bitmap against what this client
  applied, the backend, the round trips, the missed heartbeats, the mouse
  grant), each controller down to the wire (the emulated type, the index,
  the confirmation, the advertised caps word, the touchpad mode) and a
  flight recorder of what changed, copyable whole. Read-only: every figure
  is one the app already acts on.
- **An end-to-end lane against the real satellite.** CI builds satellite
  2.1.3 from source on every push and pull request and drives pairing, the
  TOFU pin, the session PUT, encrypted UDP both ways, the latency window,
  the graceful close and the self-unpair through `scripts/e2e_local.sh`;
  the unentitled runner asserts the honest `backendUnavailable` path.
  `E2EWorkflowTests` pins the lane to the script and the script to the
  driver's environment contract.
- **A local crash log.** A fatal signal appends a backtrace to
  `~/Library/Logs/Dish/crash.log`; the next launch offers the report in
  Settings with the home folder, network addresses and key-like values
  removed, to copy, to open as a prefilled GitHub issue in the browser, or
  to discard. Nothing is sent on its own.

### Changed

- **Releases ship unsigned until the Developer ID exists.** The release
  workflow's signing gate is advisory, as the satellite's and the Windows
  client's are: with the five Apple secrets the app is signed and notarized,
  without them a stable tag still ships, unsigned, with a note at the top of
  the release. The first launch of an unsigned build meets Gatekeeper; the
  README and the download page carry the steps (Privacy & Security › Open
  Anyway on macOS 15 and later, Control-click › Open on 13 and 14) and the
  SHA256 to check. `dish-mac.zip` keeps its name either way; the versioned
  copy says `-unsigned` while it is.
- **One window with a rail and pages replaces the sheets.** The window is
  the desktops' shell: a rail (Home, Controllers, Connections; Support Dish
  and Settings at the foot, with a dot on Settings while an update waits,
  and the version) that collapses to an icon strip and stays collapsed
  across launches, and a content column whose header carries the page
  title, a back chevron on a pushed page, the streaming pill ("Streaming ·
  computer kept awake" or "… display kept awake") with a Configure button,
  the app-wide microphone chip and the status line. Connections, Settings,
  the crash report and the input inspector were sheets, nested up to three
  deep, and Diagnostics was a second window; they are now pages of the one
  window, so it moves wherever a page is open. Settings follows the
  desktops' order in two columns on a wide window. Support Dish lists
  GitHub Sponsors, Ko-fi and Buy Me a Coffee, and Open source licenses shows
  the bundled third-party notice. The window opens at 980×640 (at least
  900×620); ⌘, opens Settings, ⌘1 to ⌘3 the top destinations and ⌘[ goes
  back; the menu-bar item's Diagnostics opens the window on that page.
  Every toast shows in one place above every page.
- **Connections is the desktops' page.** Once the Local Network prompt has
  been explained, it scans as it opens, quietly: an empty network is said by
  the page ("No satellites found", with the
  local-network refusal when macOS is the reason, Get Satellite ↗ and Scan
  again), and only the Scan button's sweep still says "No servers found" as
  a toast. FOUND lists what the sweep heard with a Pair… button whose
  pairing card opens under the row. PAIRED holds a card per remembered
  satellite: its name, `ip • UDP port`, latency, the tier, protocol and link
  chips, every pad it carries ("DualSense — as DS4"), Disconnect, Pair… or
  Connect by the link's state, and Forget behind ⋯. The add-by-address field
  stays at the foot.
- **The type, the touchpad pick and the destination are chosen on Configure
  binding.** The Emulate picker, the touchpad picker and the inline Bind
  list leave the controller cards; the chips stay the controller's own
  switches.
- **Sleep closes every session cleanly and wake reopens it.** Going to sleep
  releases every held input, closes each satellite session with its `DELETE`
  and stops each Moonlight session with its pads kept; waking reopens both
  and scans the network again, because a laptop may wake on another one. The
  scan after a wake stays quiet when it hears nothing.
- **Controller input no longer waits on the window.** Every controller's
  handlers run on their own high-priority queue, so a busy window never
  delays a report.
- **Views are layout only, and a test keeps them that way.** Every page draws
  one state built from the model's published facts and acts only through the
  model's intents; `ViewPurityTests` and `NavigationCoverageTests` pin the
  rules (`docs/UI_CONTRACT.md`, "View purity").

- **The dish faces its signal.** The brand's dish glyph aimed up and to the
  left while its signal arcs sat at the upper right; as redrawn across the
  fleet, the reflector is mirrored to +28° and the arcs are concentric on
  the feed horn, aimed down the boresight. The app icon is re-rendered from
  the shared mark by `scripts/render-icon.sh`, and the in-app glyph takes
  the same tilt and lock-on point.
- **The machine is held awake, not the display.** The display-sleep assertion
  that followed the streaming count has become the keep-awake pipeline: a
  system-sleep assertion by default, the display only when the switch says
  so, released by the stillness window in While playing.
- **The descriptor claims only what will land.** A feature switched off in
  Settings is no longer advertised to the satellite, a pad without a motor
  claims no rumble, the touchpad is offered as the pad render only when the
  pad has one and the switch is on, and flipping a switch re-sends the
  descriptor whole. A rumble packet runs the motors for at most 1.5 s: the
  satellite refreshes a held level every 200 ms, so anything longer is a dead
  host's rumble.

- **Every warning fails the build.** Each target treats compiler warnings as
  errors, SwiftLint runs strict, and the one deprecated call the test suite
  needs sits alone in its own target with the reason beside it.
- **The code follows the Parchment shape rules.** Immutable by default, one
  flow per function, named steps, named callbacks, no singletons, and a test
  instead of a comment wherever a behaviour can be pinned. `CONTRIBUTING.md`
  carries the rules; the architecture tests under `Tests/ArchitectureTests`
  enforce the ones a compiler can read: import boundaries per module, the
  dependency graph, license headers, no lint suppressions, no mutable
  statics, and the version mirrors.
- **The engine is its own module.** Sockets, REST, stores and the controller
  bridge live in `DishEngine` with no UI framework in reach; the SwiftUI app
  binds to what it publishes and words its failures. A `DishKernel` module
  carries the dataflow primitives the other Dish clients build on
  (`StateSource`, `Composer`, `Controller`, `Repository`, `AsyncState`).
- **Failures are data.** The engine reports a typed `ConnectionFailure`; the
  app localizes it. No English sentence lives below the UI.
- **Every word goes through one funnel.** Views read their words from `L10n`,
  whose `StringCatalog` is the one reader of the compiled catalog; the
  derivations between model and view (chip text, dot colour, battery glyph,
  the dashboard headline) are pure functions under `Sources/Dish/UI/Mappers`
  with a test per flow. `LocalizationTests` fails the build on a key the
  catalog lacks, an entry nothing uses, a language missing a translation, a
  placeholder lost in translation, or an English literal in a view.
- **Every design value is a token.** `DishFont` joins `DishTheme`; the brand
  glyph colours and the derived fills are named; `ThemeTokenTests` fails the
  build on a raw colour or font size outside `Theme.swift` and on a token
  DESIGN.md does not list.
- **The whole interface is translated** into Bosnian, German, Spanish, French
  and Brazilian Portuguese: 147 entries, with plural forms for the dashboard
  counts (Bosnian gets its paucal).

### Fixed

- **A stick pushed all the way up reads as up, not down, on both links.**
  GameController reports a stick pushed up as positive, like the XUSB report
  every client sends, and Dish negated it, so both sticks read upside down on
  a satellite and on a Moonlight host.
- **Failures are no longer hidden while pairing.** Every failure used to be
  held back while the PIN sheet was up, including ones about other
  satellites. Now only the pairing card's own failures stay on the card;
  everything else still shows as a toast.
- **"Last checked …" under Updates ticks.** It was read once per draw; it
  now moves every minute while Settings shows.

- **A signed build keeps the controller's microphone.** The release signature
  runs under the hardened runtime, which denies every audio-input API without
  the `com.apple.security.device.audio-input` entitlement; the signature now
  carries `packaging/Dish.entitlements`, so a Developer ID build captures the
  pad's mic exactly as a local build does.
- **A satellite on a dual-stack host is found.** The Bonjour browse resolved
  each satellite with a connection that took whichever address the host's name
  answered with. A Windows host also answers its own name over IPv6, so the
  satellite resolved to a link-local IPv6 address, was dropped as one the data
  plane cannot dial, and the scan reported nothing. The resolving connection
  now asks for IPv4 only, the address the data plane dials.
- **Local builds are no longer blocked from the network, and a blocked one
  says so.** macOS enforces the Local Network permission in the kernel, flow
  by flow, against the app's signing identifier. `bundle.sh` left the
  executable with the linker's ad hoc signature, whose identifier is `Dish`, so
  the rule granted to `com.tinkernorth.dish.mac` never matched a local build:
  every satellite resolved to nothing and every beacon went unheard, which
  read as "No servers found" while Privacy & Security listed Dish as allowed.
  The bundle is now signed as a whole (ad hoc), with the bundle identifier as
  its signing identifier as in a release build; on the same Mac the next scan
  heard the satellite on both paths. For a Mac whose switch is off, a scan
  also opens one flow to the default gateway, and a refusal there is reported
  as macOS blocking Dish from the local network, with the pane to check and
  the add-by-address fallback. `NSBonjourServices` names `_nvstream._tcp`
  beside `_satellite._udp`.
- **A failure says itself once.** A scan that found nothing showed its message
  three times: inline in the Connections sheet, inline at the bottom of the
  window, and as a toast under them that stretched to the window's full
  height. The toast is now the one place a failure or a notice appears, over
  the sheet's bottom while the sheet is open and at the window's bottom
  otherwise, and it is as tall as its text. The pairing sheet keeps its
  message under the PIN field, with no toast behind it.


- **A slot plugged again starts its audio lanes fresh.** The satellite starts
  a pad's speaker and haptics sequence numbers over each time it plugs the
  slot, and a new session is a new pad too; the receiver's jitter windows kept
  the old playhead, so every frame of the new stream read as late and was
  dropped for as long as the old count ran ahead, up to ten minutes. The
  windows and decoders now start over on each confirmation that the slot is
  plugged (`WifiConnection.slotApplyCount`) and when the binding moves to
  another connection; the lanes stay as the plan set them.
- **The e2e lane's satellite is hermetic.** `scripts/e2e_local.sh` seeds the
  satellite's isolated home with `autoCheck: false` before launch, so a test
  lane never phones GitHub for updates. Satellite 2.1.3 also segfaults 31 s
  after launch when that check runs (its updater's reply pointers are
  released before the worker thread reads them; fixed upstream on a branch),
  which turned the lane red whenever the driver's build outlasted the settle.
- **A full-size audio frame no longer fails the AEAD.** The UDP receive
  buffer was the pre-audio 256 bytes, so every speaker frame was truncated
  and dropped; it is now the contract's 1500-byte datagram ceiling.

- **The app builds on Swift 6.4.** The hand-maintained `.lproj` string tables
  duplicated what SwiftPM compiles from the String Catalog, and the newer
  build system refused the duplicate outputs. The catalog is the one source.
- **The bundled app can find its localized strings.** `bundle.sh` now copies
  the SwiftPM resource bundle into `Contents/Resources`, where
  `Bundle.module` looks for it.
- **Translations are shown.** Views looked strings up in the main bundle,
  which never holds the compiled catalog, so every language saw English.
  `L10n` reads the resource bundle, and a test reads every entry back from
  the compiled tables in every language. A build made with SwiftPM's native
  build system copied the catalog verbatim, which no macOS reads at run
  time; `bundle.sh` now compiles it into tables, so the shipped app speaks
  every language whichever toolchain built it.
- **Counts inflect.** "1 active connections" is gone; the dashboard counts
  carry plural forms per language.
- **The PIN field takes ASCII digits only.** A fullwidth or Arabic-Indic digit
  no longer enables Pair.
- **Touchpad frames reach the host.** The descriptor declared `touchpadMode:
  off` while the client streamed touchpad frames, so the satellite dropped
  them; a pad with a touchpad now asks for the pad render.

[Unreleased]: https://github.com/TinkerNorth/dish-mac/compare/1.5.1...HEAD
[1.5.1]: https://github.com/TinkerNorth/dish-mac/compare/1.5.0...1.5.1
[1.5.0]: https://github.com/TinkerNorth/dish-mac/compare/1.4.0...1.5.0
[1.4.0]: https://github.com/TinkerNorth/dish-mac/compare/1.3.1...1.4.0
[1.3.1]: https://github.com/TinkerNorth/dish-mac/releases/tag/1.3.1
[1.3.0]: https://github.com/TinkerNorth/dish-mac/releases/tag/1.3.0
[1.2.1]: https://github.com/TinkerNorth/dish-mac/releases/tag/1.2.1
[1.2.0]: https://github.com/TinkerNorth/dish-mac/releases/tag/1.2.0
[1.1.0]: https://github.com/TinkerNorth/dish-mac/releases/tag/1.1.0
[1.0.2]: https://github.com/TinkerNorth/dish-mac/releases/tag/1.0.2
[1.0.1]: https://github.com/TinkerNorth/dish-mac/releases/tag/1.0.1
[1.0.0]: https://github.com/TinkerNorth/dish-mac/releases/tag/1.0.0
