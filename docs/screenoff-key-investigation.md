# Screen-off Prev/Next seek — investigation and findings (2026-12-17)

Status: candidate **20261205** (recovery 20261206) — supersedes 20261203 after
a field-found regression (screen-off physical play/pause dead; see §12).
616/616 tests pass. User reported the 20261203 book seek "seems to work on
first sight"; full hardware acceptance of 20261205 (play/pause, hold,
double-press, folder/music regressions, repeated cold boots) is still pending.
No device staging was performed by the agent in this session; no commit or
push.

This document records the native findings that were expensive to obtain and
are reusable for any future key/HUD/MusicService hook work. Addresses are
module0-relative V1.7.0 flash addresses unless stated otherwise.

## 1. Problem and root cause

Requirement: while a book plays, physical Prev/Next must seek ±10 s instead of
performing the native track/chapter skip, including when the screen is off.
Screen-on locked already worked through the module 27 key-site hook
(`player_controls_key`, 0x0307bc7e → resident `playback_player_key`).

Root cause: the native key decoder `0x03063242` contains a **screen-off
conversion branch at `0x03063b88`**, reached only when the screen-off flag
`0x0300d7d4` == 1 (checked at `0x3063b7c`). It converts the decoded directional
messages into native MusicService commands (the skip/restart machinery) and
**returns 0** via the epilogue at `0x3063c48`. Every message is consumed
internally before any key-site filter or decoder-return epilogue hook can see
it. That is why screen-off skipped tracks while screen-on seek worked.

## 2. The fix

- `playback/hooks/screenoff_key.S`: 4-byte `fb` (b.w) patch at
  `(0, 0x03063b88)`, registered as HOOKS entry `screenoff_key` in
  `tools/playback_layout.py`. The patch overwrites
  `ldr r1,[pc,#196]; subs r0,r4,r1` (stock bytes `31 49 60 1a`).
- `playback/screenoff_key.S`: resident stub `playback_screenoff_key_hook`.
  `r4` holds the decoded message; the native screen-off flag check already
  happened. The stub calls `playback_global_key(r4)` (the same book-only
  filter as the screen-on path). Consumed (r0 == 0) → branch to the native
  cleanup/return-0 path at `0x3063c3c`. Not consumed → reproduce **both**
  overwritten instructions (`movw r1,#4; movt r1,#0x4000` → r1 = 0x40000004,
  then `subs r0,r4,r1`) and resume native at `0x3063b8c`, so all other events
  keep stock behavior. See §12: the first version omitted the `subs` and broke
  screen-off play/pause.
- `playback/player_controls.c`: reverted a working-tree regression that had
  changed the filter gate from `playback_active==1` to truthy. **Sorted-folder
  (active==2) and music playback must keep native Prev/Next track sequencing**;
  only books seek. The test suite encodes this.
- Tests: `tests/test_player_controls_arm.py` gained 5 screen-off Unicorn tests
  (seek directions/phases, consume-without-seek for phases 1/5, native resume
  asserting r4/r1 **and r0 = event-0x40000004**, folder/music pass-through,
  r4 preservation, empty message → cleanup). The harness now resolves
  `playback_player_key`, `playback_player_uninit` and
  `playback_screenoff_key_hook` from `nm` instead of assuming
  `playback_player_key` links first (the refactor added `playback_global_key`
  ahead of it, which silently broke 4 tests).

## 3. Native key pipeline reference map

Message format (used by all filters): `key = msg & 0x0fffffff`,
`phase = msg >> 28`.

Phases observed/used:
- 1: first press (consumed by our filter, no seek)
- 2–4: held/repeat stages (seek on books)
- 5: release (consumed, no seek)
- 6: double-press route (native precedence; bookmark double-Previous);
  passes our filter untouched
- 0: no-key/other; passes through

Keys: 4 and 8 are the directional (Prev/Next) message keys after the
orientation mapping at `0x30639c4` (swaps bits 2/3, i.e. key4 ↔ key8).
Direction mapping in our filter: key 4 → `playback_seek_request(+1)`,
key 8 → `playback_seek_request(-1)`.

Key decoder `0x03063242` (huge function, ~0x3063242..0x3063d00):
- Callers: module0 `0x30531ba`, `0x30589ea`, `0x3058e36`, `0x3060e16`;
  module27 `0x307bc7e` (Now Playing key site — our `player_controls_key` hook).
