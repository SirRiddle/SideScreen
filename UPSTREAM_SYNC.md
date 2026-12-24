# Upstream sync ledger

This fork tracks [tranvuongquocdat/SideScreen](https://github.com/tranvuongquocdat/SideScreen) (git remote `upstream`).
This file records every upstream commit and open PR the fork has triaged: what was taken, what was skipped and why,
and where it landed. `scripts/upstream-check.sh` reads it to list what is new or changed since the last triage.
Humans and agents both work from this file; the runbook is at the end.

<!-- sync-point: 102d5fafd772d9cfbc966c325a5367328629a0cb -->
**Sync point:** upstream `main` @ `102d5fa` (just after upstream 1.3.0, 2026-12-11), triaged 2026-12-23.
Every upstream commit up to and including it has a verdict (rows below, or the history section for older syncs).

Verdicts: **taken** (cherry-picked as is) · **adapted** (ported with fork-specific changes, listed in the
commit message) · **partial** (only some hunks) · **covered** (the fork already has the fix) · **skipped**
(doesn't apply to the fork) · **deferred** (could apply; needs an owner decision) · **rejected** (conflicts with
fork rules, e.g. the wire invariants in `CLAUDE.md`).

## Upstream commits since the previous sync point (`73b8067`)

| Upstream | Date | Subject | Verdict | Fork commit | Why |
|---|---|---|---|---|---|
| dd6908d | 2026-11-23 | release: 1.2.0 — SideScreen Pro, Android settings fix | partial | 14c6749 | Took the Android settings-dialog height fix and `screen.portrait required=false`. Left out the Play `versionCodeOffset`, the Pro privacy-policy section, the changelog and `VERSION`. |
| 5f7227e | 2026-11-23 | web: SideScreen Pro page | skipped | — | Website / SideScreen Pro marketing. |
| bb0bfc7 | 2026-11-23 | web: Pro is free for earlier donors | skipped | — | Website. |
| 5397643 | 2026-11-23 | web: donors write from the address they donated with | skipped | — | Website. |
| 0446f6d | 2026-11-23 | web: warmer thanks to earlier donors | skipped | — | Website. |
| f0d9f4a | 2026-11-24 | release: 1.2.1 — new Settings window on the Mac | deferred | — | Rewrites `SettingsWindow.swift` (sidebar panes) and adds Pro upsell: a FREE badge, multi-tablet / tablet audio / per-tablet display greyed out as "Pro", and an About link to the Pro page. It has no behaviour fixes: outside the views, only the window became resizable with a remembered frame. The fork has changed that file a lot since `73b8067` (per-tablet profiles, Low latency at 120 Hz, ADB path, bitrate Max). Porting the layout without the Pro UI needs the owner's go-ahead. |
| 6ec6e31 | 2026-11-24 | docs: changelog — SideScreen Pro is 1.2.1 too | skipped | — | Upstream changelog. |
| 1b956ec | 2026-12-11 | release: 1.3.0 — Wi-Fi through a VPN | adapted | fea1864, af75833 | Took the icon with transparent corners and the port without a thousands separator (also applied to the Server Port field). The Android Wi-Fi fix for a VPN or ad blocker was mostly covered (`WifiBindPolicy`, 34e0302); the retry after a refused connect() was added. The Mac's VPN addresses in the pairing QR were added on top of the fork's own Wi-Fi binding rules. MIT, like every upstream version up to 1.3.0. |
| 102d5fa | 2026-12-11 | license: GPL-3.0 from here on | deferred | — | Upstream is GPL-3.0 after 1.3.0. The fork is MIT. See B11 before taking a later upstream commit. |

## Open upstream PRs

`Head` is the PR head commit when it was last triaged. If the PR's head moves, `scripts/upstream-check.sh` reports it as CHANGED.

| PR | Head | Triaged | Title | Verdict | Fork commit(s) | Notes |
|---|---|---|---|---|---|---|
| #143 | 8dcde3a | 2026-12-23 | fix(android): ask for the panel's fastest refresh rate while streaming | covered | 267022b | The fork's own fix, offered upstream. |
| #142 | 767774d | 2026-12-23 | fix(mac): remap touch coordinates for letterboxed/pillarboxed frames | deferred | — | A real bug here too: `handleTouch` maps the full frame onto the display bounds, so touches land off when the picture has black bars. To port once `ScreenCapture.swift` is free: B12. |
| #141 | 8622b62 | 2026-12-23 | fix(mac): capture every frame of a 120 Hz display | deferred | — | The fork has the same capture values (`minimumFrameInterval` 1/fps, `queueDepth` 4). Being tried in the encoder-delay work: B13. |
| #138 | e94e162 | 2026-12-23 | feat: accept paired tablets over Wi-Fi with no monitor | deferred | — | The setting is a feature. Its host-side fix is covered: the fork already admits a newcomer on the side while a client streams (`stagePendingConnection`). One gap remains in the fork's own probe: B15. |
| #135 | b7150c4 | 2026-12-23 | feat: Restore Pointer Position | deferred | — | Optional feature, off by default: B16. |
| #134 | 1e7ce37 | 2026-12-23 | perf tuning for the Tab S10+ | deferred | — | Eight separate changes. Worth porting: `TCP_QUICKACK` (B14), the tablet-drawn cursor (B17). Low-latency rate control (62c6564) was measured and not taken: B13. Hidden copies of the screen: mostly covered, the fork already stops the checklist in `onStop`; `singleTask` is not set. Not assessed further: newest-frame-only rendering, cursor hiding while typing, blanking while the Mac is locked. |
| #133 | 1082bcd | 2026-12-23 | fix(android): detect stalled wireless sockets, auto-reconnect | covered | — | The fork has a 10 s dead-link watchdog (`LinkLiveness`) and a reconnect loop. |
| #132 | 60b6db3 | 2026-12-23 | feat: wireless congestion control, adaptive FPS | deferred | — | Feature. It caps the frame rate at 30 fps when its controller reaches 4 Mbps or less, against the owner's wish to stay at 120 Hz: B18. |
| #128 | bf630f7 | 2026-12-02 | feat(mac): x264 fallback when there is no hardware H.264 encoder | deferred | — | A feature, not a fix. It loads GPL-2.0 libx264 at runtime, adds a new C target and needs `brew install x264` on the build machine and the user's Mac. It only helps Macs without a hardware H.264 encoder (Hackintosh, some old Intel). Revisit if a user hits it. |
| #127 | e8f6270 | 2026-12-02 | feat(android): support Android 5.1+ (minSdk 22) | deferred | — | Scope decision (minSdk 26 → 22). Its Mac-side `adb reverse --list` workaround matters only for Android < 6 devices. |
| #126 | 24d973e | 2026-12-02 | fix(mac): log VideoToolbox encoder failures | adapted | 96a1e05, 40f3161, 8c7b07b | Per-session budgets on the encoder lock (errors and drops separate). The output callback frees the refcon on error and drop paths too. A rejected submission's refcon is not freed at the call site, because VideoToolbox may still call back. An early release of the encode gate on drops was tried and reverted (backlog B8). |
| #125 | 485765d | 2026-12-02 | fix(mac): auto-start in USB mode waits for a device | adapted | 286d366, 97136c2, 4ba8707 | Polls the status the 2 s refresh already keeps (no `adb` on the main actor). Leaving USB mode, a manual start or turning auto-start off ends the wait. Without adb, auto-start goes ahead after 8 s. If adb hangs, it keeps waiting. |
| #124 | bd5c775 | 2026-12-02 | fix(android): enable MediaTek low-latency decode mode | taken | e936fe9 | Vendor key, ignored by non-MediaTek decoders. Measured only on Android 5.1 MediaTek; not yet verified on API 26–28 MediaTek devices. |
| #122 | 9df27fe | 2026-12-02 | fix(android): bind the wireless socket to WiFi only when the Mac is on its subnet | adapted | b10bee5, fdc6c59, 34e0302 | Taken as is, then extended. Longest prefix wins against VPN routes (`WifiBindPolicy`); a tie goes to WiFi, as the fork always did. A WiFi network without internet counts, the host is resolved once, and if an always-on VPN rejects the bind the socket falls back to default routing. Fixes Macs reached over a VPN (upstream issue #121) and a Mac joined to the tablet's own hotspot. |
| #80 | 42d0451 | 2026-11-11 | fix(mac): select USB devices and show ADB errors | partial | dd193c4 | Device parsing and hints ported; the device picker was not. |
| #68 | 7e43579 | 2026-11-11 | fix: keep the stream alive across keyboard and dark-theme configuration changes | covered | 04e5917 | The fork's `configChanges` includes `keyboard`, `navigation` and `uiMode`. |
| #63 | 4d01dcc | 2026-12-02 | feat(mac): register a HiDPI mode ladder so macOS offers scaling | partial | 9bff37b | The ladder was merged at `0ca505b` (identical to the rebased `645d7df`). **The follow-up `4d01dcc` is deferred and needs a rework** (it follows scaling changed in System Settings mid-stream, fixing letterboxing on off-aspect rungs and a stale desktop size). Ported as is, the review found three problems. (1) It sends display config to a client still in the handshake; it must wait for `connectionReady` and run on the server queue. (2) It triggers `rebuildEncoder`/`restartStream` mid-stream, where a superseded restart can stop the newer stream, the encoder is swapped before capture quiesces, and the CGDisplayStream fallback isn't resized. (3) Type 13 reverts to the configured resolution on reconnect. |
| #58 | 0213caf | 2026-11-11 | feat(android): add responsive landscape settings dialog | taken | 9b69d68 | |
| #51 | 76247b7 | 2026-11-11 | feat(mac): Pen / Draw Mode — single pointer draws instead of scrolling | taken | 0955576 | |
| #46 | fc33837 | 2026-11-11 | fix(mac): release remote drag during touch teardown | taken | 52794a4 | |
| #43 | 7434528 | 2026-12-02 | fix: restore tablet cursor after display sleep/wake | partial | 4fe0ac3 | The cursor/SCStream wake fix is in the fork (upstream #42 port). **Still to port:** `7434528` port-field draft commit (Start could read a stale port; port 0 accepted). Also check `d585b60` (background server teardown): the fork's `StreamingServer.stop()` still drains `frameQueue`/`receiveQueue` on the main thread, but the fork's sender pacing (b6f3701, one frame in flight) may already keep that drain short. Measure before porting. The 2026-11-11 note "unique parts already in" was wrong about these two. Its other commits overlap fork work (ADBLocator, #80 hints) and weren't re-checked line by line. |
| #33 | 2e28c9e | 2026-11-11 | Add stylus pressure, tilt, and hover support | rejected | — | Adds a payload to an existing message type (touch) without advert+ack negotiation, which breaks wire invariant 3. |

## Backlog

Owner decisions and fixes still to port. `scripts/upstream-check.sh` prints the `open` rows. Close a row by setting
its status to `done <fork commit>` or `dropped <reason>`. Keep `|` out of the cells.

| ID | Upstream | Kind | What | Status |
|---|---|---|---|---|
| B1 | f0d9f4a | owner decision | Mac Settings sidebar redesign (upstream 1.2.1), without its SideScreen Pro upsell. | open |
| B2 | #127 e8f6270 | owner decision | Android 5.1+ support (minSdk 26 → 22). | open |
| B3 | #128 bf630f7 | owner decision | x264 fallback for Macs without a hardware H.264 encoder (GPL-2.0 libx264, loaded at runtime). | open |
| B4 | 6aea947 (#85) | owner decision | Demo mode and bundled demo videos. | open |
| B5 | #63 4d01dcc | port, needs rework | Follow scaling changed in System Settings mid-stream. Send config only once `connectionReady`, serialize with `negotiate`, fix the `restartStream` supersede race and the fallback size, keep type 13 live. | open |
| B6 | #43 7434528 | port | Port-field draft commit: Start could read a stale port, and port 0 was accepted. | open |
| B7 | #43 d585b60 | check, then port | Background server teardown. First measure whether the fork's sender pacing already keeps `stop()`'s main-thread drain short. | open |
| B8 | fork (from #126) | fix | Release the encode gate on VideoToolbox drops or errors without waiting 250 ms. Needs per-submission IDs, and an unreadable encoded frame needs a keyframe. | open |
| B9 | fork (found in CI) | check, then fix | On `macos-15-intel`, `testSliderDragWhileStreamingKeepsEncoding` produced no encoded output after the drag on the sync branch (46852014953) and on a `main` baseline with only the runner-selection change (46855212137). The sync run logged repeated `-12902` callbacks after rebuilding at a requested bitrate capped to `Int32.max` bps. Software fallback is a hypothesis. The test is now split: the moderate-bitrate drag (60–99 Mbps) runs whenever VideoToolbox creates a HEVC session, and the extreme-bitrate drag skips when the session does not report hardware acceleration (`VideoEncoder.usesHardwareEncoder`). Still open: on a physical Intel Mac, check whether HEVC keeps producing frames when Settings "Max" (2147 Mbps) is selected during streaming. If it reproduces, isolate the trigger before choosing a bitrate cap or fallback. | open |
| B10 | 1b956ec | owner decision | VPN addresses in the pairing QR, so a tablet on another network connects through Tailscale without typing an address. | done af75833 |
| B11 | 102d5fa | owner decision | Upstream is GPL-3.0 after 1.3.0. Taking the maintainer's later commits would mean releasing the fork under GPL-3.0. Contributor changes are offered under MIT (upstream `CONTRIBUTING.md`), but PR branches cut after 102d5fa (#135, #138, #141, #142) carry the GPL-3.0 tree: port only the contributor's own diff. #132 to #134 are on the MIT tree. | open |
| B12 | #142 767774d | port | Touch mapping for pictures with black bars. Touches `ScreenCapture.swift` and `AppDelegate.swift`. | open |
| B13 | #141 8622b62, #134 62c6564 | measure, then port | Still to measure in the running app: capture every 120 Hz frame (#141: interval 1/(2 x fps), queue depth 6). #134's low-latency rate control and second frame in flight are not taken. Measured 2026-12-24 in an encoder test (2384x1536 HEVC, average ms per frame): low-latency mode is the fastest for typing (9 against 29, and 5.9 against 10.4 Mbps), but in steady motion it takes 13.0 against 10.0 and reaches only 113 fps, and the owner wants 120. A second frame in flight takes 12.5 there, at 115 fps. The fork's encoder keep-warm gives 13.5 for typing on an idle Mac. On a busy one it costs about 1 ms, so it starts only after slow frames. | open |
| B14 | #134 1c71512 | port, then measure on a tablet | `TCP_QUICKACK` on the tablet's socket. adbd holds small writes until the previous one is acknowledged, up to about 40 ms. The PR re-arms after every read. A tester's comment on the PR reports that re-arming after every write as well removed the remaining stalls; try both. | open |
| B15 | #138 e94e162 | check, then fix | The tablet's checklist probe sends type 8, so `admitPendingLoopback` takes it for a client and it can replace a live stream (for example a second tablet on USB). Tell the probe apart from a client, and test with its real bytes. | open |
| B16 | #135 b7150c4 | owner decision | Option to move the pointer back after a touch. | open |
| B17 | #134 8446332, ab92518 | owner decision | Draw the Mac cursor on the tablet instead of in the video. The PR text reports a median of 25.9 ms down to 2.6 ms from the Mac reading the position to the tablet showing it, together with `TCP_QUICKACK` (B14). Adds opt-in message types 19 to 21, so check them against the wire rules. | open |
| B18 | #132 60b6db3 | owner decision | Lower bitrate and frame rate automatically on weak Wi-Fi. | open |

## Review log

Each sync branch is reviewed before it is pushed (runbook step 6).

- **2026-12-02, `sync/upstream-1.2.1`.** Reviewed by codex `gpt-6.2-sol` (high), 9 findings.
  - Fixed: encode-gate stall and refcon leak (40f3161), auto-start wait staying armed after the toggle went off
    (97136c2), VPN routes more specific than the WiFi subnet and a double DNS lookup (fdc6c59), and the
    upstream-check exit codes and SHA matching (3fb3dcc).
  - Ledger corrected for #43.
  - The #63 follow-up was dropped from the branch and deferred; three of the findings were about it.
  - Accepted: a hung adb keeps the USB auto-start waiting.
- **2026-12-02, second pass on the fixes** (codex `gpt-6.2-sol`, high).
  - The early gate release on drops was reverted (8c7b07b → backlog B8).
  - The auto-start toggle is re-checked after the last poll (4ba8707).
  - A rejected WiFi bind falls back to default routing (34e0302).
  - The check script reads an explicit backlog table and maps every setup error to exit 2.
  - Accepted: an equal-prefix VPN route ties to WiFi. That is ambiguous either way and matches the fork's earlier
    behaviour.
- **2026-12-02, final pass** (codex `gpt-6.2-sol`, high).
  - Blocker fixed: freeing the refcon when `VTCompressionSessionEncodeFrame` returns an error could double-free,
    since VideoToolbox may still call back (Chromium and FFmpeg handle this). Only the callback frees it now.
  - The script exits 2 when `upstream/main` is missing after the fetch.
- **2026-12-23, `sync/upstream-1.3.0`** (codex `gpt-6.2-sol`, high), 7 findings, all fixed.
  - The Server Port field still showed a thousands separator.
  - #138's admission fix was wrongly listed as missing from the fork; B15 now covers only the fork's own probe.
  - Licence of PR branches spelled out per PR; claims for #132 and #134 tied to their source.

## Earlier syncs (before `73b8067`)

Synced through upstream `73b8067` (1.1.1, 2026-11-07) on 2026-11-11 (fork 1.2.0, merge `a989965`). Cherry-picks
carry `-x`, so `git log --grep 'cherry picked from'` lists them. Deliberately not taken from 0.11.3..1.1.1:

- Play Store only: upload-key signing / AAB (`0d2797b` #83, partly), Play in-app updates (`4d782ee` #86, R8 part taken),
  in-app review prompt + "Report a problem" link (`2691d68` #98, crash fix taken), Play docs/listing (`0c79609`, `06ea9ac`, `9683d55`).
- Demo mode + bundled videos (`6aea947` #85). Optional, could be taken later.
- Developer ID signing + notarization (`7369399` #104). It needs a paid Apple account; the fork has its own
  self-signed identity instead (`scripts/setup_fork_signing.sh`).
- Upstream's Sparkle feed and key (`7ea10ea` #107). The mechanics were taken, with the fork's own feed and key; the
  About popover was not taken.
- Website (`1fb795c`, `1dfa4fd`, `3d7ae82`, `73b8067`), upstream release chores (`88f5ba1`, `561e982`, `fcddb9e`,
  `977e84a`, `a4d8107`), privacy policy.

## Runbook (humans and agents)

1. **See what's new:** `scripts/upstream-check.sh`. It fetches `upstream/main` **without tags** and prints every
   commit after the sync point and every open PR, marked NEW, CHANGED or triaged. It exits 3 when there is
   something to triage. It then prints the open rows of the Backlog table, which exit 0 doesn't cover.
   - Never fetch upstream tags. Upstream's `1.2.0` / `1.2.1` are different commits from the fork's, and
     `release.yml` fires on numeric tags. The script sets `remote.upstream.tagOpt --no-tags`.
2. **Read each item:** `git show <sha>`, `gh pr view N -R tranvuongquocdat/SideScreen`, `gh pr diff N -R …`.
   Check whether the fork already has it (`git log --grep`, grep the code); the fork has diverged a lot from
   upstream in `SettingsWindow.swift`, `ScreenCapture.swift`, `VideoEncoder.swift` and `AppDelegate.swift`.
3. **Decide by fork policy:**
   - *Take:* bug fixes, crash fixes, diagnostics, and performance changes that don't add latency (lowest input
     lag at ≥ 120 Hz comes first, then picture quality).
   - *Skip:* anything only for the Play Store (AAB, upload key, in-app update/review, `versionCodeOffset`), SideScreen
     Pro marketing or upsell, the website, upstream release chores, Developer ID / notarization, and upstream's
     Sparkle feed or key.
   - *Defer to the owner:* redesigns, large features, licensing changes (GPL), minSdk changes.
   - *Reject:* anything that breaks a wire invariant in `CLAUDE.md`.
4. **Port on a branch** `sync/upstream-<upstream version>`:
   - `git fetch --no-tags upstream pull/N/head:refs/remotes/upstream-pr/N`, then `git cherry-pick -x <sha>`, and
     add ` (upstream #N)` to the subject.
   - For an adapted port: you are the author, add a `Co-authored-by:` trailer for the PR author, write "Adapted from
     upstream PR #N (<sha>)" and list how the port differs.
   - For a partial pick: `git cherry-pick -x -n`, drop the unwanted hunks, and put `(cherry picked from commit <sha>, partial)` in the message.
5. **Verify:**
   - Mac: `swift build`, `swift test` and `swiftlint lint --strict`. Build and test need full Xcode, because the
     Command Line Tools lack the SwiftUI macro plugin and XCTest. On a machine with only the CLT, type-check a
     scratch copy with `@State` replaced by a `typealias LegacyState = SwiftUI.State` shim, and let fork CI run
     the tests. On a Mac with only the Command Line Tools, unzip `portable_swiftlint.zip` from the SwiftLint 0.65.1
     release into a scratch directory. From `MacHost/`, run
     `TOOLCHAIN_DIR=/Library/Developer/CommandLineTools "/path/to/scratch/swiftlint" lint --config .swiftlint.yml --strict`,
     replacing `/path/to/scratch` with the extraction directory. CI installs SwiftLint through Homebrew, so its
     version can differ.
   - Android (JDK 17, e.g. Android Studio's JBR): `./gradlew assembleDebug :app:testDebugUnitTest`, plus ktlint.
6. **Review before pushing:** a separate reviewer reads `main..HEAD`, by default T3 `delegate_task` with provider
   `codex`, model `gpt-6.2-sol`, `reasoningEffort: high`, role `review`.
   - Give it a brief that stands on its own: the branch, the range, the wire invariants and the upstream PR numbers.
   - Ask it to find defects, not to confirm your choices.
   - Fix the findings; small ones yourself. Re-review if a fix is substantial.
7. **Record:**
   - Add or update the rows above (verdict, fork commit, why) and move the `sync-point` marker and the summary line.
   - Update the sync line in `CLAUDE.md` and add user-facing entries under `[Unreleased]` in `CHANGELOG.md`.
8. **Push:**
   - Push the branch by name (`git push origin sync/…`). Never use `--tags` or `--follow-tags`.
   - Don't open a PR on the fork (owner's rule). Run CI on the branch with `gh workflow run <workflow> -R SirRiddle/SideScreen
     --ref <branch>`, then merge it into `main` with a merge commit once it is green.
   - GitHub drops a macOS job that gets no runner within 15 minutes. `release.yml` therefore builds on Intel and
     arm64 at once and publishes one of the two. `build-mac.yml` starts on Intel. `retry-mac-runner.yml` starts a
     dropped run again, up to 8 attempts, and `build-mac.yml` switches between Intel and arm64 on each one. For a
     fixed runner, pass `-f mac_runner=macos-15` (or `macos-15-intel`). The extreme-bitrate slider-drag test skips
     when the session does not report hardware acceleration; the moderate-bitrate drag runs whenever VideoToolbox
     creates a HEVC session (B9).
   - Releasing (`scripts/bump-version.sh`, `scripts/release.sh`) is a separate step for the owner to decide.
