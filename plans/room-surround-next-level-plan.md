# Paatu Padava — Room Surround (Beta) Corrected Plan

> **Honest Scope:** Consumer music streams (JioSaavn / YouTube) are **2-channel stereo**. Room Surround is **not** Dolby Atmos — it is a synchronized **Multi-Phone Room Array** (stereo split, optional center fill, `L - R` rear ambience, speaker high-pass, and delay alignment).
>
> All unmeasured latency numbers from the earlier draft have been removed. The **`10 ms`** value in `PartySyncProfile.sameRoom` is a **tolerance setting**, not measured real-device accuracy.

---

## 1. Verified Baseline in Current Repo

| Item | Status | Location |
|---|---|---|
| **Wi-Fi low-latency lock & multicast lock** | **Already implemented** (acquired on host/join, released on leave) | `party_host_flow.dart:6,212`, `party_joiner_flow.dart:23` (`SyncPlatform.acquireWifiLocks()`) |
| **Scheduled chirp calibration + session-only delay + 2-reading repeatability check (`≤ 8 ms`)** | **Implemented locally (uncommitted — 7 files)** | `party_surround_sync.dart`, `party_surround_sheet.dart`, `party_sync_coordinator.dart` |
| **Backup unsynced offline likes on expired/remote sign-out** | **Implemented locally (uncommitted)** | `auth_manager.dart` (`AuthChangeEvent.signedOut`, `logoutEverywhere`) |
| **Same Room mode & role map synced to all/late joiners** | **Pushed (`47e56a7`)** | `party_host_controls.dart`, `party_drift_controller.dart`, `party_joiner_flow.dart` |
| **Target-phone `identify_speaker` chirp (300 ms debounce)** | **Pushed (`47e56a7`)** | `party_surround_sync.dart` |
| **Mono + stereo `PartySurroundProcessor.kt` (primary player)** | **Pushed (`47e56a7`)** | `PartySurroundProcessor.kt`, `RustAudioProcessor.kt`, `AudioDspBridge.kt` |

*(Note: Android's low-latency Wi-Fi mode requires the app to stay in the **foreground with the screen on**. Phones in a Same Room session should keep their screens on.)*

---

## 2. Corrections to Earlier Claims

- **Ableton Link:** Only loosely comparable — Link synchronizes tempo and beat phase between music apps, not audio output timing.
- **Snapcast-style sample drop/dup:** `PartySurroundProcessor.kt` processes PCM-16 **in place**, so it cannot currently change buffer length. Changing output length can also upset ExoPlayer position reporting and cause drift correction to fight it. Treat strictly as a prototype *only if* 30-minute measurements show it is needed.
- **Clock drift (ppm) fitting:** 12–20 pings at 3 s cover ~1 minute or less. At 20 ppm, total drift in 1 minute is ~1 ms — buried in network noise. A useful drift-rate fit must span **several minutes**, and because the **audio DAC clock can differ from the system clock**, it must also compare actual playback position.
- **Unverified third-party figures removed:** Earlier `20–120 ms` Wi-Fi spike numbers, Sonos µs claims, and AirPlay 2 latency figures have been dropped pending cited sources or direct measurement.

---

## 3. Execution Order (Gate-Driven)

### Step 1 — Push Local Fixes
Commit and push the 7 verified uncommitted files (scheduled chirp calibration, session-only delay, remote/expired sign-out likes backup).

### Step 2 — Keep Screens On During Same Room + Handle Interruptions
- Enable `setKeepScreenOn(true)` (reuse existing `BatteryOptimizationService` channel) while `PartySyncProfile.sameRoom` is active; restore on `leaveParty()`.
- Verify behavior on real phones during **incoming calls, notification ducks, and accidental screen lock**.

### Step 3 — Measure Real Phones + Listening Gate (Stop or Continue)
- Record **two phones playing Left / Right** with a 3rd phone:
  - at **start (`0 min`)**
  - after **5 minutes**
  - after **30 minutes**
- Run a **blind listening test**: do people clearly prefer **Left / Right split** over two phones playing the **same thing**?
- **Decision Gate:** If listeners do *not* clearly prefer it, stop expanding surround roles.

### Step 4 — High-Value UX & Reliability (If Step 3 Passes)
1. **Per-phone Volume Trim (`0–100%`) & Mute** inside `PartyPeerRoleTile` (applied as gain in `PartySurroundProcessor.kt`).
2. **Inline calibration offset readout + `±5 ms` fine nudge** per peer tile.
3. **Strict mismatch exclusion (#7):** actively tell a mismatched/non-local phone not to play in `sameRoom` (instead of starting after prepare timeout).
4. **AP-isolation / blocked Wi-Fi warning:** if 0 LAN NTP pongs arrive within ~1.5 s, prompt users to switch to the Host Hotspot.

### Step 5 — Dual-Player Surround Attach (#6)
Attach `PartySurroundProcessor` config to the second/standby player so Left/Right roles never flicker during crossfades.

### Step 6 — Precision Work (Only If the 30-Minute Recording Demands It)
- Multi-minute clock drift-rate (`ppm`) fitting (comparing both NTP and actual playback position).
- Prototype buffer-length / sample-trim adjustment (only if ExoPlayer speed control proves insufficient).
- Native timed playback start (#5) — only if start-time recording shows Dart `Timer` jitter is the bottleneck.
- **Later / Deferred:** Wi-Fi Direct / `LocalOnlyHotspot` and Bluetooth LE Audio / Auracast.

---

## 4. Guardrails
- Never call it Dolby Atmos — always **Room Surround (Beta)**.
- Never overwrite `SettingsManager.hardwareAudioLatencyMs` or `EarBalanceController` during PartySync.
- Keep files `≤ 400` lines (repo budget `≤ 55`), `GoogleFonts` `≤ 383`, Dart files `≤ 25 KB`.
- Release all locks (`WifiLock`, `MulticastLock`, `keepScreenOn`, `AudioTrack`, `AudioRecord`) on `leaveParty()` and `onDestroy()`.
