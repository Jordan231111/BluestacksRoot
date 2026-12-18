# Antivirus and distribution review · 18 December 2026

This records the v23 assessment. Automatic, persistent, verified Defender path exclusions were
subsequently restored at the maintainer's request. Current behavior and active-Defender CI coverage
are documented in [Defender compatibility](DEFENDER_COMPATIBILITY.md).

The single-file build can be made easier to inspect, but a lower detection rate has **not** been
measured. No vendor approval was obtained for this build. This host started with `WinDefend` and
`WdNisSvc` stopped and disabled; `Get-MpComputerStatus` failed. Its live emulator results therefore
do not establish compatibility with active Defender, SmartScreen, Smart App Control or an enterprise
endpoint policy. The review did not change those settings or submit files to third parties.

The [distribution manifest](validation/20261218-distribution-manifest.json) records the exact release
files, decoded payloads, expanded su binaries and individual debugfs archive members. The bundled
Windows executable and DLLs report `NotSigned`. The original player reports `Valid`; the modified
player reports `HashMismatch`. These are measured signature states, not antivirus verdicts.

## Findings applied to this project

| Finding | Practical consequence |
| --- | --- |
| Microsoft's developer guidance recommends transparent behavior, recognizable names, consistent signing identity and vendor review. Packers and concealment can increase false positives. | Keep the embedded PowerShell readable and the binary blocks clearly identified. Do not encrypt, disguise or vary payloads to defeat scanners. [Microsoft guidance](https://www.microsoft.com/en-us/security/blog/2018/08/16/partnering-with-the-industry-to-minimize-false-positives/) |
| Unknown-download reputation, an antivirus classification and a policy/signature block are different outcomes. | Record the actual product, detection name, file and event. An access-denied code, registered antivirus product or missing file does not identify the cause. [Classification criteria](https://learn.microsoft.com/en-us/defender-xdr/criteria), [false-positive investigation](https://learn.microsoft.com/en-us/defender-endpoint/defender-endpoint-false-positives-negatives) |
| The shipped workflow changes the signed `HD-Player.exe` and installs privileged guest components. | The original player signature no longer validates after modification. A signature-enforcing policy can legitimately reject that player. Signing a wrapper cannot restore BlueStacks' signature or certify this behavior as harmless. This is an architectural compatibility limit, not a packaging defect. |
| SmartScreen considers publisher and file reputation. A certificate is not an immediate clearance for a new release. | Preserve a consistent publisher identity if signed distribution is introduced. Do not promise zero prompts or buy an EV certificate on that premise. [Current SmartScreen guidance](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/smartscreen-reputation), [current distribution status](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/distribution-feature-status) |
| Smart App Control checks code that is actually loaded, including dependencies and uninstall paths. | An installer-only scan or signature does not cover extracted `debugfs`/DLLs, scripts, the modified player, or undo. Test the complete workflow on a separate protected Windows host. [Microsoft testing guidance](https://learn.microsoft.com/en-us/windows/apps/develop/smart-app-control/test-your-app-with-smart-app-control) |
| VirusTotal aggregates vendor results and cannot overturn their classifications. | Use the detecting vendor's review channel. A zero-detection report is a dated observation, not a safety guarantee. [VirusTotal guidance](https://docs.virustotal.com/docs/false-positive) |

## Change made

`debug.cmd` now starts its bounded diagnostic workers with a readable `-Command` instead of
`-EncodedCommand`. The command retains literal PowerShell quoting and the existing native argument
quoting. This removes an unnecessary layer of encoding; it does not hide the executed code or change
the work performed. Using `-File` here would require working temporary storage before diagnosing
temporary-storage failures. Regression coverage includes literal apostrophes, shell metacharacters,
subexpressions, Unicode, missing files, locked files, damaged payloads, worker timeouts and cleanup.

The rooter's embedded launcher and orchestrator already use readable source and file-based child
scripts. Existing improvements include four pinned payload hashes, byte-identical rebuild checks,
private per-run extraction directories, bounded subprocesses, exact target ownership checks and
honest failure exits. Those improve integrity and reviewability. They are not evidence that any
vendor's detection rate decreased. The process-scoped execution-policy arguments used by the
file-based workers do not turn off antivirus or AMSI and do not override managed Group Policy.
[PowerShell policy documentation](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_execution_policies?view=powershell-5.1)

Changing the binary payloads, replacing the launcher with an opaque executable, repacking until a
scanner is quiet, removing Mark of the Web, adding exclusions or changing protection settings are
not improvements made by this review. A signed distribution is a possible future packaging project;
it needs a maintained signing identity, signed eligible dependencies and its own complete tests.
It would still have to address the modified third-party player's signature failure.

## Evidence required for a detection review

1. Retain the exact release bytes and SHA-256 for `blueStackRoot.cmd`, `debug.cmd`, decoded APK,
   debugfs archive and executable/DLLs, both embedded su payloads, and the original/modified player.
   Include the source revision, reproducible-build result and the stage that touched the detected file.
2. On a separate host with protections active, record OS, product/engine/signature versions, policy
   state, download source and zone information. Exercise download, launch, extraction, installation,
   two cold boots, verification and undo. Preserve detections and correlated policy events.
3. Review any report against the documented behavior and exact bytes. Distinguish unknown reputation,
   expected hacktool/riskware classification, signature-policy rejection and a suspected misclassification.
4. Submit a suspected false positive to the detecting vendor with source links, hashes, reproduction
   details and a plain description of the player modification and guest root installation. Retain the
   case ID and vendor response, then retest the same bytes after the vendor's update.

Available review routes include [Microsoft's software-developer submission](https://www.microsoft.com/en-us/wdsi/filesubmission),
[Avast's developer program](https://www.avast.com/whitelist-program-registration) and
[Bitdefender's application review procedure](https://www.bitdefender.com/business/support/en/77209-343054-resolving-legitimate-applications-detected-as-threats-by-bitdefender.html).
Avast also requires transparent disclosure of bundled components in its
[clean-software guidelines](https://support.avast.com/avast/en/ww/home/current/solutions/threat-lab-clean-guideline).
These are review routes, not pre-approval. Uploads and vendor correspondence remain separate actions.
