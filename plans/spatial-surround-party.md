# Feature Plan: Room Surround (Beta) — PartySync First

**Goal:** Phones placed around one room play different parts of a song in time, so it sounds wide and surrounding. **It is not Dolby Atmos** and must never use that name.

**Basis:** Verified directly against current `main` (`19c748f`). Timing targets below are estimates and must be measured on real devices before shipping.

---

## 1. Current PartySync Status vs. PS1–PS8 Review

| ID | Status in Current `main` | Evidence / Detail | Action Needed |
|---|---|---|---|
| **PS1** | **STILL OPEN (Confirmed bug)** | `party_sync_coordinator.dart:151-158` returns `-140` when Bluetooth is active; `party_remote_handlers.dart:218-225` computes `startAtEpochMs - estimatedHostTimeMs - latencyOffsetMs`, so `-(-140)` starts the BT phone **140 ms LATER** instead of earlier. | Fix sign (`+140` to advance start), verify `ScheduledPlaybackCalculator` and manual slider direction. |
| **PS2** | **ALREADY FIXED** (`8f60f67`, N2) | `party_drift_controller.dart:80-85` now checks `!audioHandler.isUserOrNoisyPaused`. | Re-verify on real device (unplug headphones in party). |
| **PS3** | **STILL OPEN (Confirmed)** | `party_remote_handlers.dart:51-71` still adopts `payload['streamUrl']` directly and caches it via `DefaultStreamResolver.cacheStream(...)`. | Send song identity only; let each phone resolve its own stream URL (or fall back only when identical local/public source). |
| **PS4** | **STILL OPEN** | No pre-start agreement check on source/duration between host and joiners. | Include source + duration in prepare/ready handshake; warn or refuse mismatch in Room Surround mode. |
| **PS5** | **STILL OPEN** | Current adaptive deadband (`>= 40 ms` LAN / `60–110 ms` cloud, 2-heartbeat reaction) is built for cloned playback, not surround. | Add a tight **Same-Room Surround** sync profile (Phase 2). |
| **PS6** | **ALREADY FIXED** (`bfb8bd3`, D6) | Host LAN message check updated for clock offset. | Re-verify with two phones >10 s apart. |
| **PS7** | **ALREADY FIXED** (`8f60f67`, E1) | Cloud HMAC signature includes the event name. | None (keep unit test green). |
| **PS8** | **ALREADY FIXED** (`8f60f67`, N3) | `coverUrl` kept in cloud messages. | None. |
| **N1** | **ALREADY FIXED** (`8f60f67`) | Network stall flag cleared only on user pause, not app pause. | Re-verify airplane-mode recovery on 4 phones. |

---

## 2. Different Network Modes

Separate the three real-world cases clearly:

| Case | Example | Target Accuracy | Approach |
|---|---|---|---|
| **Listen Together** | Friends in different cities | Loose (~500 ms acceptable) | Cloud only; each phone resolves its own stream URL. |
| **Same Room, Same Wi-Fi** | Living room / hostel room | Tight (`<= 10 ms`, stretch `<= 5 ms`) | LAN UDP (`PartyLanAccelerator`) + pre-buffered/local track + acoustic chirp calibration. |
| **Same Room, Mixed Networks** | One phone on mobile data, or Wi-Fi AP isolation | Tight | Cloud for commands, acoustic calibration for alignment (recommend host hotspot as easiest fallback). |

---

## 3. Existing Code to Reuse
- `mobile/lib/services/party/party_sync_coordinator.dart` — host/joiner lifecycle, clock offset, BT delay getter.
- `mobile/lib/services/party/party_lan_accelerator.dart` & `party_lan_transport.dart` — low-latency LAN UDP transport.
- `mobile/lib/services/party/party_ntp_sync.dart` — rolling NTP clock offset & RTT (12 LAN / 8 WAN samples).
- `mobile/lib/services/party/party_drift_controller.dart` — heartbeat drift correction.
- `mobile/lib/services/party/party_host_controls.dart` & `party_remote_handlers.dart` — command broadcast and handlers.
- `mobile/lib/services/audio/equalizer_service.dart` & `mobile/lib/platform/audio_platform.dart` — native Android DSP channel (`com.tamilgaming.paatupadava/equalizer`) + desktop `libmpv` filters.
- `mobile/lib/ui/widgets/party/party_active_session_view.dart` & `party_latency_sliders.dart` — existing PartySync UI and manual delay trim sliders.

---

## 4. Phased Work Plan

### Phase 0: Measure Baseline (Before Changing Timing)
- Play a click track on 2 phones, record both with a 3rd phone, compare click times in Audacity.
- Test: same Wi-Fi, hotspot, one phone on mobile data, one Bluetooth speaker.
- Record start gap (ms) and gap after 5 minutes as the baseline.

