# Outstanding validation · 18 December 2026

This matrix records the v23 live workflow. Later Defender preparation changes and their active
Windows CI tests are tracked in [Defender compatibility](DEFENDER_COMPATIBILITY.md).

**The core live workflow gate is complete for Android 9 and 13 on BlueStacks 5.22.297.1001.**
The v23 release is limited to the evidence below. Android 11, MSI App Player, the reported Windows 11
launch-denial environment and active antivirus compatibility were not validated on this host.

The earlier connection-only assessment is superseded by the
[live installation and recovery report](LIVE_VALIDATION_2026-12-18.md). The
[engineering review](ENGINEERING_REVIEW.md) retains the original issue investigation and fixture
measurements.

## Completed evidence

- **792 automated assertions passed**, zero failures, in Windows PowerShell 5.1. This includes
  reproducible distribution builds, all four payload pins, three launcher cultures, native console
  sizes, exact instance ownership, failure exits and real disposable VHD/VHDX/ext4 integration.
- Fresh `Pie64_10`, `Pie64_12` and `Tiramisu64_11` guests completed the shipped Magisk stages.
  The Android 13 run exercised the actual `.cmd` menu from a folder containing only that file.
- Independent root commands, Magisk version and symlink checks, complete bootstrap scans, manager
  package checks and screenshots established runtime and UI functionality across multiple cold boots.
  The harness now requires MainActivity in the foreground; a notification prompt is insufficient.
- A clean same-master peer remained unrooted. With two rooted Pie guests, undoing one removed its
  root and manager while the other passed two further cold boots with root and manager intact.
- Both Android versions rejected a planted bootstrap-hash fixture and passed again after cleanup.
  A deliberately discarded successful population reply recovered through the normal retry path.
  A real wrong-foreground UI control failed despite working root and a valid screenshot.
- Standalone Android 13 menu undo passed and survived a cold boot. A controlled stop after Prep
  recovered through `Undo -Full`, with original master/player hashes and a valid player signature.
  Full restore after the successful Pie installation also returned 0 and matched both original masters
  and the original player. This does not establish crash-atomic raw disk writes.
- The full diagnostic preserved the peer's PID/start pair while restarting its selected guest.
  A live post-boot ADB reset exposed a missing retry. Final bounded read-only retries passed four
  regressions and a live discarded-reply test, with ownership checked before every reconnect.

Build SHA-256 values and component inventory are in the
[distribution manifest](validation/20261218-distribution-manifest.json). Screenshots and exact
observations are linked from the live report. Raw local logs remain excluded from Git.

## Acceptance matrix

PASS applies only to the stated scope. PARTIAL means some requested conditions remain untested.
SIMULATED describes fixtures, not live evidence. BLOCKED identifies an unavailable environment or
missing report, not a successful result.

