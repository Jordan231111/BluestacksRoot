# Defender compatibility

The rooter automatically checks Microsoft Defender before extracting its runtime scripts. When
Defender antivirus is active, it verifies effective exclusion coverage for the exact rooter file and
the dedicated runtime directory. The menu shows whether startup exclusions persist or were skipped.
Opening the menu alone can add the two startup exclusions. The player and disks are checked only
after the selected installation has been resolved and the operation lock acquired. A second copy
refused at that lock leaves its selected targets alone.

Existing effective coverage is reused. Missing path coverage is added with Microsoft's supported
Defender interface and checked using `MpCmdRun -CheckExclusion`. A successful preference write alone
does not allow installation to continue. Verification failures stop the operation before that stage
changes BlueStacks files. A delayed setting update is retried a bounded number of times. Repeated
spellings of a Windows path are checked once per request. Auto checks again before Data, Clean and
Finalize, so an earlier result cannot hide a later policy failure at those boundaries.

Exclusions stay in place after success, errors and process exit. This is deliberate. The rooter
preserves existing exclusions and never replaces the whole list. It does not disable antivirus,
change tamper protection, configure process-wide exceptions, or modify ASR and Controlled Folder
Access policies. A path exclusion can also apply to a replacement file at the same location.
Keep these paths under your control and review exclusions when you stop using a copy.
See [Microsoft's guidance on antivirus exclusions](https://learn.microsoft.com/en-us/defender-endpoint/microsoft-defender-antivirus-exclusions-configure).

## Excluded paths

| Path | Scope |
| --- | --- |
| The running `blueStackRoot.cmd` | That exact file, wherever the user downloaded it |
| `%ProgramData%\BlueStacksRoot\Runtime` | Dedicated directory owned by Administrators, accessible only to Administrators and SYSTEM |
| Resolved `HD-Player.exe` | The exact player used for the selected installation |
| Resolved master `Root.vhd` | The actual system disk shared by that instance's Android version |
| Selected instance's declared data disk | The file named by its `.bstk`, with peer-disk references rejected |
| External Magisk APK used by Auto, Prep or Data | Only the selected file, including a `Magisk*.apk` picked up by the launcher |

The containing Downloads folder, whole TEMP folder, entire BlueStacks installation and unrelated
instances are not added. Temporary session files are still cleaned after normal completion or an
error. The stable, restricted runtime exclusion remains, so repeated runs do not accumulate
exceptions for abandoned temporary folders.

If Defender is absent, stopped with manual or disabled startup, or in passive mode, the rooter
skips Defender preferences. It never starts or disables security services. If Defender is starting,
stopping or unexpectedly stopped despite automatic startup, the rooter retries briefly and then
stops. Normal mode with both service and antivirus enabled still counts as active when real-time
scanning is off. Missing or invalid status flags stop the operation. With both flags enabled,
an ambiguous mode such as EDR Block Mode also stops it.
[Microsoft's mode descriptions](https://learn.microsoft.com/en-us/defender-endpoint/microsoft-defender-antivirus-windows#use-powershell-to-check-the-status-of-microsoft-defender-antivirus)
explain why EDR Block Mode alone cannot establish which antivirus is primary.

This handles Defender antivirus path exclusions. It cannot restore a file quarantined before the
script starts, override a Windows permission denial, or make a modified executable's original vendor
signature valid. Those conditions need the evidence in `debug.cmd` to establish their cause.

## Verification

`tests/Run-Defender-Tests.ps1` uses fixtures and never changes real antivirus preferences. It covers
active/inactive states, unavailable status, effective existing coverage, denied and ignored writes,
delayed updates, verification errors, bounded retries, literal paths, XML mapping and early refusal
before extraction. The distribution tests also isolate their security-setting interactions.

The `Defender compatibility` GitHub workflow uses disposable Windows Server 2022, Server 2025 and
Windows 11 ARM runners. The workflow checks the embedded build once, then each platform runs the
simulations before live testing. The integration job records the initial Defender state, enables
protection and removes only the image's `C:\` and `D:\` exclusions if present. Inherited coverage
of the readiness probe blocks the test. Other path, extension and process exclusions stay in place.

The real integration checks use the harmless EICAR test string, never executed, to require a detected
and removed unexcluded control. They then check exact-file coverage, survival of an excluded control,
detection after removal of that test exception, inherited runtime coverage, preserved existing
settings and unchanged protection state. The actual standalone launcher is exercised twice.
The job holds the operation lock while starting an isolated BlueStacks fixture and compares the
path list before and after refusal. After it releases the lock, the fixture's invalid disk must
fail preflight with the player, disks and configuration byte-identical.
It also checks a forcibly terminated launcher and extracts the actual bundled components. On x64
runners, the bundled debugfs/DLLs and disposable VHD/ext4 operations run under active protection.
The Windows ARM job verifies Defender behavior without advertising native BlueStacks compatibility.

Only disposable hosted CI can run that preparation script. It refuses local and self-hosted machines.
Capability, engine/signature versions, individual results, standalone output and Defender events are
retained as workflow artifacts. These tests establish their reported scenarios. They do not establish
full BlueStacks guest compatibility on Windows ARM or reproduce every enterprise security policy.

## Recorded results for v23.1

The expanded [hosted run](https://github.com/Jordan231111/BluestacksRoot/actions/runs/50348438719)
passed all three platforms with real-time protection enabled and the runner's broad drive exclusions
removed. Windows 11 retained its enabled tamper protection throughout.

| Hosted platform | Live checks | Simulated failure checks | Native scratch storage |
| --- | ---: | ---: | --- |
| Windows Server 2022 x64 | 36 passed | 40 passed | VHD and ext4 install/removal passed |
| Windows Server 2025 x64 | 36 passed | 40 passed | VHD and ext4 install/removal passed |
| Windows 11 Enterprise ARM | 33 passed | 40 passed | Defender-only scope |

The real controls confirmed detection and removal outside the exclusion, preservation inside it,
and detection after the test exemption was removed. The actual standalone rooter kept verified
coverage after normal exit and forced termination. Repeated starts left the exclusion count stable.
The player, selected disks and existing sentinel exclusion were covered while the containing
download/install directories and another instance's data were still outside coverage.

Early runs exposed short-path normalization in test fixtures, Defender service/provider restarts
during definition updates, and delayed application of exclusion changes. Those cases received
corrections and bounded retry coverage before the successful run above. Current runs and artifacts
are available in the [Defender workflow](https://github.com/Jordan231111/BluestacksRoot/actions/workflows/defender.yml).

The final rooter (`b193d21fe917fb9cb9d64735cda6c88300025214382ef1f99aa2197de2e7d5bd`)
also completed a fresh local Android 9 installation on BlueStacks 5.22.297.1001 using the new runtime
directory. `Pie64_13` passed 19 live assertions, including Magisk functionality, manager foreground,
two cold boots (`16052 → 1924 → 18324`) and rejection/recovery of a planted bootstrap-hash fixture.
[The manager screenshot](validation/defender-Pie64_13-rooted.png) records the final rooted state.
This local machine still has Defender disabled. Active antivirus evidence comes from the hosted
jobs above. The first local connection-only version query lost an ADB reply, and an overlapping
attempt was refused by the operation lock before host changes. The subsequent sequential Auto run passed.
Full undo then returned 0 and restored the original master/player SHA-256 values and the player's
valid signature. The release [component manifest](validation/v23.1-distribution-manifest.json)
records the updated rooter and unchanged bundled binaries.
An independent check after booting the restored guest returned uid 2000, no `su`, and no manager
package. The connection-only harness now uses the existing completed-reply retry helper for its
Android version query, which passed on the same guest after the single-reply failures above.