- Epilogues/returns:
  - `0x30636f2`: returns the macro message (`sl`, popped by `0x30631b2`)
    when one is pending; bypasses the screen-off branch entirely.
  - `0x3063b84`: screen-on return, r0 = decoded message r4.
  - `0x3063c48`: screen-off/consumed return, r0 = 0 (after cleanup at
    `0x3063c3c`).
- Macro popper `0x30631b2`: reads key-state struct fields +2/+3 (countdown
  bytes), +8 (repeat count), +0x1c (mode); emits the constant **0x40008000**
  (literal at pool 0x306353c) or **0x40004000**. These macro messages have
  key values 0x8000/0x4000 and pass all our filters. Module27 dispatches them
  to wake/display handlers (`0x307bdd2`/`0x307be08`: set flag 1, clear 284,
  copy timestamps) — not skip.

RAM structures (from decoder literal pools):
- `0x0300cef0` (pool 0x3063534): key-state struct. Fields seen: +2/+3 macro
  countdowns, +4 display/orientation?, +5, +6 key state (0/1), +7, +8 repeat
  count, +0x10 last-activity, +0x1c mode, +0x20, +0x24 repeat counter
  (cleared past 15 ticks), +0x28 directional repeat counter (codes
  base+counter, capped at 19).
- `0x0300e440` (pool 0x3063538): second state struct (r9); +0xc last message,
  +0x10/+0x14/+0x18 counters, +0x20 used for idle timing.
- `0x0300d144` (pool 0x3063540): tick/time source (r8 = pointer; `ldr [r8]`).
- `0x0300d084`, `0x0300d7d8`: timestamps written on key activity.
- **`0x0300d7d4`: screen-off flag (1 = off)**, set by the idle-timeout
  function `0x30691c4`. Read at `0x3063b7c` (final branch), `0x306335e`
  (directional preamble), `0x3063230` (macro pop), `0x306350`-region checks.
- `0x030080d0`: word whose bit 0 is cleared by the screen-off cleanup at
  `0x3063c3c` (executed on every screen-off consumption).

Bitmaps and helpers:
- Key bitmap array at `0x03007004` (pointer word at 0x305161c). Helpers:
  `0x3051540(id)` test bit, `0x305159a(id)` consume/clear, `0x3051524(id)`
  consume variant. Key ids seen in the decoder: 0, 1, 3, 4, 5, 18, 19, 20, 21.
  Ids 19/20 are handled by a preamble that checks the screen-off flag and
  generates the 0xa5/0xba codes (see §5); their exact physical-button meaning
  was NOT definitively established.
- System event flag bitmap array at **`0x0300dbd8`** (pointer word at
  0x306b0bc). Helpers: `0x306b040(id)` set, `0x306b05c(id)` test (returns
  value), `0x306b082(id)` clear, `0x306b0a0(id)` test. Flag ids seen:
  1, 21, 23, 25, 47, 57, 64, 73, 77, 85, 100, 199, 282, 284, 413,
  437/438/439 (0x1b5–0x1b7), 470/471 (0x1d6/0x1d7).

## 4. Screen-off conversion branch (`0x3063b88`) — command map

Entered only when screen-off == 1. r4 = decoded message. Native handling
(before our hook):

| Message      | Native action                                             |
|--------------|-----------------------------------------------------------|
| 0x40000004   | set flag 437                                              |
| 0x40000008   | set flag 438                                              |
| 0x40000040   | set flag 439                                              |
| 0x20000004 / 0x20000008 (phase2 key4/8) | `0x3080bda(237, 0)` |
| 0x30000004 / 0x30000008 (phase3 key4/8) | `0x3080bda(249, 8000)` / `0x3080bda(250, 8000)` |
| 0x50000004 (phase5 key4) | `0x3082132()` + cmd 238; then state checks may add cmd 237 / cmd 250(1000) |
| 0x50000008 (phase5 key8) | `0x30820ce()` + cmd 238 |
| anything else / no match | fall through to cleanup |

