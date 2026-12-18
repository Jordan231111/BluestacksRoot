# Live validation · 18 December 2026

This is runtime evidence for the local release candidate, separate from the earlier connection-only
review and fixture tests. The release decision and remaining environment limits are maintained in
[OUTSTANDING_VALIDATION.md](OUTSTANDING_VALIDATION.md).

## Build and environment

- Rooter SHA-256: `9157c28bf38948152e8a36f4e19b1cf0d021adffce9978ac0cc74ca12873f862`.
- Final diagnostic SHA-256: `06caf1e42e8432be9ce6993c12bade54563ded18d11695dc5e51f890541df18d`.
- BlueStacks `5.22.297.1001`; Windows 10 IoT Enterprise LTSC `19044`; Windows PowerShell
  `5.1.19041.7548`; Eastern Standard Time, UTC−05. All times below use that Windows timezone.
- Fresh guests created through Multi-instance Manager: `Pie64_10` and `Pie64_12` (Android 9),
  `Tiramisu64_11` (Android 13). No personal guest was cloned. The manager did not offer Android 11.
- Original guests: `Pie64`, `Tiramisu64`, `Tiramisu64_7`. Their `.bstk` files were captured before
  installation; all three remained byte-identical through both initial Auto runs.
- The supplied rooter required no implementation changes during these initial runs. Its APK and
  native payloads were unchanged. [The manifest](validation/20261218-distribution-manifest.json)
  records release and component hashes. No rooter recovery copies existed at the start; normal
  backup creation was enabled for these mutating tests.
- Defender services were already disabled. No protection setting was changed. This is **not** an
  antivirus compatibility test; see the [antivirus review](ANTIVIRUS_REVIEW.md).

## Direct results

| Scenario | Evidence |
| --- | --- |
| Android 9 integrated install | The embedded Auto pipeline completed Prep → Data → Clean → Finalize → Verify with exit 0. The harness deliberately discarded the first successful population reply in its extracted test copy; the normal retry recovered. The distribution itself was not modified. |
| Android 9 functional root | Independent `su -c id` returned uid 0; `/system/bin/su` resolved to `./magisk`; `/system/xbin/su` was absent; `magisk -c` reported `31.0-kitsune:MAGISK:R (31000)`; the manager package was installed. |
| Android 9 persistence | Separate player processes `17024 → 13048 → 3424` retained functional root and complete clean bootstrap-hash scans. [Manager after the second cold boot](validation/20261218-Pie64_10-rooted.png) showed both Magisk and App installed as 31.0-kitsune, without an incomplete-environment or abnormal-state dialog. |
| Clean same-master peer | `Pie64_12`, PID 18116, booted while `Pie64_10` remained rooted. Completed shell and package queries showed uid 2000, no `su`, and no manager package on the peer. The rooted target independently retained uid 0, its Magisk symlink and manager. |
| Unmodified Android 9 Auto and rooted peer | `Pie64_12` subsequently completed the unmodified embedded Auto pipeline and 19 live assertions, including root/manager checks, two cold boots (`17540 → 4036 → 668`), foreground UI checks and negative verification/recovery. [Peer manager after cold boot](validation/20261218-Pie64_12-rooted.png). |
| Per-instance undo preserves a rooted peer | Both Pie guests independently proved uid 0, Magisk symlinks and manager packages. After stopping only the peer, the shipped Undo removed root and the manager from `Pie64_10`; a new process independently passed the unroot check. `Pie64_12` then passed 14 verification/UI checks and two more cold boots (`13692 → 14232 → 16244`) while the unrooted target remained running. |
| Actual one-file Android 13 menu | A folder containing only `blueStackRoot.cmd` ran menu option 3. It selected `Tiramisu64_11`, explicitly used the embedded APK, completed every stage and exited 0. Start `10:06:37.149`, end `10:08:27.416`: about 110 seconds. No `tools` directory or external APK was available to this launcher. |
| Android 13 functional root and persistence | Independent checks passed with player lifetimes `18880 → 16244 → 14220`. A known bootstrap-hash fixture made real Verify fail; removing it made Verify pass again. |
| Manager foreground correction | The first Android 13 screenshots showed the notification permission controller over the manager. That was not accepted as finished UI evidence. After selecting Don't allow, the revised harness required MainActivity in the foreground and repeated two cold boots, `14220 → 10076 → 6104`. All three foreground checks passed. [Final manager screen](validation/20261218-Tiramisu64_11-rooted.png) shows Magisk and App version 31000. |
| Negative root verification | Both Android versions rejected a non-executable known-bootstrap-hash fixture in `/data/adb`, returned nonzero with the exact `TRACE:` path, and passed again after verified fixture removal. |
| Android 13 menu undo | Standalone menu option 6 selected `Tiramisu64_11`, removed its managed guest state and manager, and exited 0 (`10:13:22.261–10:13:49.547`). A separate cold boot as PID 908 returned uid 2000, no `su`, and no manager package, with completed command replies. |
| Recovery after a partial installation | On the now-unrooted Android 13 disposable guest, the shipped Prep stage completed and execution deliberately stopped before Data. Both bootstrap flags were 1 and no player remained running. Shipped `Undo -Full` then used the temporary bootstrap to remove guest state and restored the selected master and shared player, exiting 0 at `10:16:25.576`. Both restored hashes matched the independently captured pristine baseline, and the player signature returned to Valid. A cold boot as PID 18644 independently confirmed no root or manager. This was a controlled stage boundary, not a power cut during raw writeback. |

