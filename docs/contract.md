# Dish ↔ Satellite contract: client notes (macOS)

The protocol contract (REST surface, UDP streams, crypto, liveness,
identity) lives in ONE place: **`satellite/docs/contract.md`** in the
[TinkerNorth/satellite](https://github.com/TinkerNorth/satellite) repo. This
client offers **protocol 8** and still speaks 1; this file only records the
macOS-side mapping. When code and contract disagree, the contract wins.

## Where the contract lands in this app

The pure protocol layer is the `DishCore` SwiftPM target (Foundation +
CryptoKit only — the compiler enforces that the wire/crypto/policy code
stays IO-free). The imperative shell in `Sources/DishEngine/Network` owns sockets,
URLSession, and stores.

| Contract concept | dish-mac home |
|---|---|
| HKDF session key, `hmacProof`, packet AEAD (dir-nonce, AAD = token) | `Sources/DishCore/Wire/SessionCrypto.swift` (cross-repo pinned vectors: `Tests/DishCoreTests/SessionCryptoVectorTests.swift`) |
| Packet framing (`token(4)‖counter(4)` header, `msgType‖msgLen‖payload` inner frame) | `Sources/DishCore/Wire/PacketCodec.swift` |
| Stream payload codecs — input(13, or 17 with the extended-buttons word on a session settled on 4+), motion(17), battery(3), touchpad(16 incl. `eventTimeMs`), pointer(19 on v2–v4, or session-scoped 18-byte `MSG_POINTER` `0x0016` on v5) up; `HeartbeatAck` / `RumbleCommand` / `LightbarCommand` / `PointerRefusedCommand` (`0x0017`) down | `Sources/DishCore/Wire/Encoders.swift` |
| Protocol constants (v1 opcodes, deleted topology opcodes absent-with-comment, caps, the extended-button bits, apply results, touchpad modes, cadences/sizes) | `Sources/DishCore/ProtocolConstants.swift` |
| Reconcile rules (epoch/bitmap drift → GET → benign-adopt vs re-PUT) + `counterNeedsRepush` re-key threshold | `Sources/DishCore/Reducers/Reconcile.swift` |
| Close-notify 0x000F reason → follow-up action policy | `Sources/DishCore/Reducers/CloseNotify.swift` |
| Exponential reconnect backoff (1 s → 60 s cap) | `Sources/DishCore/Reducers/Backoff.swift` |
| Latency readout (64-sample RTT window, p50 ÷ 2, single-in-flight ping) | `Sources/DishCore/Reducers/LatencyWindow.swift` |
| TOFU verdict ladder (`trustFirstUse` / `match` / `mismatch`) + SHA-256 DER fingerprint | `Sources/DishCore/Reducers/Tofu.swift` |
| REST error model (terminal 401 codes, 409, 503, transport) | `Sources/DishCore/Reducers/RestOutcome.swift` |
| TOFU TLS enforcement (pin on first contact, abort handshake on mismatch) | `Sources/DishEngine/Network/TofuTrustDelegate.swift`, composed by `WifiConnectionManager.makePinVerifier` |
| Wire DTOs (ControllerDescriptor, session/controller/pair responses, host-feature grants) | `Sources/DishEngine/Network/RestModels.swift` |
| Authed REST routes (session PUT/GET/DELETE, per-slot PUT/DELETE, self-unpair; `X-Device-Id` + `X-Hmac-Proof` headers) | `Sources/DishEngine/Network/HTTPClient.swift` |
| How a request leaves: straight to a host, past the proxies set in macOS, one budget for the connect, the handshake and the whole answer | `Sources/DishEngine/Network/Outbound.swift`; a Moonlight request's exchange in `HostExchange.swift` |
| Pairing paths A + B (`POST /api/pair`, `GET /api/pair/status` poll) + outcome classification | `Sources/DishEngine/Network/PairingClient.swift`; the approval verdicts and the poll's next step in `Sources/DishCore/Reducers/ReversePairing.swift` |
| Session lifecycle: declarative PUT, HKDF key handoff, proactive re-key | `Sources/DishEngine/Network/WifiConnectionManager+Session.swift` |
| `controllers[]` with `ctrlIdx`: up to 16 pads per session, each on the lowest free index while bound; the live per-slot converge (`PUT`/`DELETE …/controllers/{idx}`) of exactly the indices an edit changed | `Sources/DishCore/Reducers/SatelliteSlots.swift`; `SatelliteSlotTable.swift`, `WifiConnection+Slots.swift` and `WifiConnectionManager+Slots.swift` in `Sources/DishEngine/Network/` |
| Connect/pair flows, terminal-401 key drop + stale marker, forget → self-unpair, identity-changed UX | `Sources/DishEngine/Network/WifiConnectionManager.swift` + `WifiConnectionManager+Pairing.swift` (path A) + `WifiConnectionManager+Approval.swift` (path B); the card's state in `PairingAttempts.swift` |
| UDP data plane: socket, per-direction counters from 1, replay guard, heartbeat timer, receive loop | `Sources/DishEngine/Network/SatelliteClient.swift` + `SatelliteClient+IO.swift` |
| Per-session liveness (2 s heartbeat, alive tick, enriched-ack snapshot, close-reason surfacing) | `Sources/DishEngine/Network/WifiConnection.swift` |
| Satellite identity: `mid:<machineId>` keying, legacy-ghost collapse, DHCP re-home, TOFU pin registry | `Sources/DishEngine/Network/ConnectionStore.swift` |
| Pairing-key storage (Keychain; in-memory impl for tests) | `Sources/DishEngine/Network/KeyStore.swift` |
| This dish's own identity (`X-Device-Id`, the pairing keys, the Moonlight `uniqueid` and client certificate) tied to the Mac it was made on | `Sources/DishEngine/Network/InstallIdentity.swift`, run in `AppContainer` ahead of the stores |
| Discovery: mDNS `_satellite._udp` + TXT (`mid`, ports) | `Sources/DishEngine/Network/MdnsBrowser.swift` |
| Discovery: legacy UDP `:9879` beacon (fallback) | `Sources/DishEngine/Network/LANDiscovery.swift` |
| Versioning: the offer, the 409 range, the settled version that keys the frames, the compat chip | `Sources/DishCore/Reducers/ProtocolNegotiation.swift`, applied by `lowerOfferOrFail` and `adoptGrant` in `Sources/DishEngine/Network/WifiConnectionManager+Session.swift` |
| 0x000C POINTER frame (version 2) beside the 16-byte TOUCHPAD frame | `Sources/DishCore/Wire/Encoders.swift` (`pointerPayload`), chosen by the settled version in `SatelliteClient.sendTouchpad` |
| Session-scoped pointer stream (version 5): `MSG_POINTER` (`0x0016`, 18-byte `TouchpadReportV2` with no `ctrlIdx`) up, `MSG_POINTER_REFUSED` (`0x0017`, strict 1-byte `uint8_t state` `0`/`1`) down, and `hostFeatures.mouseControl.reason = "disabledByHost"` distinct from `"notSupported"` | `Sources/DishCore/ProtocolConstants.swift`, `Sources/DishCore/Wire/Encoders.swift` (`sessionPointerPayload`, `PointerRefusedCommand`), `Sources/DishEngine/Network/RestModels.swift`, `Sources/DishEngine/Network/SatelliteClient.swift` + `SatelliteClient+IO.swift`, `Sources/DishEngine/Network/WifiConnection+Protocol.swift` |
| INPUT 0x0001 extended-buttons word (version 4, 17 bytes; SDL's names, `extButton*`) and the `extendedButtons` cap, a claim the pad sources the word | `GamepadReport.extButtons` and `Encoders.writeInputPayload` in `Sources/DishCore/Wire/`, keyed on the settled version in `SatelliteClient.sendReport`; the word filled by `SteamController.swift`, `SteamTriton.swift` and `SwitchReport.swift` (the Pro's Capture) in `Sources/DishCore/DirectInput/`, and by `GameControllerInput+Paddles.swift` (an Xbox Elite's paddles) in `Sources/DishEngine/Input/`; the claim from `DirectModel.hasExtendedButtons`, or a GameController pad's paddles, through `ControllerCapabilities.hasExtendedButtons` in `Sources/DishEngine/Network/DescriptorCaps.swift` |
| RUMBLE 0x0009 (`ctrlIdx(1) + strong(2 BE) + weak(2 BE) + durationMs(2 BE)`) and LIGHTBAR 0x000D (`ctrlIdx(1) + R + G + B`) return paths, each resolved to the slot bound at that connection's controller index and gated on its own switch, so Rumble off leaves the light bar alone and a pad without the hardware ignores the packet | `RumbleCommand` and `LightbarCommand` in `Sources/DishCore/Wire/Encoders.swift`; `ReturnPathRouter.swift`, `PadFeedback.swift` and `RumbleActuator.swift` (one `CHHapticEngine` per side, its player kept while the level repeats) in `Sources/DishEngine/Input/` |
| TRIGGER_EFFECTS 0x0010 and PLAYER_LEDS 0x0011 return paths | `Sources/DishCore/Wire/FeedbackCommands.swift`, `Sources/DishEngine/Input/DualSenseTriggerEffect.swift`, `Sources/DishEngine/Input/GameControllerInput+ReturnPath.swift` |
| Descriptor caps as promises (the hardware AND the user's switch), `touchpadMode` | `Sources/DishEngine/Network/DescriptorCaps.swift` |
| `touchpadMode` ∈ `off`/`ds4`/`mouse` from the controller's pick, the type's `modes` and the host's `mouseControl`; the session's `hostFeatures.mouseControl` request and its grant; a Steam Controller's trackpad pick (`stick`, a client-side value that declares `off`) and the router that composes its two trackpads onto the one surface | `Sources/DishCore/Reducers/TouchpadModeResolve.swift` (`effectiveTrackpadPick`), `routeSteamTrackpads` in `Sources/DishCore/DirectInput/SteamTrackpads.swift`; `WifiConnection.wantsMouseControl`, carried by every session PUT in `WifiConnectionManager+Session.swift` and converged by `convergeHostFeatures` through the re-key path when a pick flips mid-session |
| `GET /api/server/capabilities` | `Sources/DishEngine/Network/ServerCapabilities.swift`, cached by `WifiConnectionManager.fetchCapabilities`; the host layer of the capability table (`hostProbeFacts`) |
| Catalog version 2: `catalogVersion`, `emulates`, the feature slugs (`extendedButtons` with its `buttons` since protocol 4), `modes`, `requires`; type 4 `dualsenseedge` listed last and never a default | `Sources/DishEngine/Network/CatalogModels.swift`; `emulatedControllerType`, `offerableTypes` and `typeFeatureFacts` in `DescriptorCaps.swift` (the Emulate picker and the type layer of the capability table, the `extendedButtons` row included); the catalog is read before the first session PUT |
| The apply result's `motion.sinkSupportedForType` / `motion.backendOk` | `ControllerApplyDto` in `RestModels.swift`, recorded per binding in `MotionBackendStatusStore`, folded by `motionIndicatorFor` in `Sources/DishCore/Reducers/MotionIndicator.swift` |
| Controller audio frames: MIC_AUDIO 0x0012 up, SPEAKER_AUDIO 0x0013 and HAPTIC_AUDIO 0x0015 down (`ctrlIdx(1) + seq(u16 BE) + one Opus packet`), MIC_LED 0x0014, the mic-mute button bit, the 1500-byte datagram ceiling | `Sources/DishCore/Wire/AudioFrames.swift`; the receive buffer in `SatelliteClient+IO.swift` is `ProtocolConstants.udpDatagramMaxBytes` |
| The receiver's reorder window (two frames, loss declared at the second packet ahead, resync after two gaps) | `Sources/DishCore/Reducers/AudioJitterWindow.swift` |
| The audio plan: `capMic`/`capSpeaker`/`capHapticAudio` from the route and the switches, the mic armed by the session, the host's `controllerAudio` verdict and the system's leave, mute as zero packets, the app-wide mic word | `Sources/DishCore/Reducers/ControllerAudioPolicy.swift`; the probe's block folded by `ServerCapabilitiesDTO.audioVerdict` |
| The pad's USB audio function (Core Audio HAL), its match to a pad by family, Opus through AudioToolbox, the HAL output and input units, the microphone permission | `Sources/DishEngine/Audio/` (`PadAudioDevices`, `PadAudioRoutes`, `OpusCodec`, `AudioUnits`, `MicPermission`), driven by `ControllerAudioEngine` and wired by `AudioPipeline` |
| Protocol 6 screen, sound & apps control plane: `hostFeatures.screen` grant, 4-byte `screenEpoch` on v6 `HEARTBEAT`, `0x0018 SCREEN_STATE` notice, `/api/screen`, `/api/screen/targets`, `/api/screen/apps/{id}`, sparse writes, orphan cleanup, and Play card/pill decision reducers | `Sources/DishCore/ProtocolConstants.swift`, `Sources/DishCore/Wire/Encoders.swift`, `Sources/DishCore/Screen/` (`ScreenConstants.swift`, `ScreenModels.swift`, `ScreenRequestModels.swift`, `ScreenDecisions.swift`), `Sources/DishEngine/Network/` (`HTTPClient+Screen.swift`, `WifiConnectionManager+Screen.swift`, `WifiConnection+Protocol.swift`, `ConnectionStore+Screen.swift`), `Sources/DishEngine/Screen/ScreenCoordinator.swift` |
| Protocol 6 UDP media lane: dual-salt HKDF-SHA256 media keys, `viewerTag`, AES-256-GCM / ChaCha20-Poly1305 AEAD datagrams, 16,384-packet sliding replay window, `PING`/`PONG`/`PROBE`/`PROBE_ACK`/`VIDEO`/`AUDIO`/`IDLE`/`REPORT`/`END` framing, GF(2^8) Cauchy RS shard rebuild, `FrameStore`, `DecoderLoad`, `StreamClock`, and 10 s `WindowedMinimum` / `PathBehindTracker` | `Sources/DishCore/Screen/` (`MediaCrypto.swift`, `ScreenWire.swift`, `ScreenWire+Decode.swift`, `GF256.swift`, `ShardPlan.swift`, `ShardRebuild.swift`, `FrameStore.swift`, `DecoderLoad.swift`, `StreamClock.swift`, `WindowedMinimum.swift`; cross-repo pinned vectors: `Tests/DishCoreTests/Fixtures/screen-v1.json`, `ScreenMediaVectorTests.swift`) |
| Protocol 6 macOS media shell: DSCP AF41 UDP socket, VideoToolbox H.264/HEVC Annex B decoder (`IOSurface` NV12), zero-copy BT.709 Metal renderer, 5 ms Opus PC sound player (`DefaultOutput` AudioUnit), CoreAudio output-route monitor, display-sleep hold, and background Now Playing | `Sources/DishEngine/Screen/` (`MediaUdpSocket.swift`, `ScreenMediaSession.swift`, `VideoToolboxDecoder.swift`, `ScreenFrameMailbox.swift`, `ScreenAudioPlayer.swift`, `ScreenAudioRing.swift`, `ScreenAudioOutputUnit.swift`, `ScreenOpusDecoder.swift`, `ScreenOutputRouteMonitor.swift`, `ScreenDisplayWakeController.swift`, `ScreenNowPlaying.swift`), `Sources/Dish/Services/` (`PictureMetalRenderer.swift`, `PlayWindowHost.swift`, `ScreenNowPlayingArtwork.swift`) |
| Protocol 7/8 multi-stream, direct input, offline library, and Cast overlay control plane (`/api/screen/streams`, `/api/screen/streams/:id`, `/api/screen/displays`, `/api/screen/streams/:id/input-policy`, `/api/screen/roster/panic-mute`, `/api/screen/overlay`, `/api/screen/library`, `0x0019`–`0x0020`, `0x07` cursor) | `Sources/DishCore/Screen/` (`MultiStreamModels.swift`, `MultiStreamRequestModels.swift`, `AppFallbackPalette.swift`), `Sources/DishCore/Wire/` (`Protocol7Wire.swift`, `PlayGamepadChordLogic.swift`), `Sources/DishEngine/Network/` (`HTTPClient+MultiStream.swift`, `WifiConnectionManager+MultiStream.swift`), `Sources/DishEngine/Screen/` (`ScreenCoordinator+MultiStream.swift`, `ScreenCoordinator+Diagnostics.swift`, `ScreenCoordinator+Lifecycle.swift`, `LibraryMetadataStore.swift`, `DesktopVirtualMouseDriver.swift`) |

Test double: `Tests/DishEngineTests/Support/FakeSatellite/` is an in-process
satellite that accepts a configurable protocol range (1...6 by default, like
the real one), settles and echoes the offer, decodes both 0x000C shapes and
INPUT by length (the extended-buttons word from 17 bytes, 0 below), serves
protocol-6 `/api/screen*` endpoints and `0x0018 SCREEN_STATE` notices, and
injects every return path (REST + UDP, independent CryptoKit crypto asserted
against the same pinned vectors); the control-plane, data-plane, negotiation
and `Integration*` suites drive it end-to-end.

## Client behaviours required by the contract

- **Declarative topology.** A bind carries the FULL descriptor (type, caps,
  touchpad routing); slots absent from the PUT array are unplugged
  server-side. While live, single-slot changes ride
  `PUT /api/connections/{id}/controllers/{idx}` (and a pad that let go its
  `DELETE`) so the session token never rotates for a toggle; the
  full-session PUT, every bound pad in index order, runs on connect, re-key
  and reconcile. Zero-controller sessions are valid.
- **Session key ≠ pairing key.** Every session PUT re-derives
  `HKDF-SHA256(pairingKey, sessionSalt, token)`; the pairing key never
  reaches `SatelliteClient`. Counters restart at 1 per direction per key.
- **Terminal 401.** `code: NOT_PAIRED | BAD_PROOF` drops the stored pairing
  key, parks the remembered row on the "Needs pairing" marker, and STOPS
  retrying. Only a fresh user-initiated pair recovers. Loud only for
  user-initiated intents.
- **Terminal 409.** Protocol-version skew surfaces the version-mismatch
  message and keeps the key — version skew is not trust loss.
- **Proactive re-key.** When the send counter crosses `0xF0000000` the
  manager re-PUTs on the same socket (fresh token/salt/key); a session that
  exhausts anyway goes silent, never wraps.
- **Close-notify (0x000F).** Authenticated, best-effort, parsed into
  `DishCore.CloseReason` and surfaced through `WifiConnection.onSessionClose`;
  the alive tick reaps the session either way. Reason policy:
  `unpaired` is terminal, `replaced` stays down, `shutdown`/`kicked`
  re-enter bounded backoff.
- **Identity.** Satellites are keyed on `machineId` (`mid:<machineId>`)
  alone; endpoint (`wifi:ip:port`) only when a machineId was never seen.
  A machineId re-appearing under a new address re-homes the row and
  migrates the TOFU pin. This dish is one `deviceId` on one Mac: satellites
  key pairing, sessions and ownership on it, so an install copied to another
  Mac (a migration, a restored backup, a cloned disk) mints a new one there,
  drops the pairing keys and pairs afresh. The remembered satellites and
  their pins stay, for they describe the satellites. A Moonlight host files a
  client under its certificate, which is replaced with the `uniqueid`.
- **TOFU.** First HTTPS contact pins the cert's SHA-256 DER fingerprint per
  host; a later mismatch aborts the handshake before any request bytes flow
  and surfaces the "security identity changed" message, not "unreachable".
- **Pairing.** No PIN-free path. Path A: operator PIN typed here. Path B:
  this dish shows a PIN, the operator approves on the satellite, the key
  arrives via the status poll exactly once. Both run at once from the
  pairing card; whichever lands first opens the session and cancels the
  other. A decline erases the request, so the poll reads `none`, which is
  a decline once the submit has answered `pending`; a transport blip keeps
  polling until the inclusive deadline. Forget self-unpairs server-side
  (`DELETE /api/pair`) BEFORE dropping the local key.

## Contract surfaces this client does not consume yet

The catalog's `image` references are decoded and not drawn; the picker names
a type, it does not picture it. Controller audio is consumed in full but has not yet been heard
on a pad: the engine is proven over fake ports and the fake satellite, as the
architecture notes say.