All paths converge at `0x3063c3c`: clear bit 0 of the word at `0x030080d0`,
`movs r0,#0`, epilogue at `0x3063c48` (returns 0 to the decoder's caller).

Our hook replaces the directional phase 2–5 cases with
`playback_seek_request()` + the same cleanup; everything else resumes natively.

## 5. The 0xa5/0xba codes and `0x3067f18` (rejected hook — do not revisit)

- In the decoder preamble (key id 19 at `0x3063352`, key id 20 at
  `0x30633e4`), when the directional key bit is pressed the code
  `counter+0xa5` (id 19) or `counter+0xba` (id 20, counter 0 → plain 0xba,
  counter ≤14 → +0xba) is passed to `0x3067f18`. The counter lives at
  key-state +0x28 and is bounded at 19.
- `0x3067f18` is a 3-instruction wrapper (`movs r2,#0; mov r1,r2;
  b 0x3067e5e`). `0x3067e5e(code, 0, 0)` reads a 16-byte record via
  `0x3067e4e`: `record = *[[0x3068004]] + code*16 + 32`, then does 16-bit
  arithmetic and division/multiplication via `0x3067d46`/`0x3067be0`.
- The same `0x3067e5e` is called directly (bypassing the wrapper) with
  unrelated codes elsewhere in the decoder: `107+counter` (counter ≤5, r1=57,
  r2=6) at `0x3063568`, code 118 at `0x30635b2`, code 70 at `0x3063570`.
- Conclusion: `0x3067f18` is a **table-driven parameter/calibration reader**,
  not a track-skip dispatcher. A hook there (the earlier
  `track_skip_hook_entry` attempt at 0x03067f18) was removed; it also used a
  raw `b.w symbol` which `patches/fw.inc` documents as non-relocatable —
  always use the `fb`/`fbl` macros in hook patches.

## 6. Module 33 / MusicService findings

- Module33 base is **0x3080470** (discovered by locating known instruction
  bytes; module bins in /tmp are not canonical — regenerate per §8).
- Strings: "Audio Start \r\n", "MusicService start ok...", "Audio File Open
  Error", "audio codec open success.", "bps = %d fs = %d bitrate = %d
  time=%dm:%ds %d ms", "MusicInit!!".
- Service dispatcher: `0x3080bda(cmd, arg)` is a thunk → `0x3082524`.
  Commands 236–250 dispatch through a `tbb` table at 0x3082550
  (target = table + 2*byte); 251–257, 269, 272 (→0x30826c2), 273 handled by
  comparison chains. cmd 237 → `0x3081432`: clears two state words, sets a
  0xff byte, logs "Audio Start", calls `load_module(34, 7)` (`0x306b6bc`),
  then reopens/starts audio; logs "Audio File Open Error" on failure. **This
  is the native skip/restart mechanism.**
- Flag polling block at `0x3082d84`: flag 437 set → `0x3080bda(272, 0)` +
  state save; flag 438 set → position checks against 3000 ms thresholds and
  state words [+0x44]/[+0x48] → cmd 237 + set flag 413 + timer(100) +
  `0x3080bda(250, 8000)`, or the `0x3082e84` path (cmd 272 with arg -1).
  This is the consumer of the phase-4 flags set by the screen-off branch.
- Module27's message dispatcher (`0x0307bc76`, the function containing our
  key site) translates messages to flags and service calls: phase2 key4 →
  `0x307c186` (stores [r5+4]=5/7, sets flags 77/73/64), phase2 key8 →
  `0x307c230` (stores [r5+4]=6/8, sets 64, and for "other" modes calls
  `0x3080bda(237,0)` + sets 413). Mode word = halfword at [[0x307c3d8]].

## 7. Dead ends and disproved hypotheses (do not redo)

- **"Minimal screen-off loop / watchdog loop handles buttons directly"**:
  WFI scan across all modules found WFI only in power-management stubs
  (module0 `0x3059a04` wfi/wfe/sev/isb/dsb family; modules 73–82 at base
  0x01000000 = HIFI/audio decoder overlays, their WFI is audio power
  management). No separate screen-off button loop exists; screen-off input
  flows through the normal decoder and the conversion branch of §4.
- **Hooking `0x3067f18`**: rejected (§5).
- **`0x3062854` comparing 0xa5**: unrelated status-byte check (modes
  0x2753/0x234e record readers), not a key consumer.
- **Macro messages (0x40004000/0x40008000) as screen-off skip carriers**:
  they bypass the screen-off branch (returned via `0x30636f2`) and are handled
  by module27 wake/display code. Not skip.
