<# Real Microsoft Defender checks for disposable GitHub-hosted Windows runners.
   This entry point refuses local machines and self-hosted runners. #>
[CmdletBinding()]
param([switch]$HostedRunner)
$ErrorActionPreference='Stop'
if(-not $HostedRunner -or $env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted'){
    throw 'This test requires an explicitly selected disposable GitHub-hosted runner.'
}
$evidence=Join-Path $env:GITHUB_WORKSPACE 'defender-evidence'
[void][IO.Directory]::CreateDirectory($evidence)
$status=Get-MpComputerStatus -ErrorAction Stop
$capability=[ordered]@{
    ImageOS=$env:ImageOS;ImageVersion=$env:ImageVersion
    Windows=(Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,BuildNumber,OSArchitecture)
    PowerShell=$PSVersionTable.PSVersion.ToString()
    Defender=($status | Select-Object AMServiceEnabled,AntivirusEnabled,RealTimeProtectionEnabled,BehaviorMonitorEnabled,IoavProtectionEnabled,IsTamperProtected,AMRunningMode,AMProductVersion,AMEngineVersion,AntivirusSignatureVersion)
    Service=(Get-Service -Name WinDefend | Select-Object Name,Status,StartType)
    Preferences=(Get-MpPreference | Select-Object ExclusionPath,ExclusionProcess,ExclusionExtension,DisableRealtimeMonitoring,DisableBehaviorMonitoring,DisableIOAVProtection,DisableScriptScanning,DisableLocalAdminMerge)
}
$capability | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $evidence 'capability.json') -Encoding UTF8
$capability | ConvertTo-Json -Depth 6 | Write-Output
