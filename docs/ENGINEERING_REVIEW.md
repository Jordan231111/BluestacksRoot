# Engineering review · 18 December 2026

**This records the review before the full live follow-up.** The subsequent
[live validation](LIVE_VALIDATION_2026-12-18.md) completed Android 9/13 installation, functionality,
persistence, peer-safe undo and controlled recovery. The current release scope and remaining limits
are in the [validation matrix](OUTSTANDING_VALIDATION.md). Counts and unverified observations below
describe the earlier review, not the final release sign-off.

## Basis and scope

The clean starting checkout, remote main and v22.1 tag all pointed to `606924b`. The [open issue
list](https://github.com/Jordan231111/BluestacksRoot/issues) contained four reports on both checks.
I read the bodies, timelines and all three comments, downloaded both attached logs, and separately
reviewed #32's log and screenshot. No screenshots were attached directly to these four issues.
I checked release asset hashes, earlier reports, the linked Debloat releases, commit history,
maintained PowerShell sources, batch headers, CI, test harnesses and distribution contents.
The archived implementations are historical references. The compiled dependencies received
integrity checks. No new upstream binary audit or independent rebuild of the APK was performed.

The batch header loads the embedded launcher. It extracts the engine and orchestrator, which load
the same HOST source as the optional diagnostic. The engine resolves the layout and disk, the
orchestrator manages the transaction stages, and the diagnostic has its own batch and PowerShell
entry point in `debug.cmd`. Edit maintained sources under `tools/` and the diagnostic body, then
refresh both distributions with `tools/reembed.ps1`. The diagnostic's PROBE block is generated
from the same extraction routines. Neither executable requires the repository at runtime.

## Open issues

### [#21 · Android 9](https://github.com/Jordan231111/BluestacksRoot/issues/21)

**Insufficient evidence. Severity unknown.** There is a title but no body, comments, logs,
specific expectation, version or reproduction steps. No failure stage can be attributed to this
ticket. [#20](https://github.com/Jordan231111/BluestacksRoot/issues/20) describes a Pie launch
denial, and earlier notes cover a separate optional Vector compatibility issue. Neither establishes
the subject of #21. Previous [v21 testing](PRODUCTION_REVIEW.md) and this review's successful
Pie64 connection and manager tests cannot close an unspecified report. Obtain the affected
operation, exact build and instance, expected and observed output, first error, and matching log.
If an optional module is involved, record its version and whether the problem exists without it.

### [#39 · Empty ADB candidates](https://github.com/Jordan231111/BluestacksRoot/issues/39)

**Confirmed software defect in the shared identity path. Probable explanation of this report. High.**
The reporter observed Ready, zero identified players and no candidates. The maintainer requested
evidence and pointed out the peer-device risk. The follow-up supplied the progress line and the
candidate filtering path, with no raw timestamp, process creation time or complete log.
`Boot-And-Wait` requires the listener owner to be a verified process. The process lookup also
uses Player.log, so a zero count alone cannot establish that WMI failed. A blank last diagnostic
was possible before any candidate had been tried.

Using configuration candidates alone would have selected a live peer in this review. At its first
boot the Android 13 test instance advertised status port 5555 while Pie64 owned 5555 and the
test instance actually listened on 5645. A generic BlueStacks property would match both guests.
The ownership filter stays. The revised path records why no endpoint is eligible, checks PID
lifetime, rejects conflicting owners and checks ownership again on reconnection and handoff.
The exact reporter-side cause needs a contemporaneous header, timezone, PID/start pair, WMI
status and port owner. The evidence does not establish a specific regression release.

### [#41 · No target listener](https://github.com/Jordan231111/BluestacksRoot/issues/41)

**Confirmed diagnostic and process-identification defects. Probable shared cause with #39.
Environment-dependent. High.** The [uploaded log](https://github.com/user-attachments/files/36168703/bsr_debug_20261210_143536_712_9004.log)
matches the v22.1 rooter and diagnostic. BlueStacks 5.22.297.1001 on Windows build 26300.10248
had an existing player when the disk probe was skipped. All 52 samples showed a player on 5555
and zero exact matches. The report could establish neither absence of a listener nor the identity
of its owner. There is no evidence the other emulator installations caused this. Eleven repeated
Ready notices at zero seconds came from treating numeric zero as false.

**Controlled reproduction.** After the local updater returned success, Windows showed PID 15000
starting at 08:11:33.052 at UTC−05. Player.log used 08:11:33.138−0400 for that same startup. Its
wall time was correct, but converting the suffix literally placed it almost an hour before creation.
WMI supplied no command line. Both the base and fresh Pie64_8 player had zero matches under
the original Windows PowerShell 5.1 helper despite two distinct listeners. A first diagnostic launch
could use its own PID. Repeating the diagnostic on the running test guest reproduced the incorrect
verdict after 146.96 s. The revised diagnostic identified PID 4272, restarted only that target
as PID 17316, and confirmed Android boot on 5635 in a 23.94 s run. PID 15000 stayed unchanged.
These timings compare a timeout to a successful operation, not two equivalent successful boots.

`Get-BsrPlayerRecordTime` recognizes the other seasonal offset for the local Windows zone.
It rejects invalid or ambiguous wall times, unrelated offsets, future records outside tolerance and
records older than the process start tolerance. This is the same two-second tolerance as before.
The diagnostic now distinguishes failed process creation, a short-lived launch PID, an unverified
target and a verified target with no eligible listener. The submitted log omitted raw header times
and process creation evidence. The local reproduction establishes a common mechanism, not the
reporter's precise clock settings. The [Debloat v1.1.0 notes](https://github.com/Jordan231111/Bluestacks-Debloat/releases/tag/v1.1.0)
also mention stale daylight-saving timestamps. The local measurements were decisive.

### [#40 · Windows launch denial](https://github.com/Jordan231111/BluestacksRoot/issues/40)

**Host incompatibility or operating-system access limitation. Exact cause insufficiently established.
High, with shared-state risk.** The report describes Windows 11 Home and two builds, 5.22.280.1025
and 5.22.166.1003. The posted run on Pie64_2 reached Data after Prep and Windows returned error 5.
The [uploaded log](https://github.com/user-attachments/files/35567490/bsr_debug_20261129_011819_524_8516.log)
identifies a [v22 rooter](https://github.com/Jordan231111/BluestacksRoot/releases/tag/v22) and
[v22.1 diagnostic](https://github.com/Jordan231111/BluestacksRoot/releases/tag/v22.1) by digest.
It instead selected Pie64. The 5.22.166 player was signed and identical to its backup. That launch
also failed with error 5. The read-only disk probe succeeded. No matching enforcement record
identified a responsible policy. Earlier application hangs do not establish the launch cause.

The same symptom occurs in [#32](https://github.com/Jordan231111/BluestacksRoot/issues/32)
and [#20](https://github.com/Jordan231111/BluestacksRoot/issues/20). The [v20 investigation](ISSUES_31_32.md)
separates it from #31's disk-provider failure. The suggestion to compare a Rust tool has no
reported outcome. Changing launchers changes several variables, so that alone could not identify
a language or policy cause. v22.1 changed diagnostic messaging, with the same host launch code.

A temporary execute-deny ACL on a test executable reproduced error 5. The native exception
chain, failing stage, partial-state warning and failed exit are tested. The signed local 5.22.297
player launched normally. This leaves the two reported environments unresolved. Collect the
matching clone, executable digest and signature, precise failure time, launch token context,
effective access and corresponding policy or file-access event. Keep protections enabled.

## Other findings and changes

| Priority | Finding and decision |
| --- | --- |
| Critical | Shutdown used name prefixes across all processes. Offline work now refuses peers and unknown players before stopping anything, checks process creation times, and limits service shutdown to the selected installation. |
| Critical | An elevated diagnostic imported functions from the file being inspected. The new diagnostic parses that input as data and runs its own generated extraction routines with independent payload checks. |
| High | Automatic Defender exclusions could include the download folder and persist after interruption. The launcher no longer writes protection preferences. Existing exclusions are untouched. |
| High | Arbitrary message text could select another clone. Selection now uses structured startup records, honors explicit identifiers and checks declared disk paths. All three code paths share layout discovery and validated port parsing. |
| High | A disk could be renumbered during staging. The engine and orchestrator recheck attachment, partition, size and offset before writing. Multiple ext4 candidates fail closed. Existing invalid backups and obvious version/size mismatches block recovery. A signature or header alone cannot prove a backup is usable. |
| High | A failed action could return success when the user left the menu. Failed actions propagate a nonzero exit until a successful selection. Auto reports its failure stage and warns about partial changes. No unsafe automatic restore of an old shared backup was added. |
| Medium | Repeated WMI queries, repeated reads of the distribution, and reconnects on already healthy transports added work. The diagnostic now uses one identity query per poll. The launcher reuses the original read. Rebuilding all scripts allocates one combined output for the normal CRLF header instead of copying the whole file for each script. |

## Measurements and verification

Windows 10 build 19044, Windows PowerShell 5.1.19041.7548. On a 996,000-byte synthetic
Player.log with 6,000 CRLF records, empty WMI results and a fixed live process fixture,
the median lookup was **93.95 ms before and 1.68 ms after** on the final paired run.
Three warmups and nine timed calls per revision used `Diagnostics.Stopwatch` with a verified
single PID result every time. An earlier pair measured 101.87 and 1.90 ms. The new reader takes
a bounded 2 MiB snapshot and searches from the end, replacing 6,000 pipeline objects and
a full match collection. This measurement excludes real WMI and emulator startup. Total root
installation latency and peak memory were not measured.

| Windows PowerShell checks | Baseline | Final |
| --- | ---: | ---: |
| Embedded sync and standalone distribution | 21 | 26 |
| Launcher in three cultures and native console | 154 | 154 |
| Engine and copied-player equivalence | 59 | 61 |
| Resolver and orchestrator units | 329 | 342 |
| Host including LiveDisks, safety and disposable disk E2E | 96 | 133 |
| Diagnostic, preflight and default batch | 66 | 71 |
| **Total** | **725** | **787** |

Counts use the latest passing run of each suite, excluding reruns and separate live checks.
During review a fixture variable shadowed its data path, a simulated diagnostic contended with a
real operation lock, and a synthetic base name skipped the copied-player comparison. All three
test issues were corrected and rerun. The comparison used a temporary copy of the 33,499,056-byte
player. The historical scanner benchmark measures an earlier optimization. No speedup from
that benchmark is attributed to this change. The shipped APK, DFS, SU and BSRSU blocks are
byte-identical to the starting build, including wrapping, and retain all four pinned digests.
