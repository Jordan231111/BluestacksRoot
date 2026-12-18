# v23 — More reliable rooting and diagnostics

- Fixes cases where BlueStacks is running but the tool cannot find its ADB connection (#39, #41).
- Better handling of multiple instances, temporary connection drops, and failed operations.
- Clearer troubleshooting logs and stronger checks before changing disks or restoring backups.
- Still one file, with the same bundled Magisk. No antivirus exclusions are added.

Tested the full install, restart, unroot and recovery workflow on **Android 9 and 13** with
**BlueStacks 5.22.297.1001**. Unrooting one instance also preserved root in another. **792 automated checks passed.**

Android 11 was not available for this test. The Windows 11 “Access is denied” issue (#40) remains open,
and antivirus warnings may still occur.

Download **blueStackRoot.cmd** to root. **debug.cmd** is optional for troubleshooting.
The checksum and component-list files are optional verification aids.

[Detailed test results and limits](https://github.com/Jordan231111/BluestacksRoot/blob/v23/docs/OUTSTANDING_VALIDATION.md)
