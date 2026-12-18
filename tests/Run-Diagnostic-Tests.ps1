# Tests the functions shipped in debug.cmd without executing its live workflow.
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'tools\bsr_host.ps1')
$text=[IO.File]::ReadAllText((Join-Path $repo 'debug.cmd'))
$body=$text.Substring($text.IndexOf('#__BSR'+'_DEBUG_PS__'))
$tokens=$null;$parseErrors=$null
$ast=[Management.Automation.Language.Parser]::ParseInput($body,[ref]$tokens,[ref]$parseErrors)
if($parseErrors){throw ($parseErrors.Message -join '; ')}
foreach($name in @('Redact','Compact','Log-Failure','Set-DiagnosticCheck','Adb','State','Probe-RootDisk','Get-ExactPlayers','Get-BsrDiagnosticTargetPort','Get-DiagnosticHash','Test-DiagnosticPlayerLine')){
  $function=$ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)[0]
  if(-not $function){throw "Missing diagnostic function: $name"}
  . ([scriptblock]::Create($function.Extent.Text))
}
$pass=0;$fail=0
function Check($ok,$name){if($ok){$script:pass++;Write-Host "[PASS] $name"}else{$script:fail++;Write-Host "[FAIL] $name"}}
$script:lines=New-Object System.Collections.Generic.List[string]
$script:DiagnosticChecks=[ordered]@{};$script:DiagnosticFailures=0
$script:CaptureGuestErrors=$false;$script:GuestAdbFailures=0
function Log($message,$color){$script:lines.Add((Redact $message))}
function Section($name){Log $name}
$work=Join-Path ([IO.Path]::GetTempPath()) ('bsr_diag_test_'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$originalProfile=$env:USERPROFILE
try {
  $env:USERPROFILE='D:\Profiles\Jane Example'
  foreach($sample in @('C:\Users\Jordan\Downloads\Root.vhd',('c:/users/Zo'+[char]0xeb+' Example/AppData/test'),'C:\\Users\\PERSON~1\\AppData\\test','D:\Profiles\Jane Example\Downloads\file.cmd','d:/profiles/jane example/AppData/file.cmd','C:\Documents and Settings\Jane Example\Temp\a')){
    $redacted=Redact $sample
    Check ($redacted -notmatch 'Jordan|Zo.+Example|PERSON~1|Jane Example' -and $redacted -match 'xxxxx') "mask profile component: $sample"
  }
  $evidence='D:\Games\BlueStacks\Root.vhd Win32=5 HRESULT=0xC03A0014 S-1-5-32-544 127.0.0.1:5556 HD-Player.exe'
  Check ((Redact $evidence) -ceq $evidence) 'preserve technical paths, codes, SID, endpoint and executable'
  Check ((Redact 'D:\Profiles\Jane Examples\different') -eq 'D:\Profiles\Jane Examples\different') 'profile matching respects directory boundary'
  $suffix=' does not exist, or has been filtered by the -Include or -Exclude parameter.'
  Check ((Redact ('An object at the specified path C:\Users\Unknown Person'+$suffix)) -ceq ('An object at the specified path C:\Users\xxxxx'+$suffix)) 'issue #38: preserve the error after an unquoted profile-root path'
  Check ((Redact ('An object at the specified path C:\Users\Unknown Person\AppData\Local\Temp\bsr_su'+$suffix)) -ceq ('An object at the specified path C:\Users\xxxxx\AppData\Local\Temp\bsr_su'+$suffix)) 'issue #38: preserve the full failing payload path and error'
  Check ((Redact 'Cannot find path "C:\Users\Unknown Person" because it does not exist.') -ceq 'Cannot find path "C:\Users\xxxxx" because it does not exist.') 'quoted profile-root diagnostics keep their explanation'
  Check ((Redact ('C:\Users\xxxxx'+$suffix)) -ceq ('C:\Users\xxxxx'+$suffix)) 'redacting an error twice preserves the masked path and explanation'
  Check ((Compact 'D:\Profiles\Jane Example\Downloads\long-file-name.cmd' 27) -notmatch 'Jane') 'redact before truncating output'
  $env:USERPROFILE=$originalProfile

  $hashFile=Join-Path $work 'hash.txt'
  [IO.File]::WriteAllText($hashFile,'abc',(New-Object Text.UTF8Encoding($false)))
  Check ((Get-DiagnosticHash $hashFile) -eq 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad') 'file hashing works without PowerShell module auto-loading'

  try {throw (New-Object ComponentModel.Win32Exception(5,'Denied C:\Users\Secret Person\HD-Player.exe'))} catch {Log-Failure 'launch' $_}
  $errorText=$script:lines -join "`n"
  Check ($errorText -match 'Win32=5' -and $errorText -match 'HRESULT=0x' -and $errorText -notmatch 'Secret Person') 'error report preserves native codes and masks profile names'
  Check ($errorText -match 'source:' -and $errorText -match 'stack:' -and $errorText -match 'position:') 'error report includes command location and call stack'
  $script:lines.Clear()
  try {throw (New-Object IO.IOException('provider missing',[Convert]::ToInt32('C03A0014',16)))} catch {Log-Failure 'mount' $_}
  Check (($script:lines -join "`n") -match 'HRESULT=0xC03A0014') 'retain virtual disk provider HRESULT exactly'

  $listeners=@([pscustomobject]@{Port=5555;PID=10},[pscustomobject]@{Port=5556;PID=20})
  Import-Module Storage -ErrorAction Stop
  Check ((Get-BsrDiagnosticTargetPort $listeners @(20) 5555) -eq 5556) 'stale configured port cannot select a different instance (Storage module loaded)'
  Check (@(Get-BsrDiagnosticTargetPort $listeners @(30) 5555).Count -eq 0) 'no target listener never falls back to another device'
  Check (@(Get-BsrDiagnosticTargetPort $listeners @(10,20) 5555).Count -eq 0) 'ambiguous process identity refuses either port'
  $listeners += [pscustomobject]@{Port=5555;PID=20}
  Check ((Get-BsrDiagnosticTargetPort $listeners @(20) 5555) -eq 5556) 'mixed ownership vetoes preferred port'
  Check (Test-DiagnosticPlayerLine 'PLR Rvc64 [Ready] E: Failed to verify Root.vhd: VERR_ACCESS_DENIED') 'keep original player disk errors'
  Check (-not (Test-DiagnosticPlayerLine 'HCALL Rvc64 [Ready] I: hcallSyncInstalledAppsClbk jsonData=private inventory')) 'exclude unrelated installed-app inventories'
  Check (-not (Test-DiagnosticPlayerLine 'PLR Rvc64 [Ready] I: plrOnCommonCommandHcall name: input data: private text')) 'exclude unrelated input/telemetry payloads'

  & {
    function Get-CimInstance { @() }
    $PlayerLog=Join-Path $work 'Player.log';[IO.File]::WriteAllText($PlayerLog,'fixture')
    $script:launchedPid=$null
    $script:fakeStart=(Get-Date)
    [IO.File]::WriteAllText($PlayerLog,'2020-01-01 10:00:00.000 123 456 PLR Rvc64 [Ready] stale')
    function Get-Process { [pscustomobject]@{Id=123;Name='HD-Player';StartTime=$script:fakeStart} }
    Check (@(Get-ExactPlayers Rvc64).Count -eq 0) 'stale Player.log PID cannot restart a newer process'
    $script:fakeStart=[datetime]'2019-12-31'
    Check (@(Get-ExactPlayers Rvc64).Count -eq 1) 'valid Player.log fallback works when WMI hides command line'
  }

  $disk=Join-Path $work 'Root.vhd'
  $bytes=New-Object byte[] 1024
  [Array]::Copy([Text.Encoding]::ASCII.GetBytes('conectix'),0,$bytes,512,8)
  [IO.File]::WriteAllBytes($disk,$bytes)
  & {
    $script:mounted=0;$script:detached=0;$script:attachFails=$false;$script:inspectFails=$false;$script:detachFails=$false;$script:alreadyAttached=$false;$script:running=$false
    function Get-Process {if($script:running){[pscustomobject]@{Id=1;Name='HD-Player'}}}
    function Get-DiskImage { [pscustomobject]@{Attached=$script:alreadyAttached} }
    function Mount-DiskImage([string]$ImagePath,[string]$StorageType,[string]$Access,[switch]$NoDriveLetter,[switch]$PassThru){
      $script:mounted++
      if($script:attachFails){throw (New-Object ComponentModel.Win32Exception(5))}
      if($StorageType -ne 'VHD' -or $Access -ne 'ReadOnly' -or -not $NoDriveLetter){throw 'unsafe mount options'}
      [pscustomobject]@{ImagePath=$ImagePath;Attached=$true}
    }
    function Get-Disk {if($script:inspectFails){throw 'inspection failure'};[pscustomobject]@{Number=99;Size=1024;PartitionStyle='MBR';IsReadOnly=$true}}
    function Get-Partition { @() }
    function Dismount-DiskImage { $script:detached++;if($script:detachFails){throw 'detach failure'} }
    Check ((Probe-RootDisk $disk) -and $script:mounted -eq 1 -and $script:detached -eq 1) 'probe attaches read-only with explicit format and detaches'
    $script:inspectFails=$true
    Check ((Probe-RootDisk $disk) -and $script:detached -eq 2) 'inspection failure still releases our attachment'
    Check ($script:DiagnosticChecks['Disk attach'] -like 'FAIL*') 'failed disk inspection remains a failure in the final summary'
    $script:inspectFails=$false;$script:detachFails=$true
    Check (-not (Probe-RootDisk $disk)) 'detach failure blocks subsequent player launch'
    $script:detachFails=$false;$script:alreadyAttached=$true;$before=$script:detached
    Check ((Probe-RootDisk $disk) -and $script:detached -eq $before) 'existing attachment is never detached'
    Check ($script:DiagnosticChecks['Disk attach'] -like 'SKIP*') 'skipped attachment is not summarized as a successful test'
    $script:alreadyAttached=$false;$script:running=$true;$before=$script:mounted
    Check ((Probe-RootDisk $disk) -and $script:mounted -eq $before) 'another running player prevents shared-master mount probe'
    $script:running=$false;$script:attachFails=$true;$before=$script:detached
    Check ((Probe-RootDisk $disk) -and $script:detached -eq $before) 'failed attach collects evidence without detaching another image'
  }

  $AdbExe=Join-Path $work 'probe.exe'
  Add-Type -TypeDefinition 'using System; class DiagProbe { static void Main(string[] a) { if(a.Length>0 && a[0]=="hang") {Console.WriteLine("last operation before timeout");Console.Out.Flush();System.Threading.Thread.Sleep(20000);return;} Console.WriteLine(String.Join("|",a)); Console.Error.WriteLine("stderr detail"); } }' -OutputAssembly $AdbExe -OutputType ConsoleApplication
  $argsToEcho=@('space argument','literal"quote','C:\Users\Jane Example\folder\')
  $output=Adb $argsToEcho
  Check ($output.Contains(($argsToEcho -join '|')) -and $output.Contains('stderr detail')) 'native argument quoting and stderr capture round-trip'
  $sw=[Diagnostics.Stopwatch]::StartNew();$output=Adb @('hang')
  Check ($output -match 'timed out' -and $sw.Elapsed.TotalSeconds -lt 12) 'hung ADB process is terminated within the command timeout'
  $timed=Invoke-BsrNative $AdbExe @('hang') 1 -ReturnOnTimeout
  Check ($timed.TimedOut -and $timed.ExitCode -ne 0 -and $timed.Output -match 'last operation before timeout') 'diagnostic timeout preserves partial output and a failing status'
  & {
    function Invoke-BsrNative {[pscustomobject]@{ExitCode=1;Output='error: closed'}}
    $script:CaptureGuestErrors=$true;$script:GuestAdbFailures=0
    [void](Adb @('shell','id'))
    Check ($script:GuestAdbFailures -eq 1) 'failed guest replies are counted independently of initial ADB readiness'
    $script:UnavailableGuestProbes=0
    function Invoke-BsrNative {[pscustomobject]@{ExitCode=127;Output='/system/bin/sh: su: not found'}}
    [void](Adb @('shell','fixture') -OptionalResult 'su: not found')
    Check ($script:GuestAdbFailures -eq 1 -and $script:UnavailableGuestProbes -eq 1) 'a missing optional command is recorded separately'
    function Invoke-BsrNative {[pscustomobject]@{ExitCode=1;Output="su: not found`nerror: closed"}}
    [void](Adb @('shell','fixture') -OptionalResult 'su: not found')
    Check ($script:GuestAdbFailures -eq 2) 'transport failure overrides optional probe output'
    $script:CaptureGuestErrors=$false
  }
  & {
    $script:AdbExitCode=0
    function Adb { "device`r`nstderr noise" }
    Check ((State '127.0.0.1:5555') -eq 'device') 'ADB state parser ignores stderr noise'
  }
  & {
    $script:CaptureGuestErrors=$true;$script:GuestAdbFailures=0;$script:UnavailableGuestProbes=0
    $script:probeCalls=0;$script:reconnectCalls=0;$script:ownerChecks=0
    function Get-ExactPlayers { [pscustomobject]@{Id=4242;StartTime=[datetime]'2026-12-18'} }
    function Assert-BsrEndpointOwner { $script:ownerChecks++ }
    function Start-Sleep { }
    function Invoke-BsrNative($file,$arguments){
      if($arguments[0] -in @('connect','disconnect')){$script:reconnectCalls++;return [pscustomobject]@{ExitCode=0;Output='connected'}}
      $script:probeCalls++
      if($script:probeCalls -eq 1){return [pscustomobject]@{ExitCode=1;Output="error: protocol fault (couldn't read status): Connection reset by peer"}}
      [pscustomobject]@{ExitCode=0;Output='Disabled'}
    }
    $reply=Adb @('-s','127.0.0.1:5599','shell','getenforce')
    Check ($reply -ceq 'Disabled' -and $script:AdbExitCode -eq 0 -and $script:GuestAdbFailures -eq 0 -and $script:probeCalls -eq 2 -and $script:reconnectCalls -eq 2 -and $script:ownerChecks -ge 4) 'transient read-only guest failure recovers on the same verified endpoint'
    $script:probeCalls=0;$script:reconnectCalls=0
    function Invoke-BsrNative($file,$arguments){
      if($arguments[0] -in @('connect','disconnect')){$script:reconnectCalls++;return [pscustomobject]@{ExitCode=0;Output='connected'}}
      $script:probeCalls++;[pscustomobject]@{ExitCode=1;Output='error: closed'}
    }
    [void](Adb @('-s','127.0.0.1:5599','shell','getenforce'))
    Check ($script:probeCalls -eq 3 -and $script:reconnectCalls -eq 4 -and $script:GuestAdbFailures -eq 1 -and $script:AdbExitCode -ne 0) 'persistent transport failures stop after three probes and remain incomplete'
    $script:probeCalls=0;$script:reconnectCalls=0;$script:ownerChecks=0
    function Assert-BsrEndpointOwner {if(++$script:ownerChecks -gt 1){throw 'fixture endpoint changed owner'}}
    $reply=Adb @('-s','127.0.0.1:5599','shell','getenforce')
    Check ($reply -match 'changed owner' -and $script:probeCalls -eq 1 -and $script:reconnectCalls -eq 0 -and $script:GuestAdbFailures -eq 2) 'ownership loss blocks reconnect and records failed guest evidence'
    function Assert-BsrEndpointOwner { }
    $script:probeCalls=0
    function Invoke-BsrNative { $script:probeCalls++;[pscustomobject]@{ExitCode=1;Output='cat: /proc/cmdline: Permission denied'} }
    [void](Adb @('-s','127.0.0.1:5599','shell','cat /proc/cmdline') -OptionalResult '^cat: /proc/cmdline: Permission denied$')
    Check ($script:probeCalls -eq 1 -and $script:UnavailableGuestProbes -eq 1 -and $script:GuestAdbFailures -eq 2) 'optional access denial is not retried or reclassified as a transport error'
    $script:CaptureGuestErrors=$false
  }
} catch {$fail++;Write-Host $_;Write-Host $_.ScriptStackTrace}
finally{
  $env:USERPROFILE=$originalProfile
  $resolved=[IO.Path]::GetFullPath($work)
  $tempRoot=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')+'\'
  if(-not $resolved.StartsWith($tempRoot,[StringComparison]::OrdinalIgnoreCase) -or (Split-Path -Leaf $resolved) -notlike 'bsr_diag_test_*'){throw 'Unsafe diagnostic test cleanup path'}
  Remove-Item -LiteralPath $resolved -Recurse -Force -EA SilentlyContinue
}
Write-Host "RESULT: $pass passed, $fail failed"
exit ([int]($fail -gt 0))