- **Ghidra analysis gap**: the whole key region 0x3063000–0x3066000 (decoder,
  key FSM `0x3065e9a`, timer `0x3065fba`, sampling `0x3065d5c`) reports
  "function not found" in the Ghidra MCP despite valid ARM prologues — Ghidra
  never created functions there (likely pointer/timer-reached code). Raw
  objdump disassembly is the reliable source for this region.

## 8. Tooling and methodology notes

- **Disassembly dumps**: /tmp/opencode/dbg/mtxt/m*.txt (full module
  disassembly) and /tmp/opencode/dbg/mods/m*.bin were ad-hoc session artifacts
  (ephemeral). Regenerate with objdump per module bin, or map addresses with
  `tools/rknano_fw.py` `Image.region(module, address)`.
- **radare2** (6.2.6) works well on raw module bins:
  `r2 -q -a arm -b 16 -m <base> <bin>` then `pd/af/axt`. To discover a module
  base, search the bin for the bytes of a known instruction (e.g. a unique
  thunk) and subtract its address.
- **Ghidra MCP** (builds/tools/run-ghidra-mcp.sh + ghidra-venv) decompiles
  analyzed functions fine but has the key-region gap (§7). Project:
  builds/tools/ghidra-projects/nano_fw (module00, module27 imported).
- **Hook patches**: always use `fb`/`fbl` from patches/fw.inc for branches to
  absolute symbols; raw `b.w symbol` cannot be relocated by ld. `asm2patch.sh`
  links at the patch address and rejects alignment shifts.
- **HOOKS wiring**: `tools/playback_layout.py` HOOKS is the single source of
  truth; patch files for names not listed are silently ignored by the image
  builder. The staged `global_key_return_636f2/63b84/63c48` hook patches and
  the `playback/global_key.S` wrapper are compiled into the payload but
  currently **unregistered** (dead weight, no behavior change). Registering
  them would extend the screen-on filter to the four module0 decoder callers;
  that was deliberately NOT done here (untested on hardware, menu-interaction
  risk unassessed). The `0x3063c48` hook would remain compatible with the new
  stub (consumed path already returns 0). Full inventory with sizes and exact
  cleanup/wiring steps: §14.
- **Test harness lesson**: never hardcode function addresses that depend on
  link order; resolve with `arm-none-eabi-nm`. The refactor adding
  `playback_global_key` ahead of `playback_player_key` broke 4 tests silently
  (entry landed in the wrong function, r0 passed through).

## 9. Preserved feature semantics (regression guards)

- Books (`playback_active==1`): Prev/Next consumed in phases 1–5; seek on
  phases 2–4; key4 → +1, key8 → -1; double-Previous (phase 6) keeps native
  bookmark precedence.
- Sorted folders (`playback_active==2`) and music (`0`): Prev/Next keep native
  track sequencing — the stub and the filter both pass them through. This is
  why the filter gate must stay `==1` and not truthy.
- Screen-on locked seek: unchanged (module 27 key site + filter).
- Other keys, menus, phase 0/6, macro messages: native behavior everywhere.

## 10. Pending hardware acceptance checklist (20261205)

1. Book playing, screen times off: single Prev/Next press → ±10 s seek, no
   track/chapter skip, no audible glitch.
2. **Physical play/pause with screen off toggles pause/resume (the §12
   regression); wired-headset play/pause, volume and screen-wake still work;
   repeat the check in music and sorted-folder playback.**
3. Held Prev/Next with screen off → repeat seeks (phases 2–4), release (phase
   5) consumed without seek; no stuck native state.
4. Double-Previous with screen off → native bookmark route still reachable
   (phase 6 untouched).
5. Music and sorted-folder playback, screen off → Prev/Next still change
   tracks (native order), no seek.
6. Screen-on locked seek regression: still works.
7. Normal (screen-on) playback, menus, and non-book modes: unchanged.
8. First-post-update boot behavior per the standing startup anomaly note
   (observe before any manual reset).

## 11. Current image status

- Candidate: `out/audiobook/NANOV170.IMG` date **20261205**, recovery
  **20261206**. Supersedes 20261203/20261204 (§12 regression). Hook bytes at
  0x03063b88 verified as `35 f0 3c b9` (b.w stub), stock was `31 49 60 1a`.
  Payload within unchanged memory boundaries (build validation enforces).