| ID | Result | Verified scope and remaining boundary |
| --- | --- | --- |
| V1 Integrated Auto | PASS: Android 9/13 | All stages, correct target, exit 0, independent functional root and manager evidence. Android 11 unavailable. |
| V2 Functionality and persistence | PASS: tested guests | Magisk-only root and manager survive at least two new player lifetimes; complete negative bootstrap scans. Arbitrary third-party application grant/deny combinations were not tested. |
| V3 Per-instance undo and isolation | PASS: tested guests | Actual rooted same-master Pie pair; selected guest unrooted, peer retained root and UI across two cold boots. Android 13 menu undo also independently verified. |
| V4 Partial install and host recovery | PARTIAL | Controlled post-Prep recovery and post-install full restore passed, with independent baseline hashes and boot evidence. Missing/wrong-version/truncated backups and post-Prep error handling have fixtures; arbitrary same-size damaged backup content and power-loss recovery remain open. |
| V5 Writeback, capacity and cleanup | PARTIAL | Real disposable disk attach/carve/writeback, ext4 edits, misleading extensions and cleanup passed. Disk remapping has fixtures. Full media, power cuts, provider eviction and 4 KiB logical-sector hardware remain untested. |
| V6 #39/#41 identity and clocks | PARTIAL; reproduced defect fixed | Hidden WMI command lines and the incorrect winter offset reproduced locally; corrected attribution and repeated diagnostic restarts preserved the peer. Ambiguous DST hours, heavy log rotation, rapid PID reuse and the reporters' exact hosts retain only fixture/limited coverage. |
| V7 #40 launch denial | PARTIAL; issue remains open | Real local execute-deny fixture and native error reporting pass. Windows 11 Home build 26200.9974 with the reported player builds is unavailable; the actual policy/permission cause and resolution are unproven. |
| V8 #21 Android 9 report | BLOCKED: missing symptom | No body, logs or described operation. Successful Pie testing cannot establish what this report refers to. |
| V9 Installation variants | PARTIAL | Installed Android 9/13, fresh clones and shared-master mapping tested. Android 11, MSI, independently installed editions, real relocated directories and other storage environments remain untested live. |
| V10 Windows deployment and antivirus | PARTIAL | Windows 10 administrator workflow, real console sizes, actual file diagnostics and protection-setting preservation tested. Standard-user UAC rejection, managed controls, active Defender, Smart App Control, other Windows builds and physical mixed-DPI monitors remain untested. |
| V11 Concurrency and performance | PARTIAL | Same-session lock contention and ownership checks tested; live peers preserved. Cross-session writers, service restart races, crash during two-file build publication and prolonged pressure remain open. Local timings are not a general speedup claim. |
| V12 Negative verification and replay | PARTIAL | Live bootstrap rejection/recovery, successful population with lost reply, wrong UI foreground and diagnostic reply recovery passed. Other incomplete-inventory and failed-uninstall states remain fixture coverage. |

## Release limits and follow-up

1. **Protected Windows hosts:** test download, extraction, complete installation, cold boots and undo
   under active antivirus and representative execution policies. This host began with Defender services
   disabled. The modified player reports `HashMismatch`; a signature-enforcing block is not inherently
   a false positive. No protection was disabled by this work and no vendor approval is claimed.
   See the [antivirus research and submission procedure](ANTIVIRUS_REVIEW.md).
2. **Additional advertised configurations:** obtain Android 11, MSI and the exact #40 environment
   before claiming this release was validated there. Historical v21 testing on 5.22.265.1013 remains
   historical evidence. #21 needs an actual symptom before it can be closed as fixed.
3. **Recovery limits:** in-place disk writeback is not crash-atomic. Header/size/version checks do not
   prove that arbitrary backup content is pristine. Full restore changes the player shared by Android
   versions but restores only the selected master; it is not a transaction across every installed image.
   Use per-instance undo when preserving other rooted guests. Test low capacity, interruption and
   invalid recovery sets only on isolated storage with independently known preimages.
4. **Concurrency and long-term behavior:** the mutex is session-local. Simultaneous Windows sessions,
   hardware sector geometry, long-running resource pressure and sustained log rotation still need
   separate environments and observations before those properties can be certified.

## Repeat the relevant checks

Run `tests/Check-Embedded-Sync.ps1` and `tests/Run-Distribution-Tests.ps1` on the exact distribution.
For a new disposable guest, use `tests/Run-Live-E2E.ps1 -Instance <internal-name> -RebootCycles 2`.
The default harness mutates shared host files; use normal backups and isolate other instances.
Resolve first-run Android permissions and repeat `-VerifyOnly` if the foreground assertion stops the run.
Use `-Revert` for independent per-instance unroot checks. `-ConnectionOnly` proves connectivity only.

`debug.cmd --files-only` tests files and extraction. The default diagnostic restarts its selected guest.
A LIMITED optional-evidence result is not root certification. Retain exact build hashes, internal
instance names, PID/start pairs, stage transcripts, exit codes and independent after-state; redact
host paths and unrelated app data before sharing.
