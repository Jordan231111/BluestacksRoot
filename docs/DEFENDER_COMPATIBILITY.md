# Defender compatibility

The rooter automatically checks Microsoft Defender before extracting its runtime scripts. When
Defender antivirus is active, it verifies effective exclusion coverage for the exact rooter file and
the dedicated runtime directory. Before an installation or undo begins, it also checks the selected
BlueStacks player, shared master disk and instance data disk.

Existing effective coverage is reused. Missing path coverage is added with Microsoft's supported
Defender interface and checked using `MpCmdRun -CheckExclusion`. A successful preference write alone
does not allow installation to continue. Verification failures stop the operation before that stage
changes BlueStacks files. A delayed setting update is retried a bounded number of times.

Exclusions stay in place after success, errors and process exit. This is deliberate. The rooter
preserves existing exclusions and never replaces the whole list. It does not disable antivirus,
change tamper protection, configure process-wide exceptions, or modify ASR and Controlled Folder
Access policies. Other antivirus products need their own supported configuration.

## Excluded paths

| Path | Scope |
| --- | --- |
| The running `blueStackRoot.cmd` | That exact file, wherever the user downloaded it |
| `%ProgramData%\BlueStacksRoot\Runtime` | Dedicated directory owned by Administrators, accessible only to Administrators and SYSTEM |
| Resolved `HD-Player.exe` | The exact player used for the selected installation |
| Resolved master `Root.vhd` | The actual system disk shared by that instance's Android version |
| Selected instance's declared data disk | The file named by its `.bstk`, with peer-disk references rejected |
| An explicitly supplied external Magisk APK | That exact optional input file |

The containing Downloads folder, whole TEMP folder, entire BlueStacks installation and unrelated
instances are not added. Temporary session files are still cleaned after normal completion or an
error. The stable, restricted runtime exclusion remains, so repeated runs do not accumulate
exceptions for abandoned temporary folders.

If Defender is absent, stopped or passive, the rooter reports that it has no verified active Defender
coverage. It does not start or disable security services. A running service whose status cannot be
verified causes a stop. Managed settings that reject or ignore additions also cause a clear stop.

This handles Defender antivirus path exclusions. It cannot restore a file quarantined before the
script starts, override a Windows permission denial, or make a modified executable's original vendor
signature valid. Those conditions need the evidence in `debug.cmd` to establish their cause.

## Verification

`tests/Run-Defender-Tests.ps1` uses fixtures and never changes real antivirus preferences. It covers
active/inactive states, unavailable status, effective existing coverage, denied and ignored writes,
delayed updates, verification errors, bounded retries, literal paths, XML mapping and early refusal
before extraction. The distribution tests also isolate their security-setting interactions.

The `Defender compatibility` GitHub workflow uses disposable Windows Server 2022, Server 2025 and
Windows 11 ARM runners. It captures the actual Defender state before testing. Hosted images can have
scanning disabled and drive-wide exclusions, so the integration job enables protection and removes
those runner-only defaults before exercising the production helper.

The real integration checks use the harmless EICAR test string, never executed, to require a detected
and removed unexcluded control. They then check exact-file coverage, survival of an excluded control,
detection after removal of that test exception, inherited runtime coverage, preserved existing
settings and unchanged protection state. The actual standalone launcher is exercised twice, followed
by a BlueStacks-shaped fixture whose invalid disk must fail before any host modification.
It also checks a forcibly terminated launcher and extracts the actual bundled components. On x64
runners, the bundled debugfs/DLLs and disposable VHD/ext4 operations run under active protection.
The Windows ARM job verifies Defender behavior without advertising native BlueStacks compatibility.

Only disposable hosted CI can run that preparation script. It refuses local and self-hosted machines.
Capability, engine/signature versions, individual results, standalone output and Defender events are
retained as workflow artifacts. These tests establish their reported scenarios. They do not establish
full BlueStacks guest compatibility on Windows ARM or reproduce every enterprise security policy.

## Recorded results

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