The initial Android 9 harness reported 17 passes, Android 13 verification reported 13, and the
corrected Android 13 UI/persistence repeat reported 14. These are distinct runs with overlapping
checks; they are not added to the automated assertion total.

An additional live UI negative control deliberately opened Android Settings after the manager launch
in a private harness copy. The normal foreground assertion returned nonzero despite a valid PNG and
successful root checks. The first wrapper attempt mishandled expected native stderr under PowerShell's
Stop preference; the corrected wrapper captured and asserted the actual failing exit and activity.

Full restore changes the player shared across Android versions while restoring only the selected
master. It is not an atomic restore of every installed Android image. The other test guests were
stopped during the Android 13 restore; the next Pie Auto run reapplied the required shared player
change before testing that master again. Per-instance undo is the operation used to test peer preservation.

## Automated verification

All suites ran in fresh Windows PowerShell 5.1 processes. Counting the latest run of each suite,
including `Run-Host-Tests.ps1 -LiveDisks`, the three launcher cultures and embedded synchronization,
there were **792 passing assertions, zero failures**. The engine and disposable VHD integration
reported no skipped checks. This includes 24 preflight checks after adding a literal-path regression
for the diagnostic's readable worker command. The native console suite passed 28 checks.
The diagnostic suite passed 45 checks, including recovery after a transport reset, bounded failure,
refusal to reconnect after endpoint ownership changes, and optional permission-denial handling.

Hosted CI exposed a fixture input-encoding difference: .NET Framework's redirected-input writer
prefixed the first menu choice with a UTF-8 BOM. Reproducing that encoding locally reproduced the
failure. The fixture now supplies BOM-free input and restores the previous encoding; the same
14 distribution checks pass with the problematic parent encoding. No runtime artifact changed.

The copied-player equivalence suite operated on temporary copies and passed 24 checks. Its old/new
scanner timing is not a measurement of the current Auto pipeline's speedup. The 110-second Android
13 menu run is a single local measurement, not a cross-version performance claim.

The final `debug.cmd --files-only` batch also ran directly on this host at `10:18:09–10:18:14`,
returning 0 with file, temporary-storage and embedded-payload checks all PASS, zero captured errors
and successful log writing. Live BlueStacks checks were explicitly SKIP in that files-only run.

The full diagnostic then reproduced a post-boot transport reset during `getenforce` at `10:23:03`.
That intermediate build (`b5783582…`) correctly returned 1 and INCOMPLETE, while restarting only
`Pie64_10` (`17724 → 13396`) and preserving the rooted peer's PID 668 and start time. This exposed
a reliability gap: the read-only guest probes did not retry after initial ADB readiness.

The final diagnostic pins PID/start time and port ownership for each guest probe and permits at most
two transport retries. A live repeat returned 0 at `10:27:53`, with six unavailable optional probes
reported as LIMITED, not as successful root verification. A private diagnostic copy then discarded
the first successful `getenforce` reply to exercise recovery. The next attempt encountered a real
transport reset; the third returned `Disabled`, with final exit 0 and zero captured errors at
`10:29:04`. The peer retained PID 16244 and its start time throughout these diagnostic restarts.

## Host signature and integrity observations

| File | Baseline SHA-256 |
| --- | --- |
| `HD-Player.exe` | `04a03d0bca0e69747a83a95cfb25645b049f32e9158d9b43d15b866df2d5fa67` |
| Pie64 master | `95281e6a556bcff2df294ad089920ebd7a07d34fb9f9134434764c5a24809b11` |
| Tiramisu64 master | `fc615c7ad45750cf3d68df0694d39c20d1b824793683201addb4a5adfeb14f34` |

The modified player hash was `115d8e3a8d7300363879f6db33ad65d3c368f5508d81251c0c6ca594e6f54588`.
Direct byte comparison found exactly two changed bytes. The original backup matched the baseline
and retained a valid signature; the modified player reported `HashMismatch`. The program can work
on this host while a signature-enforcing host legitimately refuses that same modified executable.

After the successful Pie installation and isolation tests, `Undo -Full` completed at `10:30:30.669`.
Both master hashes and the player hash matched the baseline, and the player signature was Valid.
A new Pie process (PID 15380) booted from the restored host files and independently confirmed uid 2000,
no `su` and no manager package. All three disposable guests were then removed through Multi-instance
Manager; the original three instances remained registered. The two pristine master recovery copies
and the player recovery copy are retained on this host.
Final cleanup found no running player, private ADB server or mounted master disk. All three original
`.bstk` files were still byte-identical; Defender service state was unchanged.

## Evidence handling

Raw local transcripts, extracted pipeline copies, snapshots, timestamps and helper scripts are in
the ignored `tests/live-shots/20261218/` evidence directory. The committed evidence is restricted to
this report, component hashes and disposable-guest manager screenshots. Host logs and package
inventories are not published. The earlier manager-only screenshots are retained as negative controls.