**Done when:** Baseline gaps (ms) are recorded for all 4 setups.

### Phase 1: Fix Remaining PartySync Bugs (`PS1`, `PS3`, `PS4`)
- **PS1:** Fix `_effectiveBluetoothDelayMs` sign (`+140` advance) and double-check `ScheduledPlaybackCalculator` + manual slider direction with unit tests.
- **PS3:** Prefer song identity resolution on joiners instead of blindly trusting the host's expiring/IP-bound `streamUrl`.
- **PS4:** Add source & duration agreement during the prepare/ready handshake for Room Surround mode.
- Verify already-fixed items (`N1`, `PS2`, `PS6`, `PS7`, `PS8`) on real devices.

**Done when:** Joining, skipping, pausing, a phone call, headphone unplug, and a network drop all recover cleanly on 4 phones.

### Phase 2: Tight "Same Room" Profile & Calibration
- Require full download/buffer of the track on every phone before starting Room Surround.
- **Acoustic chirp calibration:** each phone plays a chirp in turn while the host records it to compute relative speaker-to-mic delay.
  - On clipping, high noise, or no clear peak: retry once, then fall back to manual slider (`party_latency_sliders.dart`). Allow cancel at any time.
- Lower drift tolerance step by step (`40 ms → 20 ms → 10 ms`) and listen for stutter/pitch artifacts at each step.
- Verify whether `just_audio` position reports are fine enough for `< 10 ms`; if not, move clock lock to native audio code.

**Done when:** Two phones stay within `~10 ms` for 5 minutes (stretch goal: `5 ms`).

### Phase 3: Two-Phone Stereo Gate
- One phone plays **Left**, one plays **Right**; volume matched.
- **Go / No-Go Decision Point:** If listeners do not clearly prefer this over two phones playing the same audio, **stop before building 3–5+ phone surround.**

### Phase 4: Guided Positions & Native Party Channel Mix
- App assigns each phone a role and guides placement with a **Done** button and a **"test this corner"** tone (one phone at a time):
  - **2 phones:** Left, Right
  - **3 phones:** Left, Right, Rear ambience
  - **4+ phones:** Front Left, Front Right, Rear Left, Rear Right (+ optional Center)

| Role | Audio Mix |
|---|---|
| Front Left / Right | Left / Right channel |
| Center | Shared content, quiet vocal fill (adjust by ear) |
| Rear Left / Right | Difference signal (`L - R`) with fallback floor of normal mix when stereo width is narrow, quieter, slightly delayed |

- **Channel routing rule:** Do **NOT** rely on `EarBalanceController` (its "headphone only" toggle is on by default and it cannot synthesize `L - R`). Add a **party-only channel mix matrix** in the native audio processor (never saved to user settings, cleared on leave/disconnect).
- **Rear delay rule:** Apply the extra ambient delay (`~14 ms`) at **playback start or inside the native audio processor** — never solely inside drift correction (where a 40 ms deadband would ignore it).
- **Per-layout & per-phone controls:**
  - High-pass filter on phone speakers to reduce bass distortion.
  - "Test this corner" tone button.
  - Per-phone mute, "ambience only", volume trim, and fine delay nudge on top of calibration.

### Release Gating
- Label as **"Room Surround (Beta)"**.
- Ship **2-phone stereo** first; keep **4 corners** behind an experimental toggle.
- Only enable the split when measured delay and jitter are stable; otherwise fall back automatically to normal synced playback.

### Phase 5: Later (Out of Scope Now)
- Interactive Room Map, automatic phone localization, iOS same-room parity, Bluetooth speaker surround calibration.

---

## 5. What Makes This Distinct
1. One tap from the playing song to guided room setup.
2. Automatic sound calibration instead of guessing millisecond sliders.
3. Guided physical placement with one-phone-at-a-time test tones.

---

## 6. Risks & Legal Check
- Android devices vary widely in speaker/audio latency; route changes invalidate calibration → prompt recalibration.
- Small phone speakers have weak bass (mitigated by high-pass filter) and nearby listeners mostly hear the closest phone.
- Noisy rooms can break acoustic calibration → always retain manual slider fallback.
- **Terms / licensing check:** Sharing or downloading streamed songs to multiple phones may conflict with source service terms. Verify before public release.

---

## 7. Open Decision to Start
Ready to start with **Phase 1 fixes (`PS1`, `PS3`, `PS4` + unit tests)** in `mobile/lib/services/party/`?
*(PS2, PS6, PS7, PS8, and N1 are already fixed on `main`, so Phase 1 is small and surgical.)*