- Custom SHA256:
  ababf000bcddf53c706d2dc3039af4e09e1816bbed008ee1aa942764c81bbff2
  Recovery SHA256:
  c4787b54b74a4dbe06a10f1f4e66a6a81d660a41aec50aacd57d7d9726055123
- Full suite: 616 tests OK (555.9 s), including 11 in
  tests/test_player_controls_arm.py.
- Installed-on-device version and staging provenance are outside this
  session's records; consult builds/device-check/ evidence and
  docs/device-test-and-restore.md before any device operation. 20261203 must
  not be staged or released.

## 12. Play/pause regression in 20261203 and its fix

Field report on 20261203: screen-off **physical play/pause did nothing**;
book Prev/Next seek worked; wired-headset play/pause, volume and the
screen-on/wake button all worked.

Cause: the 4-byte patch window at 0x3063b88 covers two instructions —
`ldr r1,[pc,#196]` and `subs r0,r4,r1`. The first stub version reproduced only
the literal load (r1 = 0x40000004) and jumped to 0x3063b8c, skipping the
`subs`. The skipped `r0 = r4 - 0x40000004` is dead on the equal/less paths
(it is recomputed at 0x3063b98), but it is **live on the greater-than chain**:
`0x3063bc8` compares that r0 against 4 (→ set flag 438), 0x3c (→ set flag
439), 0x10000000 (→ `0x3082132()` + cmd 238) and 0x10000004 (→ `0x30820ce()`
+ cmd 238). With r0 left at the raw message (playback_global_key's return
value), none matched, so every message above 0x40000004 that the book filter
does not consume fell through to cleanup without its native action.

Affected message class (not consumed by the book filter): 0x40000008 (flag
438), 0x40000040 (flag 439 — the screen-off physical play/pause candidate;
flag 439 is polled by the overlay key service around 0x307954a in the
module13/27 range, exact button mapping not statically confirmed),
0x50000004/0x50000008 (phase-5 release helpers + cmd 238). Messages ≤
0x40000004 were unaffected, which matches the field report: headset
play/pause, volume and wake use different messages/paths and kept working.

Fix: the stub's native path now re-executes `subs r0,r4,r1` before branching
to 0x3063b8c. Tests hardened: the native-resume hook records r0 and every
native case asserts `r0 == (event - 0x40000004) & 0xffffffff`, including the
phase-5 keys in non-book modes.

Lesson (also §8): a patch window's stub must emulate **every** overwritten
instruction and its side effects (registers and flags), and Unicorn resume
assertions must cover all live registers at the resume point — not just the
ones the author remembers. The first version passed its tests because the
native hook only checked r4/r1.

## 13. Why music/folder playback still skips tracks screen-off (by design)

Field-confirmed on 20261205: with the screen off, book Prev/Next seeks while
folder-playback and music-library Prev/Next skip tracks. Both are intended.

- `playback_active` values (playback/session.c): **0** = music library (never
  set by resident code), **1** = book (session.c:206), **2** = sorted folder
  (session.c:80, 190). The screen-off stub and the shared filter consume
  directional messages only for `==1`; music and folder messages pass through
  to the native conversion branch unchanged.
- Native screen-off skip machinery for non-book modes: phase 2 key4/8 →
  cmd 237 ("Audio Start"); phase 4 → flags 437/438 → MusicService poll block
  (0x3082d84) → cmd 272 (relative jump) or cmd 237 + cmd 250(8000) with
  3000 ms position checks; phase 5 → 0x3082132/0x30820ce + cmd 238.
  **cmd 272 is the directional relative-track jump**: dispatcher routes it to
  0x30826c2, which calls `0x3081786(arg)` with the relative offset (arg -1 =
  previous track; the flag-438 early-position path at 0x3082e84 passes -1).
- Stock equivalence: no hook ever altered non-book modes, so this matches
  stock firmware behavior. Sorted-folder track order (P4f) requires native
  prev/next in folders; a universal seek filter would break folder track
  navigation. A working-tree change to a truthy gate was reverted for this
  reason (§2) and two tests now pin the split
  (test_music_and_sorted_folder_events_are_unchanged,
  test_screenoff_music_and_sorted_folder_events_keep_native_track_order).
- Not fully traced (honest gap): the exact direction encoding for the
  direction-agnostic phase-2 cmd 237 call (both key4 and key8 map to
  `0x3080bda(237,0)`); direction likely rides on decoder preamble state
  (key 19/20, 0xa5/0xba table ops) or the MusicService queue/command word
  ([r5+4] stores 5/6/7/8 in the screen-on module-27 handlers). Behavior is
  field-verified correct, so no further static tracing was warranted.

