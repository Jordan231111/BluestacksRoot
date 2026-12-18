# v23.1 — Automatic Defender protection restored

- Automatically adds missing Defender exclusions and verifies them before installation starts.
- Reuses existing exclusions and leaves them in place for future runs.
- Covers the script, its private work folder, and the BlueStacks player and disks it uses.
- Stops with a clear message if Defender refuses the required coverage.

Defender stays enabled. The script does not exclude the whole Downloads folder, TEMP folder, or
BlueStacks installation.

Tested with real-time protection enabled on Windows Server 2022, Server 2025 and Windows 11 ARM.
The CI tests cover actual detection, repeated runs, interrupted launches, preserved settings, and
the bundled tools. The Windows 11 test also leaves tamper protection enabled.

Download **blueStackRoot.cmd**. **debug.cmd** remains optional for troubleshooting.

[Test details and limitations](https://github.com/Jordan231111/BluestacksRoot/blob/v23.1/docs/DEFENDER_COMPATIBILITY.md)