## 14. Dead-code inventory and exact cleanup paths (2026-12-17)

Found via `arm-none-eabi-nm -g --print-size` on `out/playback/playback.elf`
cross-checked with word-boundary greps (`grep -rlw`) over playback/, tools/,
patches/, src/ and tests/. Note: a plain substring grep for `speed_reset`
conflates the dead `speed_reset` with the live `playback_speed_reset` — use
`-w`. Totals: **228 B dead text, 0 B dead BSS**. Payload budget context:
56304 B boundary (0x03092400..0x0309fff0); at the 20261205 build usage was
28008 text + 27952 BSS = 344 B headroom.

### 14.1 PR-introduced (screen-off feature branch) — ~16 B + 3 repo files

- `playback_global_decoder_return` (`playback/global_key.S`, ~16 B at
  0x03098df4 in the 20261205 payload): decoder-return wrapper; its only
  referents are the three unregistered hook patches below.
- `playback/hooks/global_key_return_636f2.S`, `_63b84.S`, `_63c48.S`: 4-byte
  patches for the decoder's return sites (macro return 0x030636f2, screen-on
  return 0x03063b84, screen-off return-0 0x03063c48). Assembled into
  `.patch` artifacts but absent from HOOKS, so never applied to the image.
- The C trampoline `playback_global_key` (2 B, `b player_key_message`) is
  **live** — the registered `screenoff_key` stub calls it. Keep it.
- Cleanup option A (reject the epilogue-filter idea): delete the four files
  above. No code, tool or test references them; only prose mentions exist
  (§8, this section, docs/audiobook-player-controls.md, AGENTS.md, PR #1
  comment). Then rebuild (`make audiobook AUDIOBOOK_DATE=...`) and run the
  full suite. Zero behavior change expected — the code never ran.
- Cleanup option B (wire it): register the three HOOKS entries
  `(0,0x030636f2,4)`, `(0,0x03063b84,4)`, `(0,0x03063c48,4)` with matching
  patch names. This extends screen-on directional filtering to the four
  module0 decoder callers; assess menu-interaction risk and hardware-test
  before shipping. The 0x3063c48 entry stays compatible with the screen-off
  stub (consumed path already returns 0).
- A PR comment documents this for reviewers:
  https://github.com/pkronstrom/echo-nano-audiobooks/pull/1

### 14.2 Pre-existing upstream — 212 B (issue #2, do not fix in this branch)

- `speed_reset` (32 B @ 0x03098608), `speed_packet_init` (84 B @
  0x03098628), `speed_packet_position` (96 B @ 0x0309867c) from
  `experiments/audiobook_speed/speed.c`, compiled into the payload because
  `playback/speed_core.c` does `#include "../experiments/audiobook_speed/speed.c"`.
  Zero firmware references: the firmware uses its own `playback_speed_reset`
  (playback/speed.c) and replaced the packet-positioning approach during the
  P4e integration. The host prototype tests DO use all three
  (experiments/audiobook_speed/test_speed.c) — exclude, never delete.
- No owned statics/BSS: the only file-scope static
  (`speed_test_current_comparisons`) is compiled out when `SPEED_TEST_METRICS`
  is undefined; verified absent from the payload.
- Exact cleanup (upstream issue #2 carries the full write-up): wrap the three
  functions in `#ifndef SPEED_FIRMWARE_MINIMAL ... #endif` in the prototype
  `speed.c` (mirroring the existing `SPEED_TEST_METRICS` guard at speed.c:8)
  and `#define SPEED_FIRMWARE_MINIMAL` at the top of `playback/speed_core.c`
  before the include. Expected: firmware text 28008 → ~27796, headroom 344 →
  ~556 B; host builds and tests unchanged. Verify with `make audiobook` +
  full suite + host prototype test rebuild.
- Upstream issue: https://github.com/pkronstrom/echo-nano-audiobooks/issues/2
- Stale-docs note: root AGENTS.md claims experiments/audiobook_speed/ is
  "NOT linked into firmware" — untrue since the P4e speed integration
  (speed_core.c deliberately links the prototype core). Issue #2 suggests
  correcting it alongside the cleanup.
