@echo off
setlocal EnableExtensions DisableDelayedExpansion
title BlueStacksRoot Diagnostic
set "SELF=%~f0"
set "BSR_DEBUG_INSTANCE=%~1"
set "BSR_DEBUG_ROOTER=%~2"
set "BSR_DEBUG_HOME=%~dp0"
rem Double-click beside blueStackRoot.cmd for the complete diagnostic report.
rem No arguments needed. Restarts the automatically selected instance; disk probes are read-only.
rem Optional advanced usage: debug.cmd [instance] [path-to-blueStackRoot.cmd]
rem Optional limited check: debug.cmd --files-only [path-to-blueStackRoot.cmd] (no restart or elevation)
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; $filesOnly=$env:BSR_DEBUG_INSTANCE -eq '--files-only'; if($env:BSR_DEBUG_INSTANCE -and -not $filesOnly -and $env:BSR_DEBUG_INSTANCE -cnotmatch '^[A-Za-z0-9_]+$'){throw 'Invalid instance name.'}; $admin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator); if(-not $admin -and -not $filesOnly){$a='';if($env:BSR_DEBUG_INSTANCE){$a=$env:BSR_DEBUG_INSTANCE};if($env:BSR_DEBUG_ROOTER){$a+=' '+[char]34+$env:BSR_DEBUG_ROOTER+[char]34};if($a){Start-Process -FilePath $env:SELF -ArgumentList $a -Verb RunAs -ErrorAction Stop}else{Start-Process -FilePath $env:SELF -Verb RunAs -ErrorAction Stop};exit 3010}; $t=[IO.File]::ReadAllText($env:SELF); $i=$t.IndexOf('#__BSR'+'_DEBUG_PS__'); if($i -lt 0){throw 'Diagnostic marker missing.'}; & ([scriptblock]::Create($t.Substring($i))) -Instance $env:BSR_DEBUG_INSTANCE -FilesOnly:$filesOnly -RooterPath $env:BSR_DEBUG_ROOTER"
set "BSR_DEBUG_RC=%errorlevel%"
if "%BSR_DEBUG_RC%"=="3010" exit /b 0
echo.
echo Done. Use the Full log path printed above when reporting the problem.
pause
endlocal & exit /b %BSR_DEBUG_RC%

#__BSR_DEBUG_PS__
param([string]$Instance, [switch]$FilesOnly, [string]$RooterPath, [string]$LogDirectory,
      [ValidateSet('','File','Temp','Payload')][string]$ProbeMode='', [string]$ProbePath, [string]$ProbeScratch)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)

$hostText = [IO.File]::ReadAllText($env:SELF)
$hostStart = $hostText.IndexOf('__BSR_HOST_' + 'BEGIN__')
$hostStop = $hostText.IndexOf('__BSR_HOST_' + 'END__')
if ($hostStart -lt 0 -or $hostStop -le $hostStart) { throw 'Diagnostic HOST helpers are missing; download the complete debug.cmd.' }
$hostStart = $hostText.IndexOf([char]10, $hostStart) + 1
. ([scriptblock]::Create($hostText.Substring($hostStart, $hostStop - $hostStart)))

# ----------------------------- logging / redaction -----------------------------
function Redact($v){ Redact-UserPath $v }
$script:DiagnosticFailures=0
$script:DiagnosticChecks=[ordered]@{}
$script:LogWriteFailed=$false
$script:CaptureGuestErrors=$false;$script:GuestAdbFailures=0;$script:UnavailableGuestProbes=0
function New-DiagnosticLog([string[]]$Directories){
  $name='bsr_debug_'+(Get-Date -Format 'yyyyMMdd_HHmmss_fff')+'_'+$PID+'.log'
  foreach($directory in $Directories){
    if(-not $directory){continue}
    try{
      [void][IO.Directory]::CreateDirectory($directory)
      $path=Join-Path $directory $name
      [IO.File]::WriteAllText($path,'',(New-Object Text.UTF8Encoding($true)))
      return $path
    }catch{Write-Host (Redact "Log destination unavailable: $directory; $($_.Exception.Message)") -ForegroundColor Yellow}
  }
  throw 'No diagnostic log destination is writable.'
}
$LogFile=''
if(-not $ProbeMode){
  $local=[Environment]::GetFolderPath('LocalApplicationData')
  $directories=@($(if($local){Join-Path $local 'BlueStacksRoot\Logs'}),$env:TEMP,[Environment]::GetFolderPath('Desktop'))
  if($LogDirectory){$directories=@($LogDirectory)}
  $LogFile=New-DiagnosticLog $directories
}
function Log($m,$c='Gray'){
  $line = ('{0:HH:mm:ss.fff}  {1}' -f (Get-Date), (Redact $m))
  if($ProbeMode){[Console]::WriteLine($line)}else{try { Write-Host $line -ForegroundColor $c } catch { Write-Host $line }}
  if($LogFile){
    try { [IO.File]::AppendAllText($LogFile,$line+[Environment]::NewLine,(New-Object Text.UTF8Encoding($false))) }
    catch {
      if(-not $script:LogWriteFailed){Write-Host (Redact "[!] Log write failed: $LogFile; $($_.Exception.Message). Remaining output is also shown in this console.") -ForegroundColor Red}
      $script:LogWriteFailed=$true
    }
  }
}
function Section($t){ Log ''; Log ('==================== ' + $t + ' ====================') Cyan }
function Compact($s,[int]$max=100){ if($null -eq $s){ return '' }; $x = (((Redact $s) -replace "`r?`n",' | ').Trim()); if($x.Length -gt $max){ $x.Substring(0,$max-3)+'...' } else { $x } }

function Log-Failure($stage,$failure){
  $script:DiagnosticFailures++
  Log "[!] $stage" Yellow
  Log "category=$($failure.CategoryInfo.Category); id=$($failure.FullyQualifiedErrorId)"
  if($null -ne $failure.TargetObject){Log "target: $(Compact ([string]$failure.TargetObject) 1500)"}
  if($failure.InvocationInfo){
    Log "source: $($failure.InvocationInfo.ScriptName):$($failure.InvocationInfo.ScriptLineNumber); command=$($failure.InvocationInfo.MyCommand.Name)"
    if($failure.InvocationInfo.PositionMessage){Log "position: $(Compact $failure.InvocationInfo.PositionMessage 2000)"}
  }
  if($failure.ScriptStackTrace){Log "stack: $(Compact $failure.ScriptStackTrace 2500)"}
  $e=$failure.Exception
  for($i=0;$e -and $i -lt 6;$i++){
    $hr=[BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$e.HResult),0)
    $native=if($e -is [ComponentModel.Win32Exception]){$e.NativeErrorCode}else{'n/a'}
    Log ("exception[{0}] {1}; HRESULT=0x{2:X8}; Win32={3}; {4}" -f $i,$e.GetType().FullName,$hr,$native,$e.Message)
    $e=$e.InnerException
  }
  if($failure.ErrorDetails){Log "details: $($failure.ErrorDetails.Message)"}
}

function Set-DiagnosticCheck($name,$status,$detail){
  $script:DiagnosticChecks[$name]="$status - $detail"
  Log "[$status] $name : $detail"
}
function Report-DiagnosticSummary {
  Section 'DIAGNOSTIC SUMMARY'
  foreach($name in $script:DiagnosticChecks.Keys){Log "$name : $($script:DiagnosticChecks[$name])"}
  Log "Captured errors=$script:DiagnosticFailures; logWriteFailed=$script:LogWriteFailed"
  Log 'ADB readiness only describes the emulator connection. It does not verify rooter payload preparation or a completed root installation.'
  Log "Full log: $LogFile" Cyan
}

function Report-PolicyEvents {
  Section 'RELATED WINDOWS EVENTS (last hour, bounded search)'
  foreach($channel in @('Microsoft-Windows-CodeIntegrity/Operational','Microsoft-Windows-AppLocker/EXE and DLL','Microsoft-Windows-Windows Defender/Operational','Application')){
    try{
      $all=@(Get-WinEvent -FilterHashtable @{LogName=$channel;StartTime=(Get-Date).AddHours(-1)} -MaxEvents 200 -ErrorAction Stop)
      $related=@($all | Where-Object {$_.Message -match '(?i)HD-Player\.exe|HD-Adb\.exe|Root\.vhd|BlueStacks|bsr_(engine|magisk|work)'} | Select-Object -First 10)
      Log "$channel : scanned=$($all.Count); matched=$($related.Count); scanLimit=200; reportLimit=10"
      foreach($event in $related){Log "event=$($event.Id); record=$($event.RecordId); time=$($event.TimeCreated.ToString('s')); level=$($event.LevelDisplayName); $(Compact $event.Message 2500)"}
    }catch{Log "$channel : unavailable or no matching events; $(Compact $_.Exception.Message 300)"}
  }
  Log 'An empty, disabled, or unavailable event log does not prove that a security policy allowed the launch.'
}

function Get-DiagnosticHash([string]$path){ Get-BsrFileHash $path }

function Get-DiagnosticPathFlags([long]$Attributes){
  # Values from WinNT.h; .NET Framework does not name all Cloud Files flags.
  # 0x40000 is EA for GetFileAttributes (RECALL_ON_OPEN only in enumeration).
  [pscustomobject]@{
    ReparsePoint=[bool]($Attributes -band 0x400)
    Offline=[bool]($Attributes -band 0x1000)
    Pinned=[bool]($Attributes -band 0x80000)
    Unpinned=[bool]($Attributes -band 0x100000)
    RecallOnDataAccess=[bool]($Attributes -band 0x400000)
  }
}
function Get-DiagnosticSyncRoot([string]$Path){
  if(-not $Path){return ''}
  $full=[IO.Path]::GetFullPath($Path).TrimEnd('\','/')
  foreach($name in @('OneDrive','OneDriveConsumer','OneDriveCommercial')){
    $root=[Environment]::GetEnvironmentVariable($name)
    if(-not $root){continue}
    $root=[IO.Path]::GetFullPath($root).TrimEnd('\','/')
    if($full.Equals($root,[StringComparison]::OrdinalIgnoreCase) -or $full.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)){return $name}
  }
  return ''
}
function Report-DiagnosticPath([string]$label,[string]$path){
  if(-not $path){Log "$label : not set";return}
  Log "$label : $path; chars=$($path.Length); OneDriveRoot=$(Get-DiagnosticSyncRoot $path); shortNameComponent=$([bool]($path -match '~[0-9]'))"
  try{
    $attributes=[IO.File]::GetAttributes($path)
    $flags=Get-DiagnosticPathFlags ([long]$attributes)
    Log ("attributes=0x{0:X8} ({1}); reparse={2}; offline={3}; pinned={4}; unpinned={5}; recallOnDataAccess={6}" -f [long]$attributes,$attributes,$flags.ReparsePoint,$flags.Offline,$flags.Pinned,$flags.Unpinned,$flags.RecallOnDataAccess)
    if(-not ($attributes -band [IO.FileAttributes]::Directory)){
      $file=New-Object IO.FileInfo $path
      Log "bytes=$($file.Length); modifiedUtc=$($file.LastWriteTimeUtc.ToString('o'))"
    }
    if($flags.Offline -or $flags.RecallOnDataAccess){Log 'Content may require retrieval from a storage provider. The read probe below tests availability; no pin or sync settings are changed.'}
  }catch{Log-Failure "$label metadata" $_}
}
function Get-DiagnosticBlock([string]$text,[string]$name){
  $begin='__BSR_'+$name+'_BEGIN__';$end='__BSR_'+$name+'_END__'
  $starts=[regex]::Matches($text,'(?m)^'+[regex]::Escape($begin)+'\r?$')
  $ends=[regex]::Matches($text,'(?m)^'+[regex]::Escape($end)+'\r?$')
  if($starts.Count -ne 1 -or $ends.Count -ne 1 -or $ends[0].Index -le $starts[0].Index){throw "Missing, duplicate or incomplete $name block."}
  $start=$text.IndexOf([char]10,$starts[0].Index)+1
  $text.Substring($start,$ends[0].Index-$start)
}
function Remove-DiagnosticScratch([string]$path,[string]$parent){
  $full=[IO.Path]::GetFullPath($path)
  $root=[IO.Path]::GetFullPath($parent).TrimEnd('\','/')+'\'
  if(-not $full.StartsWith($root,[StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetFileName($full) -cnotmatch '^bsr_diag_probe_[a-f0-9]{32}$'){throw "Unsafe diagnostic cleanup path: $full"}
  if([IO.Directory]::Exists($full)){Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop}
}
function Invoke-DiagnosticTempProbe([string]$root,[string]$scratch=''){
  Report-DiagnosticPath 'Temp root' $root
  if(-not $root -or -not [IO.Directory]::Exists($root)){throw 'The configured temporary directory is absent or inaccessible.'}
  if(-not $scratch){$scratch=Join-Path $root ('bsr_diag_probe_'+[guid]::NewGuid().ToString('N'))}
  $step='create directory'
  try{
    New-Item -Path $scratch -ItemType Directory -Force -ErrorAction Stop | Out-Null
    $path=Join-Path $scratch 'probe [1].bin'
    $step='write';[IO.File]::WriteAllBytes($path,[byte[]](1,2,3,4))
    $step='provider lookup';$file=Get-Item -LiteralPath $path -ErrorAction Stop
    if($file.Length -ne 4){throw 'Temporary file size changed after writing.'}
    $step='read';$bytes=[IO.File]::ReadAllBytes($path)
    if([BitConverter]::ToString($bytes) -cne '01-02-03-04'){throw 'Temporary file content changed after writing.'}
    $step='rename';$renamed=Join-Path $scratch 'renamed.bin';[IO.File]::Move($path,$renamed)
    $step='delete';Remove-Item -LiteralPath $renamed -Force -ErrorAction Stop
    Log 'TEMP create/write/provider lookup/read/rename/delete: PASS'
    $step='PowerShell script launch';$scriptPath=Join-Path $scratch 'script [1].ps1'
    [IO.File]::WriteAllText($scriptPath,"[Console]::WriteLine('BSR_TEMP_SCRIPT_OK')",(New-Object Text.UTF8Encoding($true)))
    $result=Invoke-BsrNative 'powershell.exe' @('-NoProfile','-ExecutionPolicy','Bypass','-File',$scriptPath) 10
    if($result.ExitCode -ne 0 -or $result.Output.Trim() -cne 'BSR_TEMP_SCRIPT_OK'){throw "Temporary PowerShell script failed (exit=$($result.ExitCode)): $($result.Output)"}
    Log 'TEMP PowerShell -File launch: PASS'
  }catch{Log-Failure "TEMP $step (scratch=$scratch)" $_;throw}
  finally{Remove-DiagnosticScratch $scratch $root}
}
function Invoke-DiagnosticPayloadProbe([string]$path,[string]$scratch=''){
  Report-DiagnosticPath 'Rooter before read' $path
  # Bound both memory and the total child process lifetime. A cloud provider can
  # stall reads; the parent retains metadata already printed before the timeout.
  $file=New-Object IO.FileInfo $path
  if($file.Length -gt 128MB){throw 'Rooter exceeds the 128 MB diagnostic read limit.'}
  $bytes=[IO.File]::ReadAllBytes($path)
  Log "Rooter read: PASS; bytes=$($bytes.Length); SHA256=$(Get-BsrBytesHash $bytes)"
  $text=[Text.Encoding]::UTF8.GetString($bytes)
  foreach($name in @('ENGINE','MAGISK','HOST','LAUNCHER')){
    if($name -eq 'LAUNCHER' -and -not [regex]::IsMatch($text,'(?m)^__BSR_LAUNCHER_BEGIN__\r?$')){Log 'LAUNCHER block absent (older batch-menu build); continuing payload checks.';continue}
    $code=Get-DiagnosticBlock $text $name
    $tokens=$null;$errors=$null
    $parsed=[Management.Automation.Language.Parser]::ParseInput($code,[ref]$tokens,[ref]$errors)
    if($errors){throw "$name script parse error: $($errors[0].Message) at line $($errors[0].Extent.StartLineNumber)"}
    Log "$name script: parses; SHA256=$(Get-BsrBytesHash ([Text.Encoding]::UTF8.GetBytes($code)))"
  }
  # This adjacent .cmd may be damaged or untrusted. Only the extraction
  # routines bundled in this diagnostic can run in the elevated worker.
  $probe=Get-DiagnosticBlock $hostText 'PROBE'
  . ([scriptblock]::Create($probe))
  Log 'Payload source: trusted diagnostic extraction routines. Rooter scripts are parsed, never executed.'
  $root=$env:TEMP
  if(-not $root -or -not [IO.Directory]::Exists($root)){throw 'The rooter TEMP directory is absent or inaccessible.'}
  if(-not $scratch){$scratch=Join-Path $root ('bsr_diag_probe_'+[guid]::NewGuid().ToString('N'))}
  [void][IO.Directory]::CreateDirectory($scratch)
  $oldTemp=$env:TEMP;$oldTmp=$env:TMP
  try{
    $env:TEMP=$scratch;$env:TMP=$scratch
    $SelfCmd=$path;$Here=$scratch
    $script:WorkDir=Join-Path $scratch 'bsr_work\session'
    $script:MagiskApk=$null;$script:BsrSu=$null;$script:Debugfs=$null
    $script:SelfCmdTextCache=@{};$script:SelfCmdTextCache[$path]=$text;$script:SelfReadCount=0
    function Say($m,$c='Gray'){Log $m $c}
    Log "Isolated extraction under $scratch. Existing rooter caches and BlueStacks files are untouched."
    Log 'Scope: embedded payloads. External APK overrides and existing cache contents are not validated by this probe.'
    foreach($name in @('Ensure-MagiskApk','Ensure-BsrSu','Ensure-Debugfs')){
      $timer=[Diagnostics.Stopwatch]::StartNew()
      Log "BEGIN $name"
      try{
        & $name
        if($name -eq 'Ensure-Debugfs'){
          $tool=Invoke-BsrNative $script:Debugfs @('-V') 10
          if($tool.ExitCode){throw "debugfs executable/DLL check failed (exit=$($tool.ExitCode)): $($tool.Output)"}
          Log "debugfs executable/DLL check: $($tool.Output)"
        }
        Log "PASS $name; elapsedMs=$($timer.ElapsedMilliseconds)"
      }
      catch{Log-Failure "Payload preparation: $name" $_}
    }
    if($script:DiagnosticFailures -eq 0){
      foreach($payload in @($script:MagiskApk,$script:BsrSu,$script:Debugfs)){
        Log "prepared file=$payload; bytes=$((Get-Item -LiteralPath $payload -Force).Length); SHA256=$(Get-DiagnosticHash $payload)"
      }
    }
  }finally{
    $env:TEMP=$oldTemp;$env:TMP=$oldTmp
    Remove-DiagnosticScratch $scratch $root
  }
}
function Invoke-DiagnosticWorker([string]$mode,[string]$path,[int]$TimeoutSec=45){
  # Keep the worker command readable for inspection and security tools. Values
  # remain PowerShell single-quoted data; Invoke-BsrNative preserves the whole
  # command as one native argument without passing it through cmd.exe. A -File
  # bootstrap would depend on the temporary storage this worker must diagnose.
  function Literal([string]$s){"'"+$s.Replace("'","''")+"'"}
  $scratch='';$root=''
  if($mode -in @('Temp','Payload')){
    $root=if($mode -eq 'Temp'){$path}else{$env:TEMP}
    if($root){$scratch=Join-Path $root ('bsr_diag_probe_'+[guid]::NewGuid().ToString('N'))}
  }
  $command='$ErrorActionPreference=''Stop''; $ProgressPreference=''SilentlyContinue''; try { $env:SELF='+(Literal $env:SELF)+'; $t=[IO.File]::ReadAllText($env:SELF); $i=$t.IndexOf(''#__BSR''+''_DEBUG_PS__''); & ([scriptblock]::Create($t.Substring($i))) -ProbeMode '+(Literal $mode)+' -ProbePath '+(Literal $path)
  if($scratch){$command+=' -ProbeScratch '+(Literal $scratch)}
  $command+=' } catch { [Console]::Error.WriteLine(''Worker bootstrap failed: ''+$_.Exception.ToString()); exit 1 }'
  try{
    $result=Invoke-BsrNative 'powershell.exe' @('-NoProfile','-OutputFormat','Text','-Command',$command) $TimeoutSec -ReturnOnTimeout
    foreach($line in ($result.Output -split '\r?\n')){if($line){Log $line}}
    if($result.TimedOut){Log "[!] $mode probe timed out after ${TimeoutSec}s for $path. Partial output above identifies the last operation reached." Yellow}
  }finally{
    # The worker's finally cannot run after a timeout kills it. The parent knows
    # its exact scratch path and removes only that directory, never old caches.
    if($scratch){Remove-DiagnosticScratch $scratch $root}
  }
  $result.ExitCode
}
function Report-FileContext([string]$rooter){
  Section 'SCRIPT, CLOUD STORAGE AND TEMP PATHS'
  Log "diagnostic=$env:SELF; rooter=$rooter; workingDirectory=$((Get-Location).Path)"
  Log "culture=$([Globalization.CultureInfo]::CurrentCulture.Name); uiCulture=$([Globalization.CultureInfo]::CurrentUICulture.Name); languageMode=$($ExecutionContext.SessionState.LanguageMode); process64bit=$([Environment]::Is64BitProcess)"
  Log "Legacy resolver regex accepts BSR_INSTALL=$([bool]('BSR_INSTALL=test' -match '^(BSR_[A-Z]+)=(.*)$')); case-sensitive=$([bool]('BSR_INSTALL=test' -cmatch '^(BSR_[A-Z]+)=(.*)$'))"
  Log "Desktop=$([Environment]::GetFolderPath('Desktop')); LocalAppData=$([Environment]::GetFolderPath('LocalApplicationData'))"
  foreach($name in @('TEMP','TMP','USERPROFILE','OneDrive','OneDriveConsumer','OneDriveCommercial')){Log "$name=$([Environment]::GetEnvironmentVariable($name))"}
  Log 'A OneDrive directory name or reparse point alone does not establish an I/O failure. This log location is independent of the rooter location.'
  $probes=@(@('Diagnostic file','File',$env:SELF),@('Temporary directory','Temp',$env:TEMP))
  $launcherTemp=[IO.Path]::GetTempPath()
  if(-not (Test-SamePath $launcherTemp $env:TEMP)){$probes+=,@('Launcher temporary directory','Temp',$launcherTemp)}
  $probes+=,@('Rooter payloads','Payload',$rooter)
  foreach($probe in $probes){
    try{
      $code=Invoke-DiagnosticWorker $probe[1] $probe[2]
      if($code -eq 0){Set-DiagnosticCheck $probe[0] 'PASS' 'probe completed'}
      else{$script:DiagnosticFailures++;Set-DiagnosticCheck $probe[0] 'FAIL' "probe exited $code; see the operation and exception above"}
    }catch{Log-Failure $probe[0] $_;Set-DiagnosticCheck $probe[0] 'FAIL' 'probe could not complete'}
  }
}

if($ProbeMode){
  try{
    switch($ProbeMode){
      'File' {Report-DiagnosticPath 'Diagnostic file' $ProbePath;Log "SHA256=$(Get-DiagnosticHash $ProbePath)"}
      'Temp' {Invoke-DiagnosticTempProbe $ProbePath $ProbeScratch}
      'Payload' {Invoke-DiagnosticPayloadProbe $ProbePath $ProbeScratch}
    }
  }catch{Log-Failure "$ProbeMode probe" $_}
  exit ([int]($script:DiagnosticFailures -gt 0))
}

function Report-HostDetails {
  Section 'WINDOWS CONTEXT'
  $admin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltinRole]::Administrator)
  Log "elevated=$admin; process64bit=$([Environment]::Is64BitProcess); OS64bit=$([Environment]::Is64BitOperatingSystem); languageMode=$($ExecutionContext.SessionState.LanguageMode)"
  try{$cv=Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -EA Stop;Log "Windows build=$($cv.CurrentBuildNumber).$($cv.UBR); displayVersion=$($cv.DisplayVersion)"}catch{Log-Failure 'Windows build query' $_}
  try{
    $policy=Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -EA Stop
    foreach($key in @('EnableLUA','ValidateAdminCodeSignatures','EnableSecureUIAPaths','ConsentPromptBehaviorAdmin')){Log "UAC $key=$($policy.$key)"}
  }catch{Log-Failure 'UAC policy query' $_}
  try{
    $dg=Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -OperationTimeoutSec 5 -EA Stop
    Log "DeviceGuard: VBS=$($dg.VirtualizationBasedSecurityStatus); kernelCI=$($dg.CodeIntegrityPolicyEnforcementStatus); userCI=$($dg.UsermodeCodeIntegrityPolicyEnforcementStatus) (CI: 0=off, 1=audit, 2=enforced)"
  }catch{Log "DeviceGuard unavailable: $(Compact $_.Exception.Message 250)"}
  foreach($name in @('vds','AppIDSvc','WinDefend')){
    try{$svc=Get-Service -Name $name -EA Stop;Log "service $name : status=$($svc.Status); startType=$($svc.StartType)"}catch{Log "service $name : unavailable"}
  }
  Log 'A stopped manual-start service alone does not establish a failure.'
  try{Get-CimInstance -Namespace root\SecurityCenter2 -ClassName AntivirusProduct -OperationTimeoutSec 5 -EA Stop | ForEach-Object {Log "registered antivirus: $($_.displayName); productState=$($_.productState)"}}catch{Log "Antivirus registration query unavailable: $(Compact $_.Exception.Message 250)"}
  try{Log "Storage module: $((Get-Command Mount-DiskImage -EA Stop).Module.Version); virtdisk.dll=$((Get-Item (Join-Path $env:WINDIR 'System32\virtdisk.dll') -EA Stop).VersionInfo.FileVersion)"}catch{Log-Failure 'Virtual disk provider components' $_}
  foreach($path in @($Install,$DataRoot)){
    try{
      $volume=New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($path))
      Log "volume for $path : type=$($volume.DriveType); filesystem=$($volume.DriveFormat); freeBytes=$($volume.AvailableFreeSpace)"
      Log "directory ACL $path : $((Get-Acl -LiteralPath $path -EA Stop).Sddl)"
    }catch{Log-Failure 'Volume/directory inspection' $_}
  }
  foreach($path in @($Player,"$Player.bak")){
    if(-not(Test-Path -LiteralPath $path)){continue}
    try{
      $file=Get-Item -LiteralPath $path -EA Stop
      Log "player file: $path; bytes=$($file.Length); attributes=$($file.Attributes); version=$($file.VersionInfo.FileVersion); SHA256=$(Get-DiagnosticHash $path)"
      Log "signature: $((Get-AuthenticodeSignature -LiteralPath $path -EA Stop).Status)"
      $zone=Get-Content -LiteralPath $path -Stream Zone.Identifier -EA SilentlyContinue | Where-Object {$_ -match '^ZoneId=\d+$'}
      Log "download zone: $(if($zone){$zone -join ','}else{'no ZoneId recorded'})"
      if($path -eq $Player -and $file.Length -lt 64MB){
        $text=[Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($path))
        $manifest=[regex]::Match($text,'<requestedExecutionLevel\b[^>]{0,200}>')
        Log "execution manifest: $(if($manifest.Success){$manifest.Value}else{'not found by bounded text scan'})"
      }
    }catch{Log-Failure 'Player file inspection' $_}
  }
}

function Probe-RootDisk([string]$path){
  Section 'READ-ONLY DISK PROBE'
  if(-not(Test-Path -LiteralPath $path)){$script:DiagnosticFailures++;Set-DiagnosticCheck 'Disk attach' 'FAIL' "Root image not found: $path";return $true}
  if(@(Get-Process -Name HD-Player -EA SilentlyContinue).Count){Set-DiagnosticCheck 'Disk attach' 'SKIP' 'a running player may share this master; close it for mount evidence';return $true}
  $mounted=$null;$detached=$true
  try{
    $format=Get-BsrDiskFormat $path
    Log "probe path=$path; detected=$format; extension=$([IO.Path]::GetExtension($path)); access=ReadOnly"
    if($format -notin @('VHD','VHDX')){$script:DiagnosticFailures++;Set-DiagnosticCheck 'Disk attach' 'FAIL' 'unsupported or incomplete image; no attach attempted';return $true}
    $existing=Get-DiskImage -ImagePath $path -StorageType $format -EA Stop
    if($existing.Attached){Set-DiagnosticCheck 'Disk attach' 'SKIP' 'image already attached; existing attachment left alone';return $true}
    $mounted=Mount-DiskImage -ImagePath $path -StorageType $format -Access ReadOnly -NoDriveLetter -PassThru -EA Stop
    $disk=$mounted | Get-Disk -EA Stop
    Log "attach succeeded: disk=$($disk.Number); bytes=$($disk.Size); style=$($disk.PartitionStyle); logicalSector=$($disk.LogicalSectorSize); physicalSector=$($disk.PhysicalSectorSize); readOnly=$($disk.IsReadOnly); offline=$($disk.IsOffline)"
    foreach($part in @(Get-Partition -DiskNumber $disk.Number -EA Stop)){Log "partition=$($part.PartitionNumber); offset=$($part.Offset); bytes=$($part.Size); type=$($part.Type)"}
    Set-DiagnosticCheck 'Disk attach' 'PASS' 'read-only attach and partition inspection completed'
  }catch{Log-Failure 'Disk attach/inspection failed (no disk writes attempted)' $_;Set-DiagnosticCheck 'Disk attach' 'FAIL' 'see the native disk error above'}
  finally{
    if($mounted){try{Dismount-DiskImage -InputObject $mounted -EA Stop | Out-Null;Log 'Our read-only attachment was detached.'}catch{$detached=$false;Log-Failure 'Detach failed; player launch will be skipped' $_;Set-DiagnosticCheck 'Disk attach' 'FAIL' 'could not detach our read-only attachment'}}
  }
  return $detached
}

Log "BlueStacksRoot diagnostic 2026-12-18 (files, payloads, host and ADB)" Green
Log 'Privacy: user-directory names are masked. Technical paths, ACLs, Windows errors and related event details are kept. Review the log before posting; it is never uploaded automatically.'
Log "log file : $(Redact $LogFile)"
Log "OS       : $([Environment]::OSVersion.VersionString)   PowerShell $($PSVersionTable.PSVersion)"
if(-not $FilesOnly){Log 'Full diagnostic: automatically checking files, payloads, Windows, disks and the emulator connection. No command-line options are needed.' Cyan}

$operationLock=$null
try {
if(-not $RooterPath){$RooterPath=Join-Path (Split-Path -Parent $env:SELF) 'blueStackRoot.cmd'}
Report-FileContext $RooterPath
if($FilesOnly){
  Set-DiagnosticCheck 'BlueStacks / ADB' 'SKIP' 'files-only mode; no player restart, disk attach or root changes'
  return
}

$operationLock=Enter-BsrOperationLock
# ----------------------------- validated layout discovery -----------------------------
$custom=$null;$customFile=if($env:BSR_DEBUG_HOME){Join-Path $env:BSR_DEBUG_HOME 'bluestacksconfig.txt'}else{$null}
if($customFile-and(Test-Path -LiteralPath $customFile)){try{$custom=([IO.File]::ReadAllText($customFile)).Trim()}catch{Log-Failure 'Saved custom path read' $_;return}}
$layout=Resolve-BsrLayout -CustomPath $custom
$DataRoot=$layout.Data
$Install=$layout.Install
$Conf      = Join-Path $DataRoot 'bluestacks.conf'
$PlayerLog = Join-Path $DataRoot 'Logs\Player.log'
$Player    = Join-Path $Install 'HD-Player.exe'
$AdbExe    = Join-Path $Install 'HD-Adb.exe'

function Adb([string[]]$a,[string]$OptionalResult=''){
  $script:AdbExitCode=-1
  try{
    # Only the read-only guest diagnostics are replayed. A fresh guest can
    # restart adbd after boot_completed, so retain the first error and retry
    # transport failures at most twice. Pin PID/start time and endpoint ownership
    # for the whole call; never reconnect to a port that changed owners.
    $guestProbe=$script:CaptureGuestErrors -and $a.Count -ge 4 -and $a[0] -eq '-s' -and $a[2] -eq 'shell'
    $owner=$null
    if($guestProbe){
      $players=@(Get-ExactPlayers $Instance)
      if($players.Count -ne 1){throw 'Cannot identify one player for the guest diagnostic.'}
      $owner=$players[0]
    }
    for($attempt=1;$attempt -le 3;$attempt++){
      if($guestProbe){Assert-BsrEndpointOwner $owner $a[1]}
      $result=Invoke-BsrNative $AdbExe $a 8
      $transient=$result.Output -match '(?im)^error: (?:device .+ not found|device offline|closed|protocol fault|connection reset|broken pipe|cannot connect to daemon)'
      if(-not $guestProbe -or -not $result.ExitCode -or -not $transient -or $attempt -eq 3){break}
      Log "Transient guest ADB failure (attempt $attempt/3); retrying the same owned endpoint: $(Compact $result.Output 300)" DarkYellow
      Assert-BsrEndpointOwner $owner $a[1]
      $null=Invoke-BsrNative $AdbExe @('disconnect',$a[1]) 8
      Assert-BsrEndpointOwner $owner $a[1]
      $null=Invoke-BsrNative $AdbExe @('connect',$a[1]) 8
      Start-Sleep 1
    }
    $script:AdbExitCode=$result.ExitCode
    if($result.ExitCode){
      Log "ADB exit=$($result.ExitCode); command=$($a -join ' '); $(Compact $result.Output 800)" DarkYellow
      if($script:CaptureGuestErrors){
        # Missing optional files on a stock guest are useful negative evidence.
        # Keep transport errors and unexpected command failures separate.
        if($OptionalResult -and $result.ExitCode -in @(1,127) -and
           $result.Output -match $OptionalResult -and $result.Output -notmatch '(?im)^error:|device offline|connection reset|broken pipe'){
          $script:UnavailableGuestProbes++
        }else{$script:GuestAdbFailures++}
      }
    }
    $result.Output
  }catch{if($script:CaptureGuestErrors){$script:GuestAdbFailures++};Log-Failure 'ADB invocation failed' $_;"ERR: $($_.Exception.Message)"}
}
function State($serial){
  $o=Adb @('-s',$serial,'get-state')
  if($script:AdbExitCode){return 'unavailable'}
  $state=@($o -split "`r?`n" | ForEach-Object {$_.Trim()} | Where-Object {$_ -match '^(device|offline|unauthorized|unknown)$'} | Select-Object -Last 1)
  if($state.Count){$state[0]}else{'unavailable'}
}

# ----------------------------- instance selection -----------------------------
$confText=[IO.File]::ReadAllText($Conf)
$allInst=@([regex]::Matches($confText,'(?m)^[ \t]*bst\.instance\.([A-Za-z0-9_]+)\.adb_port[ \t]*=') |
    ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
$automatic=[string]::IsNullOrWhiteSpace($Instance)
if($automatic){
  $eng=Join-Path $DataRoot 'Engine'
  $pick=$null
  if(Test-Path -LiteralPath $eng){
    $pick=Get-ChildItem -LiteralPath $eng -Directory -EA Stop | Where-Object { $allInst -contains $_.Name } |
          Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty Name
  }
  if(-not $pick -and $allInst.Count -eq 1){ $pick=$allInst[0] }
  $Instance=$pick
}
if($Instance -cnotmatch '^[A-Za-z0-9_]+$' -or $allInst -notcontains $Instance){throw 'Selected instance is not a registered BlueStacks instance. Check its internal name in bluestacks.conf.'}
$ports=Get-BsrConfiguredPorts $confText $Instance
$statusPort=$ports.Status
$adbPort=$ports.Assigned
$PrimaryPort=if($statusPort){$statusPort}elseif($adbPort){$adbPort}else{'5555'}

# ----------------------------- host helpers -----------------------------
function Get-BandListeners($lo,$hi,$extra=@()){
  $listeners=@(Get-BsrTcpListeners | Where-Object {($_.LocalPort -ge $lo -and $_.LocalPort -le $hi) -or $extra -contains [string]$_.LocalPort} |
    ForEach-Object {[pscustomobject]@{Port=$_.LocalPort;PID=$_.OwningProcess;Proc=(Get-Process -Id $_.OwningProcess -EA SilentlyContinue).Name}})
  ,@($listeners | Sort-Object Port,PID -Unique)
}
function Fmt-Band($b){ ($b | ForEach-Object { "$($_.Port)/$($_.Proc) PID=$($_.PID)" }) -join ',' }

function Get-ExactPlayers($name,[hashtable]$Evidence){
  $players=@(Get-BsrInstanceProcesses $name $PlayerLog $Evidence)
  if($script:launchedPid -and $script:launchedStart){
    $launched=Get-Process -Id $script:launchedPid -EA SilentlyContinue
    if($launched -and $launched.Name -eq 'HD-Player' -and $launched.StartTime -eq $script:launchedStart){$players+= $launched}
  }
  @($players | Sort-Object Id -Unique)
}
function Get-BsrDiagnosticTargetPort($listeners,$ids,$preferred){
  if(@($ids).Count -ne 1){return}
  $snapshot=foreach($item in $listeners){[pscustomobject]@{LocalPort=$item.Port;OwningProcess=$item.PID}}
  $owned=@(Get-BsrOwnedPorts $snapshot $ids)
  if($owned -contains [int]$preferred){return [int]$preferred}
  $owned | Sort-Object | Select-Object -First 1
}
function Probe-Player($name){
  $evidence=@{}
  $exact=@(Get-ExactPlayers $name $evidence)
  @{
    proc=@(Get-Process -Name 'HD-Player' -EA SilentlyContinue).Count
    exact=$exact.Count
    ids=@($exact | Select-Object -ExpandProperty Id)
    wmi_total=$evidence.WmiTotal
    wmi_match=$evidence.WmiMatch
    queryError=$evidence.QueryError
    logStatus=$evidence.LogStatus
  }
}

$script:logOffset = 0
function Snapshot-Log {
  $script:PlayerLogReadFailureLogged=$false
  $script:logOffset=0
  if(Test-Path -LiteralPath $PlayerLog){try{$script:logOffset=(Get-Item -LiteralPath $PlayerLog -Force).Length}catch{Log-Failure 'Player.log initial inspection' $_}}
}
function Read-NewLog($name){
  if(-not (Test-Path -LiteralPath $PlayerLog)){ return @() }
  try{
    $fs=[IO.File]::Open($PlayerLog,'Open','Read','ReadWrite')
    try{
      if($fs.Length -lt $script:logOffset){ $script:logOffset = 0 }   # rotated / shrank
      if($fs.Length - $script:logOffset -gt 256KB){$script:logOffset=$fs.Length-256KB;Log 'Player.log burst limited to the newest 256 KB.'}
      $fs.Position = $script:logOffset
      $sr = New-Object IO.StreamReader($fs)
      $txt = $sr.ReadToEnd()
      $script:logOffset = $fs.Position
    } finally { $fs.Close() }
    @($txt -split "`r?`n" | Where-Object { $_ -match (' ' + [regex]::Escape($name) + ' \[') })
  }catch{if(-not $script:PlayerLogReadFailureLogged){Log-Failure 'Player.log read' $_;$script:PlayerLogReadFailureLogged=$true};@()}
}
function Phase-Of($line){ $m=[regex]::Match($line, [regex]::Escape($Instance)+'\s+\[([A-Za-z]+)\]'); if($m.Success){ $m.Groups[1].Value } }
function Test-DiagnosticPlayerLine([string]$line){
  # Keep host startup/disk evidence, not unrelated app inventories or input/telemetry payloads.
  $line -match '\b(?:PLR|VMMGR|VBOX)\s+\S+\s+\[' -and
    $line -match '(?i)\]\s+[WE]:|integrity|Root\.vhd|Player state\s*:|VERR_|VBOX_E_|failed to start|crashed'
}

# ----------------------------- report environment -----------------------------
Section 'ENVIRONMENT'
Log "Install   : $(Redact $Install)   exists=$([bool](Test-Path -LiteralPath $Install))"
Log "DataRoot  : $(Redact $DataRoot)"
Log "Conf      : $(Redact $Conf)   exists=$([bool](Test-Path -LiteralPath $Conf))"
Log "Player.log: $(Redact $PlayerLog)   exists=$([bool](Test-Path -LiteralPath $PlayerLog))"
Log "HD-Player : exists=$([bool](Test-Path -LiteralPath $Player))"
Get-BsrPlayerDiagnostics $Player | ForEach-Object { Log $_ }
Report-HostDetails
foreach($disk in @(Get-ChildItem -LiteralPath (Join-Path $DataRoot 'Engine') -Filter Root.vhd -Recurse -File -EA SilentlyContinue)){
  try { Log "disk: $($disk.FullName); format=$(Get-BsrDiskFormat $disk.FullName); bytes=$($disk.Length); attributes=$($disk.Attributes)" } catch { Log "disk inspection: $($_.Exception.Message)" Yellow }
}
Log "HD-Adb    : exists=$([bool](Test-Path -LiteralPath $AdbExe))   version=[$(Compact (Adb @('version')))]"
if(-not (Test-Path -LiteralPath $Player) -or -not (Test-Path -LiteralPath $AdbExe)){throw 'HD-Player.exe or HD-Adb.exe not found -- cannot continue.'}

Section 'CONF PORTS'
Log "instances in conf : $($allInst -join ', ')"
Log "TARGET instance   : $Instance" Yellow
Log "Automatic selection=$automatic. To inspect a different clone run debug.cmd followed by its exact internal name."
Log "Windows local time=$([datetimeoffset]::Now.ToString('o')); time zone=$([TimeZoneInfo]::Local.Id)"
Log "status.adb_port   : $statusPort"
Log "adb_port          : $adbPort"
Log "Configured port   : $PrimaryPort (live listener ownership takes precedence)" Yellow

# ----------------------------- private adb server port -----------------------------
$serverBand = Get-BandListeners 15037 15057
$serverPort = $null
$used = @{}; foreach($b in $serverBand){ $used[[int]$b.Port] = $true }
foreach($p in 15037..15057){ if(-not $used.ContainsKey($p)){ $serverPort = "$p"; break } }
if(-not $serverPort){throw 'No free private ADB server port in 15037-15057; other ADB servers were left alone.'}
$oldAdbServerPort=$env:ANDROID_ADB_SERVER_PORT
$env:ANDROID_ADB_SERVER_PORT = $serverPort
Log "ADB server port   : $serverPort   (current 15037-15057 listeners: $(Fmt-Band $serverBand))"

# ----------------------------- clean cold start -----------------------------
try {
Section 'CLEAN START'
$script:launchedPid=$null
$targets=@(Get-ExactPlayers $Instance)
Log "restarting selected instance only: $Instance; matched PIDs=$($targets.Id -join ',')"
if($targets.Count -gt 1){throw "Several processes match $Instance. Refusing an ambiguous restart."}
Stop-BsrProcesses $targets
$rootImage=Get-BsrRootImage $DataRoot $Instance
if(-not (Probe-RootDisk $rootImage)){Report-PolicyEvents;return}
$serverReply=Adb @('start-server')
Log "start-server -> $(Compact $serverReply)"
if($script:AdbExitCode){throw "Private ADB server startup failed (exit $script:AdbExitCode)."}
$serverStarted=$true
Snapshot-Log

Section 'LAUNCH + WATCH'
Log "launch: HD-Player.exe --instance $Instance"
try{ $script:launchedPid=Start-BsrPlayer $Player $Instance }catch{
  Log-Failure 'HD-Player launch failed' $_
  $native=Get-BsrNativeError $_
  Set-DiagnosticCheck 'Player launch' 'FAIL' "Windows could not start HD-Player for $Instance (Win32=$native)"
  Set-DiagnosticCheck 'ADB readiness' 'SKIP' 'host launch failed before Android'
  Report-PolicyEvents
  Section 'VERDICT'
  Log 'HOST LAUNCH FAILED: Windows could not start HD-Player. No ADB reconnect loop is needed.' Red
  return
}
$launched=Get-Process -Id $script:launchedPid -ErrorAction SilentlyContinue
$script:launchedStart=if($launched -and $launched.Name -eq 'HD-Player'){$launched.StartTime}
Set-DiagnosticCheck 'Player launch' 'PASS' "Windows created PID $script:launchedPid for $Instance"
if(-not $script:launchedStart){Log 'Launch PID unavailable after creation. Checking for an existing instance or handoff.' Yellow}
$sw = [Diagnostics.Stopwatch]::StartNew()

# timing knobs (reasonable, but fail fast when it is clearly NOT just slow boot)
$HARD_CAP   = 480   # observation limit; individual ADB commands have an 8-second timeout
$NOPROGRESS = 120   # nothing alive at all by here -> bail
$POST_READY = 75    # booted but adb won't come online even after heal -> conclusive

$readyAt=$null; $firstOnlineAt=$null; $healWorkedAt=$null; $sawProc=$false; $lastPhase=$null; $diagSerial=$null
$identityLogged=$false; $nextHeal=20; $readyHealTried=$false; $done=$false; $verdict='(inconclusive)'
$lastEvidence=''
$recentPlayerLines=New-Object System.Collections.Generic.Queue[string]

while(-not $done){
  Start-Sleep 2
  $el = [int]$sw.Elapsed.TotalSeconds
  if($el -ge $HARD_CAP){ $verdict = "TIMEOUT: no success within $HARD_CAP s"; break }
  try {
    $pp = Probe-Player $Instance
    if($pp.exact -gt 0){ $sawProc = $true }
    $evidence="players=$($pp.proc); matching PIDs=$($pp.ids -join ','); WMI=$($pp.wmi_match)/$($pp.wmi_total); Player.log=$($pp.logStatus)"
    if($pp.queryError){$evidence+="; WMI error=$(Compact $pp.queryError 300)"}
    if($evidence -cne $lastEvidence){Log $evidence;$lastEvidence=$evidence}

    foreach($l in (Read-NewLog $Instance)){
      if(Test-DiagnosticPlayerLine $l){$recentPlayerLines.Enqueue($l);while($recentPlayerLines.Count -gt 40){$null=$recentPlayerLines.Dequeue()}}
      $ph = Phase-Of $l; if($ph){ $lastPhase = $ph }
      if($null -eq $readyAt -and $ph -eq 'Ready'){
        $readyAt = $el; Log "*** Player.log: instance reached [Ready] at elapsed=${el}s ***" Green
      }
    }

    $bl   = Get-BandListeners 5550 5900 @($statusPort,$adbPort)
    $port=@(Get-BsrDiagnosticTargetPort $bl $pp.ids $PrimaryPort)
    if(-not $port.Count){
      Log "t=${el}s exactPlayers=$($pp.exact); phase=$lastPhase; no listener owned by the target; band=[$(Fmt-Band $bl)]"
      if($el -ge $NOPROGRESS){
        if($pp.exact -ne 1){$verdict='TARGET UNVERIFIED: cannot associate a unique live HD-Player PID with this instance. No fallback to unowned ports.'}
        else{$verdict='NO TARGET LISTENER: no unambiguous ADB listener found for the verified player'}
        break
      }
      continue
    }
    $cand = "127.0.0.1:$($port[0])"
    $conn = Adb @('connect',$cand)
    $state= State $cand
    $bc   = if($state -eq 'device'){ Adb @('-s',$cand,'shell','getprop','sys.boot_completed') } else { '' }
    $bootConfirmed=$state -eq 'device' -and -not $script:AdbExitCode -and $bc.Trim() -ceq '1'

    Log ("t=${el}s proc[total=$($pp.proc) exact=$($pp.exact) wmi_match=$($pp.wmi_match)] phase=$lastPhase target=$cand band=[$(Fmt-Band $bl)] connect=[$(Compact $conn 80)] state=[$state] boot=[$(Compact $bc 20)]")

    if($state -eq 'device' -and -not $identityLogged){
      $identityLogged=$true
      Log "   guest identity: release=[$(Compact (Adb @('-s',$cand,'shell','getprop','ro.build.version.release')) 12)] bst=[$(Compact (Adb @('-s',$cand,'shell','getprop','bst.version')) 20)]"
    }

    # SUCCESS without heal
    if($bootConfirmed){
      if($null -eq $firstOnlineAt){ $firstOnlineAt = $el }
      $diagSerial=$cand
      $verdict = "SUCCESS: $cand online + boot_completed=1 at ${el}s"; $done=$true; break
    }

    # HEAL EXPERIMENT when offline (periodically, and immediately once [Ready] is seen)
    if($state -ne 'device' -and ($el -ge $nextHeal -or ($null -ne $readyAt -and -not $readyHealTried))){
      if($null -ne $readyAt){$readyHealTried=$true}
      $nextHeal = $el + 25
      Log "   -- HEAL EXPERIMENT on $cand (state=$state): disconnect + reconnect --" Magenta
      Log "      disconnect -> $(Compact (Adb @('disconnect',$cand)) 50)"
      Start-Sleep 1
      Log "      connect    -> $(Compact (Adb @('connect',$cand)) 50)"
      Start-Sleep 2
      $s2 = State $cand
      Log "      get-state  -> $s2" $(if($s2 -eq 'device'){'Green'}else{'Yellow'})
      if($s2 -eq 'device'){
        if($null -eq $healWorkedAt){ $healWorkedAt=[int]$sw.Elapsed.TotalSeconds; Log "   >> $cand reached device state after reconnect at $healWorkedAt s" Green }
        $bc2 = Adb @('-s',$cand,'shell','getprop','sys.boot_completed')
        Log "      boot_completed after heal -> $(Compact $bc2 14)"
        if(-not $script:AdbExitCode -and $bc2.Trim() -ceq '1'){
          $firstOnlineAt=[int]$sw.Elapsed.TotalSeconds
          $diagSerial=$cand
          $verdict = "SUCCESS via reconnect: $cand online+boot_completed=1 at ${el}s. Connection recovered during this diagnostic; this does not explain an earlier payload failure."; $done=$true; break
        }
      }
    }

    if($null -ne $readyAt -and ($el - $readyAt) -ge $POST_READY -and $null -eq $firstOnlineAt -and $null -eq $healWorkedAt){
      $verdict = "ADB NOT READY: Player.log reported Ready at $readyAt s but $cand has no confirmed boot after $POST_READY s (last state=$state)"; break
    }
  } catch {
    Log-Failure 'Boot observation iteration' $_
  }
}

Section 'ROOT + SELINUX DIAGNOSTICS'
if($diagSerial){
  $script:GuestAdbFailures=0;$script:CaptureGuestErrors=$true
  try{
    $confLines = [IO.File]::ReadAllLines($Conf) | Where-Object {
      $_ -match ('^bst\.instance\.'+[regex]::Escape($Instance)+'\.enable_root_access=') -or
      $_ -match '^bst\.(feature\.rooting|enable_adb_access)='
    }
    foreach($line in $confLines){Log "host conf: $line"}
  }catch{Log "host conf read failed: $($_.Exception.Message)" DarkYellow}
  Log "guest getenforce      : $(Compact (Adb @('-s',$diagSerial,'shell','getenforce')) 120)"
  Log "guest selinux fs      : $(Compact (Adb @('-s',$diagSerial,'shell','if [ -d /sys/fs/selinux ]; then ls -ld /sys/fs/selinux; cat /sys/fs/selinux/enforce 2>/dev/null; else echo MISSING; fi')) 180)"
  Log "guest selinux props   : $(Compact (Adb @('-s',$diagSerial,'shell','getprop ro.boot.selinux; getprop ro.build.selinux')) 120)"
  Log "guest kernel cmdline  : $(Compact (Adb @('-s',$diagSerial,'shell','cat /proc/cmdline') -OptionalResult '^cat: /proc/cmdline: Permission denied$') 240)"
  Log "guest bindmount prop  : $(Compact (Adb @('-s',$diagSerial,'shell','getprop bst.config.bindmount')) 80)"
  Log "guest Magisk root     : $(Compact (Adb @('-s',$diagSerial,'shell','su -c id; readlink /system/bin/su; su -c "magisk -c"') -OptionalResult 'su: (?:inaccessible or )?not found') 500)"
  Log "guest bootstrap files : $(Compact (Adb @('-s',$diagSerial,'shell','ls -l /system/etc/bsr_su /system/xbin/su /system/xbin/bstk/su /system/bin/bindmount 2>&1') -OptionalResult 'No such file or directory') 360)"
  Log "guest bootstrap hashes: $(Compact (Adb @('-s',$diagSerial,'shell','sha256sum /system/etc/bsr_su /system/xbin/su /system/xbin/bstk/su 2>&1') -OptionalResult 'No such file or directory') 360)"
  Log "guest xbin mount      : $(Compact (Adb @('-s',$diagSerial,'shell','mount | grep " /system/xbin "') -OptionalResult '^$') 300)"
  $bootstrapId=Adb @('-s',$diagSerial,'shell','/system/etc/bsr_su -c id 2>&1') -OptionalResult 'bsr_su: (?:inaccessible or )?not found'
  Log "guest direct bsr_su id: $(Compact $bootstrapId 180)" $(if($bootstrapId-match'uid=0'){'Green'}else{'Yellow'})
  if($bootstrapId-match'uid=0'){
    Log "guest bsr kernel log  : $(Compact (Adb @('-s',$diagSerial,'shell','/system/etc/bsr_su -c "dmesg | grep -i bsr | tail -20"')) 500)"
  }
  $script:CaptureGuestErrors=$false
  if($script:GuestAdbFailures){
    $script:DiagnosticFailures++
    Set-DiagnosticCheck 'Guest evidence' 'INCOMPLETE' "$script:GuestAdbFailures commands failed after initial ADB readiness; do not infer root state from missing replies"
  }elseif($script:UnavailableGuestProbes){
    Set-DiagnosticCheck 'Guest evidence' 'LIMITED' "$script:UnavailableGuestProbes optional probes unavailable or absent. See individual replies. Root state unverified."
  }else{Set-DiagnosticCheck 'Guest evidence' 'PASS' 'guest commands returned; see their individual results for root state'}
}else{
  Set-DiagnosticCheck 'Guest evidence' 'SKIP' 'ADB was never ready'
  Log 'Guest was never adb-ready, so root/SELinux guest probes were skipped.' Yellow
}

Section 'TARGET PLAYER.LOG STARTUP/DISK EVIDENCE (up to 40 lines)'
foreach($line in $recentPlayerLines){Log (Compact $line 1200)}
Report-PolicyEvents
Section 'ADB VERDICT'
Log $verdict $(if($verdict -match '^SUCCESS'){'Green'}else{'Red'})
if($verdict -match '^SUCCESS'){Set-DiagnosticCheck 'ADB readiness' 'PASS' $verdict}else{$script:DiagnosticFailures++;Set-DiagnosticCheck 'ADB readiness' 'FAIL' $verdict}
Log ("timeline: PlayerLog[Ready]=$readyAt s | firstAdbOnline=$firstOnlineAt s | healWorked=$healWorkedAt s | sawProcess=$sawProc | primaryPort=$PrimaryPort")
Log ''
Log '------------------------------------------------------------------'
Log "Full log: $(Redact $LogFile)" Cyan
Log 'Attach that .log file to the GitHub issue. (Instance left running for inspection.)' Cyan
} finally {
  if($serverStarted){try { Stop-BsrAdbServer $AdbExe } catch { Log-Failure 'Private ADB cleanup failed' $_ }}
  $env:ANDROID_ADB_SERVER_PORT=$oldAdbServerPort
}
} catch {
  Log-Failure 'Diagnostic stopped' $_
} finally {
  if($operationLock){$operationLock.ReleaseMutex();$operationLock.Dispose()}
  Report-DiagnosticSummary
  if($script:DiagnosticFailures -gt 0 -or $script:LogWriteFailed){exit 1}
}

<#
__BSR_HOST_BEGIN__
# Shared Windows disk and process helpers. Embedded in both single-file launchers.
# This file only defines functions; loading it never changes the host.

function Read-BsrDeviceBytes([string]$Device, [long]$Offset, [int]$Count) {
    if ($Offset -lt 0 -or $Count -le 0) { throw 'Invalid disk read offset or size.' }
    $sectorStart = $Offset - ($Offset % 512)
    $delta = [int]($Offset - $sectorStart)
    $needed = [long]$delta + $Count
    $aligned = $needed + ((512 - ($needed % 512)) % 512)
    if ($aligned -gt [int]::MaxValue) { throw 'Disk read is too large.' }
    $stream = [IO.File]::Open($Device, 'Open', 'Read', 'ReadWrite')
    try {
        $stream.Position = $sectorStart
        $buffer = New-Object byte[] ([int]$aligned)
        $filled = 0
        while ($filled -lt $buffer.Length) {
            $read = $stream.Read($buffer, $filled, $buffer.Length - $filled)
            if ($read -le 0) { throw "Short disk read at offset $Offset in '$Device'." }
            $filled += $read
        }
        $result = New-Object byte[] $Count
        [Array]::Copy($buffer, $delta, $result, 0, $Count)
        return ,$result
    } finally { $stream.Dispose() }
}

# ProcessStartInfo avoids PowerShell 5.1's lossy native argument conversion and
# stderr-as-errors. Drain both pipes concurrently, and bound every native call.
function Quote-BsrNativeArgument([AllowEmptyString()][string]$Value) {
    $escaped = [regex]::Replace($Value, '(\\*)"', '$1$1\"')
    '"' + [regex]::Replace($escaped, '(\\+)$', '$1$1') + '"'
}

function Invoke-BsrNative([string]$FilePath, [string[]]$Arguments,
                          [ValidateRange(1,3600)][int]$TimeoutSec=30,
                          [switch]$ReturnOnTimeout) {
    $process = $null
    try {
        $info = New-Object Diagnostics.ProcessStartInfo
        $info.FileName = $FilePath
        $info.Arguments = ($Arguments | ForEach-Object { Quote-BsrNativeArgument $_ }) -join ' '
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.StandardOutputEncoding = [Text.Encoding]::UTF8
        $info.StandardErrorEncoding = [Text.Encoding]::UTF8
        $process = [Diagnostics.Process]::Start($info)
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $timedOut = -not $process.WaitForExit($TimeoutSec * 1000)
        if ($timedOut) {
            $process.Kill()
            if (-not $ReturnOnTimeout) {
                throw "Native command timed out after ${TimeoutSec}s: $([IO.Path]::GetFileName($FilePath)) $($Arguments -join ' ')"
            }
        }
        if (-not $stdout.Wait(2000) -or -not $stderr.Wait(2000)) {
            throw "Native output pipe did not close: $FilePath"
        }
        [pscustomobject]@{
            ExitCode = if($timedOut){-1}else{$process.ExitCode}
            TimedOut = $timedOut
            Output = ($stdout.Result + [Environment]::NewLine + $stderr.Result).Trim()
        }
    } finally { if ($process) { $process.Dispose() } }
}

function Get-BsrFileHash([string]$Path) {
    $stream = [IO.File]::OpenRead($Path)
    $hash = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($hash.ComputeHash($stream)).Replace('-', '').ToLowerInvariant() }
    finally { $hash.Dispose(); $stream.Dispose() }
}

function Get-BsrBytesHash([byte[]]$Bytes) {
    $hash = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($hash.ComputeHash($Bytes)).Replace('-', '').ToLowerInvariant() }
    finally { $hash.Dispose() }
}

function Expand-BsrGzip([byte[]]$Bytes) {
    $inputStream = New-Object IO.MemoryStream(,$Bytes)
    $outputStream = New-Object IO.MemoryStream
    $gzip = $null
    try {
        $gzip = New-Object IO.Compression.GZipStream($inputStream,[IO.Compression.CompressionMode]::Decompress)
        $gzip.CopyTo($outputStream)
        return ,$outputStream.ToArray()
    } finally {
        if ($gzip) { $gzip.Dispose() }
        $inputStream.Dispose(); $outputStream.Dispose()
    }
}

function Expand-BsrZip([string]$Archive, [string]$Destination) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $root = [IO.Path]::GetFullPath($Destination).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        $files = New-Object System.Collections.Generic.List[object]
        foreach ($entry in $zip.Entries) {
            if (-not $entry.Name) { continue }
            $path = [IO.Path]::GetFullPath([IO.Path]::Combine($root, $entry.FullName))
            if (-not $path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or $entry.FullName -match ':') {
                throw "Archive entry escapes its extraction directory: $($entry.FullName)"
            }
            $files.Add(@{ Entry=$entry; Path=$path })
        }
        foreach ($file in $files) {
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file.Path))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($file.Entry, $file.Path, $true)
        }
    } finally { $zip.Dispose() }
}

function Get-BsrMagiskFileMap([switch]$IncludeUninstaller) {
    $map = [ordered]@{
        'lib/x86_64/libbusybox.so'='busybox'; 'lib/x86_64/libmagisk64.so'='magisk64'
        'lib/x86_64/libmagiskboot.so'='magiskboot'; 'lib/x86_64/libmagiskinit.so'='magiskinit'
        'lib/x86_64/libmagiskpolicy.so'='magiskpolicy'; 'lib/x86/libmagisk32.so'='magisk32'
        'assets/stub.apk'='stub.apk'; 'assets/util_functions.sh'='util_functions.sh'
        'assets/boot_patch.sh'='boot_patch.sh'; 'assets/addon.d.sh'='addon.d.sh'
    }
    if ($IncludeUninstaller) { $map['assets/uninstaller.sh']='uninstaller.sh' }
    return $map
}

function Expand-BsrMagiskApk([string]$Apk, [string]$Destination, [switch]$IncludeUninstaller) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $map = Get-BsrMagiskFileMap -IncludeUninstaller:$IncludeUninstaller
    $zip = [IO.Compression.ZipFile]::OpenRead($Apk)
    try {
        # Validate every required entry BEFORE replacing any existing staging file.
        foreach ($name in $map.Keys) {
            $entry = $zip.GetEntry($name)
            if (-not $entry -or $entry.Length -le 0) { throw "APK missing expected member: $name" }
        }
        [void][IO.Directory]::CreateDirectory($Destination)
        foreach ($name in $map.Keys) {
            [IO.Compression.ZipFileExtensions]::ExtractToFile($zip.GetEntry($name), (Join-Path $Destination $map[$name]), $true)
        }
    } finally { $zip.Dispose() }
}

# Each disk/config backup appears at its final name only after the entire copy
# succeeds. A full disk or interrupted copy must never become a trusted backup.
function Copy-BsrFileAtomically([string]$Source, [string]$Destination, [switch]$Replace) {
    $temporary = $Destination + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::Copy($Source, $temporary, $false)
        if($Replace -and [IO.File]::Exists($Destination)){[IO.File]::Replace($temporary,$Destination,[NullString]::Value)}
        else{[IO.File]::Move($temporary, $Destination)}
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    }
}

function Copy-BsrBackupOnce([string]$Source, [string]$Destination) {
    if (Test-Path -LiteralPath $Destination) {
        if (-not [IO.File]::Exists($Destination) -or (Get-Item -LiteralPath $Destination -Force).Length -eq 0) {
            throw "Invalid existing backup. Inspect it before retrying: $Destination"
        }
        return
    }
    Copy-BsrFileAtomically $Source $Destination
}

function Assert-BsrPlayerBackup([string]$Player) {
    $current = Get-Item -LiteralPath $Player -ErrorAction Stop
    $backup = Get-Item -LiteralPath "$Player.bak" -ErrorAction Stop
    # A BlueStacks update can leave the previous release's backup behind.
    # The in-place edit does not change either file size or version resources.
    if ($backup.PSIsContainer -or $current.Length -ne $backup.Length -or $backup.Length -lt 512 -or
        $current.VersionInfo.FileVersion -ne $backup.VersionInfo.FileVersion) {
        throw 'Player backup size or version does not match the installed player. Refusing to restore a different build.'
    }
    $stream = [IO.File]::OpenRead($backup.FullName)
    try {
        $reader = [IO.BinaryReader]::new($stream)
        if ($reader.ReadUInt16() -ne 0x5A4D) { throw 'Invalid player backup header.' }
        $stream.Position = 0x3C
        $offset = $reader.ReadUInt32()
        if ($offset -lt 64 -or $offset -gt $stream.Length-24) { throw 'Invalid player backup offset.' }
        $stream.Position = $offset
        if ($reader.ReadUInt32() -ne 0x4550) { throw 'Invalid player backup signature.' }
    } finally { $stream.Dispose() }
}

function Write-BsrTextFile([string]$Path, [string]$Text) {
    $Path = [IO.Path]::GetFullPath($Path)
    $temporary = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temporary, $Text, (New-Object Text.UTF8Encoding($false)))
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $Path) }
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    }
}

# Modify only existing keys, retain each line ending, and treat replacement data
# literally (a '$1' in an instance name/value is not a regex backreference).
function Set-BsrConfValues([string]$Path, [System.Collections.IDictionary]$Values) {
    $raw = [IO.File]::ReadAllText($Path)
    $updated = $raw
    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($key in $Values.Keys) {
        $pattern = '(?m)^[\t ]*' + [regex]::Escape($key) + '[\t ]*=[^\r\n]*'
        if (-not [regex]::IsMatch($updated, $pattern)) { $missing.Add($key); continue }
        $replacement = $key + '="' + $Values[$key] + '"'
        $updated = [regex]::Replace($updated, $pattern, [Text.RegularExpressions.MatchEvaluator]{ param($match) $replacement })
    }
    if ($updated -cne $raw) { Write-BsrTextFile $Path $updated }
    return $missing.ToArray()
}

function ConvertTo-BsrDebugfsPath([string]$Path) {
    if ($Path -match '["\r\n]') { throw 'Invalid character in debugfs path.' }
    '"' + $Path.Replace('\','/') + '"'
}

function Get-BsrDebugfsStat([string]$Output, [string]$Path) {
    # Match only this stat command's response. An inode from the next command
    # must never validate a failed write earlier in the same command file.
    $pattern = '(?ms)^debugfs:\s+stat\s+' + [regex]::Escape($Path) + '[\t ]*\r?\n(.*?)(?=^debugfs:|\z)'
    $match = [regex]::Match($Output, $pattern)
    if ($match.Success) { return $match.Groups[1].Value }
    return ''
}

function Test-BsrDebugfsFile([string]$Output, [string]$Path, [long]$Length,
                            [int]$Mode, [int]$Uid=0, [int]$Gid=0) {
    $stat = Get-BsrDebugfsStat $Output $Path
    $permission = [regex]::Match($stat, 'Mode:\s*([0-7]+)')
    return ($stat -match '\bInode:\s*\d+' -and $stat -match ('\bSize:\s*' + $Length + '\b') -and
            $permission.Success -and [Convert]::ToInt32($permission.Groups[1].Value,8) -eq ($Mode -band 0xFFF) -and
            $stat -match ('\bUser:\s*'+$Uid+'\b') -and $stat -match ('\bGroup:\s*'+$Gid+'\b'))
}

function Test-HdPlayerInstance([string]$cmdLine, [string]$name) {
    if ([string]::IsNullOrWhiteSpace($cmdLine) -or [string]::IsNullOrWhiteSpace($name)) { return $false }
    $arguments = [regex]::Matches($cmdLine, '(?:^|\s)--instance(?:\s+|=)(?:"([^"]*)"|(\S+))(?=\s|$)', 'IgnoreCase,CultureInvariant')
    if ($arguments.Count -ne 1) { return $false }
    ($arguments[0].Groups[1].Value + $arguments[0].Groups[2].Value) -ieq $name
}

# Player.log is shared, can rotate during a read, and may contain large app inventories.
# Read a bounded snapshot and discard an initial partial record. Avoid constructing
# thousands of PowerShell objects on every poll when only the last header is needed.
function Read-BsrPlayerLogTail([string]$Path) {
    if (-not $Path -or -not [IO.File]::Exists($Path)) { return '' }
    $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite,Delete')
    try {
        $length = $stream.Length
        $count = [int][Math]::Min([long]2MB, $length)
        $stream.Position = $length - $count
        $bytes = [byte[]]::new($count)
        $read = 0
        while ($read -lt $count) {
            $n = $stream.Read($bytes, $read, $count - $read)
            if (-not $n) { return '' }
            $read += $n
        }
        $start = 0
        if ($length -gt $count) {
            $start = [Array]::IndexOf($bytes, [byte]10) + 1
            if (-not $start) { return '' }
        }
        [Text.Encoding]::UTF8.GetString($bytes, $start, $count - $start)
    } finally { $stream.Dispose() }
}

# Match the instance column only. Messages often mention other instances, paths
# and ADB ports. Never use such a mention to select a disk or identify a PID.
function Get-BsrPlayerRecord([string]$Text, [string]$Instance, [switch]$IncludeClones, [int]$ProcessId, [switch]$LaunchOnly) {
    $target = if ($Instance) { [regex]::Escape($Instance) } else { '[a-zA-Z0-9_]+' }
    if ($IncludeClones) { $target += '(?:_[0-9]+)?' }
    $idPattern = if ($ProcessId) { [string]$ProcessId } else { '[0-9]+' }
    $pattern = '^(?<time>\d{4}-\d\d-\d\d[ \t]+\d\d:\d\d:\d\d(?:\.\d+)?(?:[+-]\d\d:?\d\d|Z)?)[ \t]+' +
        '(?<pid>' + $idPattern + ')[ \t]+\d+[ \t]+\S+[ \t]+(?<instance>' + $target + ')[ \t]+\['
    if ($LaunchOnly) { $pattern += 'StartingKernel\]' }
    [regex]::Match($Text, $pattern, 'Multiline,RightToLeft,IgnoreCase,CultureInvariant')
}

function Get-BsrPlayerRecordTime([string]$Timestamp, [TimeZoneInfo]$Zone=[TimeZoneInfo]::Local) {
    $stamp = [datetimeoffset]::MinValue
    if (-not [datetimeoffset]::TryParse($Timestamp, [Globalization.CultureInfo]::InvariantCulture,
                                       [Globalization.DateTimeStyles]::None, [ref]$stamp)) { return }
    $wall = $stamp.DateTime
    if ($Zone.IsInvalidTime($wall) -or $Zone.IsAmbiguousTime($wall)) { return }
    $offset = $Zone.GetUtcOffset($wall)
    if ($stamp.Offset -eq $offset) { return $stamp.UtcDateTime }

    # 5.22.297 can keep the daylight suffix in winter (e.g. 08:11:33-0400
    # in Eastern Standard Time). Only recognize the other seasonal offset
    # of this Windows zone. Never add an hour of slack to the PID lifetime.
    if ($Timestamp -notmatch '[+-]\d\d:?\d\d$' -or -not $Zone.SupportsDaylightSavingTime) { return }
    if ($Zone.GetUtcOffset($wall.AddMonths(-6)) -ne $stamp.Offset -and
        $Zone.GetUtcOffset($wall.AddMonths(6)) -ne $stamp.Offset) { return }
    [TimeZoneInfo]::ConvertTimeToUtc($wall, $Zone)
}

function Get-BsrInstanceProcesses([string]$Instance, [string]$PlayerLog, [hashtable]$Evidence) {
    if ($Instance -cnotmatch '^[A-Za-z0-9_]+$') { return }
    $players = @{}
    $excluded = @{}
    $wmi = @()
    try {
        $wmi = @(Get-CimInstance Win32_Process -Filter "Name='HD-Player.exe'" -ErrorAction Stop)
    } catch { if ($null -ne $Evidence) { $Evidence.QueryError = $_.Exception.Message } }
    foreach ($item in $wmi) {
        $processId = [int]$item.ProcessId
        if (Test-HdPlayerInstance $item.CommandLine $Instance) {
            $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
            if (-not $process -or $process.Name -ne 'HD-Player') { continue }
            if ($item.PSObject.Properties['CreationDate'] -and $item.CreationDate -and
                [Math]::Abs(($process.StartTime - $item.CreationDate).TotalSeconds) -gt 0.01) {
                $excluded[$processId] = $true
                continue
            }
            $players[$processId] = $process
        } elseif ($item.CommandLine -match '(?:^|\s)--instance(?:\s|=)') {
            $excluded[$processId] = $true
        }
    }
    if ($null -ne $Evidence) {
        $Evidence.WmiTotal = $wmi.Count
        $Evidence.WmiMatch = $players.Count
        $Evidence.LogStatus = 'no matching header'
    }

    if ($PlayerLog) {
        try {
            $tail = Read-BsrPlayerLogTail $PlayerLog
            $record = Get-BsrPlayerRecord $tail $Instance
            if ($record.Success) {
                $processId = [int]$record.Groups['pid'].Value
                $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
                $logged = Get-BsrPlayerRecordTime $record.Groups['time'].Value
                $latest = Get-BsrPlayerRecord $tail -ProcessId $processId
                $status = if ($excluded[$processId] -or $latest.Groups['instance'].Value -ine $Instance) {
                    $players.Remove($processId)
                    'conflicting instance'
                } elseif (-not $process -or $process.Name -ne 'HD-Player' -or -not $process.StartTime) {
                    'process unavailable'
                } elseif (-not $logged -or $logged -lt $process.StartTime.ToUniversalTime().AddSeconds(-2) -or
                          $logged -gt [datetime]::UtcNow.AddSeconds(2)) {
                    'timestamp outside process lifetime or ambiguous'
                } else {
                    $players[$processId] = $process
                    'verified'
                }
                if ($null -ne $Evidence) { $Evidence.LogStatus = "PID=$processId $status" }
            }
        } catch { if ($null -ne $Evidence) { $Evidence.LogStatus = $_.Exception.Message } }
    }
    foreach ($process in $players.Values) {
        $current = Get-Process -Id $process.Id -ErrorAction SilentlyContinue
        if ($current -and $current.Name -eq 'HD-Player' -and $current.StartTime -and
            $current.StartTime -eq $process.StartTime) { $current }
    }
}

# Distinct interfaces can share a port. Connecting to 127.0.0.1 is unsafe
# if a different process also owns that port, even on another interface.
function Get-BsrOwnedPorts($Listeners, [int[]]$ProcessIds) {
    if (-not $ProcessIds) { return }
    $ports = [ordered]@{}
    foreach ($listener in $Listeners) {
        $key = [string]$listener.LocalPort
        if ($ProcessIds -notcontains $listener.OwningProcess) { $ports[$key] = $false }
        elseif (-not $ports.Contains($key)) { $ports[$key] = $true }
    }
    foreach ($key in $ports.Keys) { if ($ports[$key]) { [int]$key } }
}

function Stop-BsrProcesses([object[]]$Targets) {
    foreach ($target in $Targets) {
        $current = Get-Process -Id $target.Id -ErrorAction SilentlyContinue
        if (-not $current) { continue }
        if (-not $target.StartTime -or $target.Name -ne $current.Name -or $target.StartTime -ne $current.StartTime) {
            throw "Process identity changed for PID $($target.Id). Stopping the operation."
        }
        $current | Stop-Process -Force -ErrorAction Stop
        if (-not $current.WaitForExit(20000)) { throw "Timed out closing $($target.Name) PID $($target.Id)." }
    }
}

function Assert-BsrEndpointOwner($PlayerProcess, [string]$Serial) {
    if (-not $PlayerProcess -or $Serial -notmatch '^127\.0\.0\.1:([0-9]+)$') { throw 'Missing verified player or endpoint.' }
    $port = [int]$Matches[1]
    $listeners = @(Get-BsrTcpListeners)
    $current = Get-Process -Id $PlayerProcess.Id -ErrorAction SilentlyContinue
    if (-not $current -or $current.Name -ne 'HD-Player' -or -not $current.StartTime -or
        $current.StartTime -ne $PlayerProcess.StartTime -or
        @(Get-BsrOwnedPorts $listeners @($current.Id)) -notcontains $port) {
        throw "Cannot confirm continued ownership of $Serial by the selected player. Stopping this operation."
    }
}

function Get-BsrTcpListeners {
    try {
        Get-NetTCPConnection -State Listen -ErrorAction Stop |
            Select-Object LocalPort, OwningProcess -Unique
    } catch {
        $result = Invoke-BsrNative 'netstat.exe' @('-ano','-p','tcp')
        if ($result.ExitCode) { throw 'Could not inspect local TCP listeners.' }
        foreach ($line in ($result.Output -split '\r?\n')) {
            # A listening socket has an all-zero remote endpoint. Its state
            # label is localized on non-English Windows installations.
            if ($line -match '^\s*TCP\s+\S+:(\d+)\s+(?:0\.0\.0\.0|\[::\]):0\s+\S+\s+(\d+)\s*$') {
                [pscustomobject]@{ LocalPort=[int]$Matches[1]; OwningProcess=[int]$Matches[2] }
            }
        }
    }
}

function Get-BsrConfiguredPorts([string]$Text, [string]$Instance) {
    $ports = @{Status=$null; Assigned=$null}
    $prefix = '(?m)^[ \t]*bst\.instance\.' + [regex]::Escape($Instance) + '\.'
    $pattern = $prefix + '(status\.)?adb_port[ \t]*=[ \t]*(?:"([0-9]+)"|([0-9]+))[ \t]*\r?$'
    foreach ($match in [regex]::Matches($Text, $pattern, 'IgnoreCase,CultureInvariant')) {
        $key = if ($match.Groups[1].Success) { 'Status' } else { 'Assigned' }
        $value = $match.Groups[2].Value + $match.Groups[3].Value
        $number = 0
        if (-not $ports[$key] -and [int]::TryParse($value, [ref]$number) -and $number -ge 1 -and $number -le 65535) {
            $ports[$key] = [string]$number
        }
    }
    $ports
}

function Get-BsrAdbServerPortState([string]$AdbPath) {
    $state = @{}
    foreach ($listener in @(Get-BsrTcpListeners)) {
        $port = [int]$listener.LocalPort
        if ($port -lt 15037 -or $port -gt 15057) { continue }
        $path = $null
        try { $path = (Get-Process -Id $listener.OwningProcess -ErrorAction Stop).Path } catch { }
        $owner = if ($path -and (Test-SamePath $path $AdbPath)) { 'ours' } else { 'other' }
        # Multiple IPv4/IPv6 listeners may share a port: any foreign owner vetoes reuse.
        if ($state[$port] -ne 'other') { $state[$port] = $owner }
    }
    return $state
}

function Select-BsrAdbServerPort([hashtable]$State, [string]$Preferred=$env:ANDROID_ADB_SERVER_PORT, [switch]$RequireFree) {
    $port = 0
    if ([int]::TryParse($Preferred, [ref]$port) -and $port -ge 15037 -and $port -le 15057 -and
        (-not $State[$port] -or (-not $RequireFree -and $State[$port] -eq 'ours'))) { return [string]$port }
    foreach ($port in 15037..15057) {
        if (-not $State[$port] -or (-not $RequireFree -and $State[$port] -eq 'ours')) { return [string]$port }
    }
    throw 'All private ADB server ports (15037-15057) are occupied. Close an unused private ADB server and retry.'
}

function Stop-BsrAdbServer([string]$AdbPath, [string]$Port=$env:ANDROID_ADB_SERVER_PORT) {
    $number=0
    if(-not [int]::TryParse($Port,[ref]$number) -or $number -lt 15037 -or $number -gt 15057){
        throw 'Refusing to stop an ADB server outside the private port range.'
    }
    $owners=@(Get-BsrTcpListeners | Where-Object {$_.LocalPort -eq $number} |
        Select-Object -ExpandProperty OwningProcess -Unique)
    if(-not $owners){return}
    foreach($ownerId in $owners){
        $owner=Get-Process -Id $ownerId -ErrorAction SilentlyContinue
        if(-not $owner -or -not (Test-SamePath $owner.Path $AdbPath)){
            throw "Refusing to stop a foreign process on private ADB port $number."
        }
    }
    # Some HD-Adb builds hang in kill-server. Bound the polite shutdown, then
    # stop only the previously verified executable still listening on OUR port.
    try { Invoke-BsrNative $AdbPath @('-P',[string]$number,'kill-server') 5 | Out-Null } catch { }
    foreach($listener in @(Get-BsrTcpListeners | Where-Object {$_.LocalPort -eq $number -and $owners -contains $_.OwningProcess})){
        $owner=Get-Process -Id $listener.OwningProcess -ErrorAction SilentlyContinue
        if($owner -and (Test-SamePath $owner.Path $AdbPath)){ $owner | Stop-Process -Force -ErrorAction Stop }
    }
}

function Enter-BsrOperationLock {
    $mutex = New-Object Threading.Mutex($false, 'Local\BlueStackRoot.Magisk')
    $owned = $false
    try {
        try { $owned = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { throw 'Another blueStackRoot operation is running. Wait for it to finish before modifying shared BlueStacks disks.' }
        return $mutex
    } finally { if (-not $owned) { $mutex.Dispose() } }
}

function Get-BsrDiskFormat([string]$Path) {
    $stream = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    try {
        if ($stream.Length -lt 512) { return 'Truncated' }
        $head = New-Object byte[] 512
        if ($stream.Read($head, 0, 512) -ne 512) { throw "Short read of disk header: $Path" }
        if ([Text.Encoding]::ASCII.GetString($head, 0, 8) -ceq 'vhdxfile') { return 'VHDX' }
        if ([BitConverter]::ToUInt32($head, 64) -eq 0xbeda107fL) { return 'VDI' }
        $stream.Position = $stream.Length - 512
        $footer = New-Object byte[] 512
        if ($stream.Read($footer, 0, 512) -ne 512) { throw "Short read of disk footer: $Path" }
        if ([Text.Encoding]::ASCII.GetString($footer, 0, 8) -ceq 'conectix') { return 'VHD' }
        return 'Unknown'
    } finally { $stream.Dispose() }
}

function Get-BsrRootImage([string]$DataRoot, [string]$Instance) {
    if ($Instance -cnotmatch '^[A-Za-z0-9_]+$') { throw 'Invalid instance identifier.' }
    $master = $Instance -replace '_[0-9]+$',''
    $engine = Join-Path $DataRoot 'Engine'
    $baseImage = Join-Path $engine "$master\Root.vhd"
    $directory = Join-Path $engine $Instance
    $localImage = Join-Path $directory 'Root.vhd'
    $bstk = Join-Path $directory "$Instance.bstk"
    $declared = $null
    if ([IO.File]::Exists($bstk)) {
        $settings = [Xml.XmlReaderSettings]::new()
        $settings.DtdProcessing = 'Prohibit'
        $settings.XmlResolver = $null
        $reader = [Xml.XmlReader]::Create($bstk, $settings)
        try {
            while ($reader.Read()) {
                if ($reader.NodeType -ne 'Element' -or $reader.LocalName -notin 'HardDisk','Disk') { continue }
                $location = $reader.GetAttribute('location')
                if (-not $location -or [IO.Path]::GetFileName($location) -ine 'Root.vhd') { continue }
                $image = [IO.Path]::GetFullPath([IO.Path]::Combine($directory, $location))
                if ($declared -and -not (Test-SamePath $image $declared)) { throw "Conflicting root images in $bstk" }
                if ($image.StartsWith($engine+'\',[StringComparison]::OrdinalIgnoreCase) -and
                    $image -ine $baseImage -and $image -ine $localImage) { throw "Root image belongs to another instance: $image" }
                $declared = $image
            }
        } finally { $reader.Dispose() }
    }
    # A clone may declare only Data.vhdx. A declared but missing root disk,
    # however, must never silently redirect a write to another image.
    if ($declared) { return $declared }
    if (-not [IO.File]::Exists($baseImage) -and [IO.File]::Exists($localImage)) { return $localImage }
    $baseImage
}

function Get-BsrNativeError($Failure) {
    $exception = if ($Failure -is [Management.Automation.ErrorRecord]) { $Failure.Exception } else { $Failure }
    while ($exception) {
        if ($exception -is [ComponentModel.Win32Exception]) { return $exception.NativeErrorCode }
        $exception = $exception.InnerException
    }
    return $null
}

function Enable-BsrSparseImage([IO.FileStream]$Stream) {
    # Mark only the newly truncated scratch file. Unsupported filesystems
    # and hosts without Add-Type keep the ordinary sequential copy.
    try {
        if (-not ('Bsr.SparseImage' -as [type])) {
            Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace Bsr {
    public static class SparseImage {
        [DllImport("kernel32.dll")]
        static extern bool DeviceIoControl(SafeFileHandle file, uint code, IntPtr input, uint inputSize,
            IntPtr output, uint outputSize, out uint returned, IntPtr overlapped);
        public static bool Enable(SafeFileHandle file) {
            const uint FSCTL_SET_SPARSE = 0x900C4;
            uint returned;
            return DeviceIoControl(file, FSCTL_SET_SPARSE, IntPtr.Zero, 0, IntPtr.Zero, 0, out returned, IntPtr.Zero);
        }
        public static bool IsZero(byte[] buffer, int count) {
            for (int i = 0; i < count; i++) if (buffer[i] != 0) return false;
            return true;
        }
    }
}
'@
        }
        return [Bsr.SparseImage]::Enable($Stream.SafeFileHandle)
    } catch { return $false }
}

function Copy-BsrDiskRegion([string]$Device, [long]$Start, [long]$Length, [string]$Destination) {
    if($Start -lt 0 -or $Length -le 0 -or ($Start % 512) -or ($Length % 512)){throw 'Disk region must have a positive, sector-aligned size and offset.'}
    $inputStream=[IO.File]::Open($Device,'Open','Read','ReadWrite')
    try {
        $inputStream.Position=$Start
        $outputStream=[IO.File]::Open($Destination,'Create','Write','None')
        try {
            $sparse=$Length -ge 16MB -and (Enable-BsrSparseImage $outputStream)
            $blockSize=if($sparse){2MB}else{16MB}
            $buffer=New-Object byte[] $blockSize
            $remaining=$Length
            while($remaining -gt 0){
                $count=$inputStream.Read($buffer,0,[int][Math]::Min([long]$buffer.Length,[long]$remaining))
                if($count -le 0){throw "Short disk read: $remaining of $Length bytes missing. Refusing to edit or write back an incomplete image."}
                if($sparse -and [Bsr.SparseImage]::IsZero($buffer,$count)){
                    $outputStream.Position+=$count
                }else{
                    $outputStream.Write($buffer,0,$count)
                }
                $remaining-=$count
            }
            # A seek past the last nonzero block does not extend the file.
            # Set the logical length only after every source byte was read.
            if($sparse){$outputStream.SetLength($Length)}
        } finally {$outputStream.Dispose()}
    } finally {$inputStream.Dispose()}
}

function Write-BsrDiskRegion([string]$Source, [string]$Device, [long]$Start, [long]$ExpectedLength=0) {
    $inputStream=[IO.File]::OpenRead($Source)
    try {
        # Reject a damaged/expanded staging image BEFORE opening the destination
        # for writing. Never pad its tail with stale bytes from a previous read.
        if($Start -lt 0 -or ($Start % 512) -or $inputStream.Length -le 0 -or ($inputStream.Length % 512)) {throw 'Staging image and destination offset must be sector-aligned.'}
        if($ExpectedLength -gt 0 -and $inputStream.Length -ne $ExpectedLength) {throw "Staging image size changed: expected $ExpectedLength bytes, got $($inputStream.Length). No write started."}
        $outputStream=[IO.File]::Open($Device,'Open','ReadWrite','ReadWrite')
        try {
            $outputStream.Position=$Start
            $buffer=New-Object byte[] (16MB)
            $remaining=$inputStream.Length
            while($remaining -gt 0){
                $want=[int][Math]::Min([long]$buffer.Length,[long]$remaining)
                $filled=0
                while($filled -lt $want){
                    $count=$inputStream.Read($buffer,$filled,$want-$filled)
                    if($count -le 0){throw 'Staging image ended during writeback.'}
                    $filled+=$count
                }
                $outputStream.Write($buffer,0,$filled)
                $remaining-=$filled
            }
            $outputStream.Flush()
        } finally {$outputStream.Dispose()}
    } finally {$inputStream.Dispose()}
}

function Mount-BsrDisk([string]$Path, [switch]$ReadOnly) {
    $Path = (Get-Item -LiteralPath $Path -ErrorAction Stop).FullName
    $format = Get-BsrDiskFormat $Path
    if ($format -notin @('VHD', 'VHDX')) {
        throw "Cannot mount '$Path': detected $format disk content. Expected a complete VHD or VHDX image. Repair/recreate this BlueStacks Android image; renaming the file does not convert it."
    }
    $existing = Get-DiskImage -ImagePath $Path -StorageType $format -ErrorAction Stop
    if ($existing -and $existing.Attached) {
        throw "Disk is already attached: '$Path'. Close the instance and detach this image in Disk Management before retrying."
    }
    try {
        # Root.vhd can contain VHDX; backup/test copies also have arbitrary extensions.
        # Never ask the Windows provider to guess from the filename.
        $access = if ($ReadOnly) { 'ReadOnly' } else { 'ReadWrite' }
        Mount-DiskImage -ImagePath $Path -StorageType $format -Access $access -NoDriveLetter -PassThru -ErrorAction Stop
    } catch {
        $detail = $_.Exception.Message.Trim()
        $code = $_.FullyQualifiedErrorId
        throw "Windows could not attach '$Path' as $format ($code): $detail Check that BlueStacks is closed and the image is on an uncompressed, unencrypted local volume. If the virtual disk provider is missing, repair Windows Virtual Disk/Storage components. No disk edits were started."
    }
}

function Get-BsrMountedDiskNumber($Image) {
    for ($attempt=0; $attempt -lt 20; $attempt++) {
        $current = Get-DiskImage -ImagePath $Image.ImagePath -StorageType $Image.StorageType -ErrorAction Stop
        if ($current.Attached -and $null -ne $current.Number -and $current.Number -lt [uint32]::MaxValue) {
            return $current.Number
        }
        Start-Sleep -Milliseconds 250
    }
    throw "No disk number for attached image: $($Image.ImagePath)"
}

# A carve and offline edit can take minutes. Check the mapping again immediately
# before writeback in case an attachment was lost and Windows reused its number.
function Assert-BsrDiskTarget($Image, $DiskNumber, $Target) {
    $current = Get-DiskImage -ImagePath $Image.ImagePath -StorageType $Image.StorageType -ErrorAction Stop
    if (-not $current.Attached -or $null -eq $current.Number -or $current.Number -ne $DiskNumber) {
        throw 'Disk attachment changed during editing. Refusing writeback.'
    }
    $actual = Get-Ext4Target $DiskNumber "\\.\PhysicalDrive$DiskNumber"
    if (-not $actual -or $actual.Device -ne $Target.Device -or $actual.Start -ne $Target.Start -or
        $actual.Length -ne $Target.Length -or $actual.Offset -ne $Target.Offset) {
        throw 'Disk partition mapping changed during editing. Refusing writeback.'
    }
}

function Get-BsrPlayerDiagnostics([string]$Player) {
    try {
        # A .cmd launched from PowerShell 7 can pass its incompatible module path
        # into Windows PowerShell 5.1. Load the security module for THIS host.
        Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Security\Microsoft.PowerShell.Security.psd1') -ErrorAction Stop
    } catch { "Host security module: $($_.Exception.Message)" }
    try {
        $file = Get-Item -LiteralPath $Player -ErrorAction Stop
        "HD-Player version=$($file.VersionInfo.FileVersion); attributes=$($file.Attributes); bytes=$($file.Length)"
        $signature = Get-AuthenticodeSignature -LiteralPath $Player -ErrorAction Stop
        "HD-Player signature=$($signature.Status) (a byte-patched executable normally reports HashMismatch)"
    } catch { "HD-Player file/signature inspection: $($_.Exception.Message)" }
    try { "HD-Player ACL: $((Get-Acl -LiteralPath $Player -ErrorAction Stop).Sddl)" } catch { "HD-Player ACL: $($_.Exception.Message)" }
    foreach($log in @('Microsoft-Windows-CodeIntegrity/Operational','Microsoft-Windows-AppLocker/EXE and DLL')){
        try {
            $events=@(Get-WinEvent -FilterHashtable @{LogName=$log;StartTime=(Get-Date).AddMinutes(-10)} -MaxEvents 100 -ErrorAction Stop |
                Where-Object {$_.Message -match 'HD-Player\.exe'} | Select-Object -First 3)
            foreach($event in $events){"$log event $($event.Id) at $($event.TimeCreated.ToString('s')): $($event.Message)"}
        } catch { } # Missing/disabled logs are not evidence of a policy block.
    }
}

function Start-BsrPlayer([string]$Player, [string]$Instance) {
    if ($Instance -notmatch '^[A-Za-z0-9_]+$') { throw "Invalid BlueStacks instance identifier: $Instance" }
    $Player = (Get-Item -LiteralPath $Player -ErrorAction Stop).FullName
    try {
        if (-not ('Bsr.HostLauncher' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace Bsr {
    public static class HostLauncher {
        [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
        struct StartupInfo {
            public int cb; public string reserved, desktop, title;
            public int x,y,xSize,ySize,xChars,yChars,fill,flags;
            public short show, reservedSize;
            public IntPtr reservedPtr, input, output, error;
        }
        [StructLayout(LayoutKind.Sequential)]
        struct ProcessInfo { public IntPtr process, thread; public int processId, threadId; }
        [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
        static extern bool CreateProcessW(string app, StringBuilder command,
            IntPtr processAttrs, IntPtr threadAttrs, bool inheritHandles, uint flags,
            IntPtr environment, string directory, ref StartupInfo startup, out ProcessInfo info);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
        public static int Start(string player, string instance, string directory) {
            var startup=new StartupInfo(); startup.cb=Marshal.SizeOf(startup);
            startup.flags=1; startup.show=0; // STARTF_USESHOWWINDOW / SW_HIDE
            ProcessInfo info;
            var command=new StringBuilder("\""+player+"\" --instance \""+instance+"\"");
            // No inherited stdout/stderr handles: a GUI process must not keep
            // its parent PowerShell pipeline alive after the rooter has exited.
            if(!CreateProcessW(player,command,IntPtr.Zero,IntPtr.Zero,false,0x08000000,
                IntPtr.Zero,directory,ref startup,out info))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            CloseHandle(info.thread); CloseHandle(info.process);
            return info.processId;
        }
    }
}
'@ -ErrorAction Stop
        }
        # Use the already-elevated token and Windows' normal process access checks.
        return [Bsr.HostLauncher]::Start($Player,$Instance,(Split-Path -Parent $Player))
    } catch {
        $native = Get-BsrNativeError $_
        $reason = $_.Exception.GetBaseException().Message
        $diagnostics = (Get-BsrPlayerDiagnostics $Player) -join [Environment]::NewLine
        $message = "Windows could not start HD-Player for '$Instance' (Win32=$native): $reason`n$diagnostics`nThis is a host launch failure, before Android or ADB. Check this executable's permissions and Windows CodeIntegrity/AppLocker events."
        throw [InvalidOperationException]::new($message, $_.Exception)
    }
}

function Redact-UserPath($value) {
    if ($null -eq $value) { return $value }
    $s = [string]$value
    $roots = @($env:USERPROFILE) | Where-Object { $_ }
    foreach ($root in $roots) {
        $root = $root.TrimEnd('\', '/')
        if (-not $root) { continue }
        $parent = Split-Path -Parent $root
        if ($parent) {
            $masked = [IO.Path]::Combine($parent,'xxxxx')
            $boundary='(?=[\\/\s"''<>]|$)'
            $s = $s -replace ("(?i)$([regex]::Escape($root))"+$boundary), ($masked -replace '\$', '$$')
            $s = $s -replace ("(?i)$([regex]::Escape(($root -replace '\\', '/')))"+$boundary), (($masked -replace '\\', '/') -replace '\$', '$$')
        }
    }
    # A provider error can end its path at the profile itself. Preserve the
    # following explanation instead of treating it as part of the username
    # (issue #38: "C:\Users\xxxxx" used to swallow the entire error suffix).
    $s = [regex]::Replace($s, '([A-Z]:[\\/]+(?:Users|Documents and Settings)[\\/]+)(?!xxxxx\b)([^\\/\r\n"<>]+?)(?=[\\/\r\n"<>]|$| does not exist\b)', '${1}xxxxx', 'IgnoreCase,CultureInvariant')
    $s = $s -replace '(?i)(/Users/)([^/]+)(?=$|/)', '${1}xxxxx'
    $s
}
function Normalize-DiscoveryPath([string]$value) {
    if ([string]::IsNullOrWhiteSpace($value)) { return $null }
    $s = [Environment]::ExpandEnvironmentVariables($value.Trim())
    if ($s -match '^\s*"([^"]+)"') { $s = $Matches[1] }
    $s = $s.Trim().Trim('"').TrimEnd(' ', '\', '/')
    if (-not $s) { return $null }
    return $s
}

function Get-ExePathFromCommand([string]$value) {
    if ([string]::IsNullOrWhiteSpace($value)) { return $null }
    $s = [Environment]::ExpandEnvironmentVariables($value.Trim())
    if ($s -match '^\s*"([^"]+?\.exe)"') { return $Matches[1] }
    if ($s -match '^\s*(.+?\.exe)(?:\s|$)') { return $Matches[1].Trim('"') }
    return $null
}

function Get-ObjectProperty($object, [string]$name) {
    if (-not $object) { return $null }
    $prop = $object.PSObject.Properties[$name]
    if ($prop) { return $prop.Value }
    return $null
}

function Get-RegBlueStacksRecords {
    $records = New-Object System.Collections.Generic.List[object]
    $seen = @{}
    function Add-RegRecord($source, $p) {
        if (-not $p) { return }
        $install = Normalize-DiscoveryPath (Get-ObjectProperty $p 'InstallDir')
        if (-not $install) { $install = Normalize-DiscoveryPath (Get-ObjectProperty $p 'InstallLocation') }
        if (-not $install) {
            $exe = Get-ExePathFromCommand (Get-ObjectProperty $p 'DisplayIcon')
            if (-not $exe) { $exe = Get-ExePathFromCommand (Get-ObjectProperty $p 'UninstallString') }
            if ($exe) { $install = Normalize-DiscoveryPath (Split-Path -Parent $exe) }
        }
        $data = Normalize-DiscoveryPath (Get-ObjectProperty $p 'DataDir')
        $user = Normalize-DiscoveryPath (Get-ObjectProperty $p 'UserDefinedDir')
        if (-not $install -and -not $data -and -not $user) { return }
        $id = ("$install|$data|$user").ToLowerInvariant()
        if ($seen.ContainsKey($id)) { return }
        $seen[$id] = $true
        [void]$records.Add([pscustomobject]@{
            Source = "$source"; InstallDir = $install; DataDir = $data; UserDefinedDir = $user
        })
    }

    foreach ($root in @('HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node',
                        'HKCU:\SOFTWARE', 'HKCU:\SOFTWARE\WOW6432Node')) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        try {
            foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction Stop |
                               Where-Object { $_.PSChildName -match '(?i)(bluestacks|msi.*app.*player)' })) {
                try { Add-RegRecord $key.PSPath (Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop) } catch { }
            }
        } catch { }
    }
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
                        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
                        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        try {
            foreach ($key in @(Get-ChildItem -LiteralPath $root -ErrorAction Stop)) {
                try {
                    $p = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
                    if ($key.PSChildName -match '(?i)bluestacks|msi.*app.*player' -or
                        (Get-ObjectProperty $p 'DisplayName') -match '(?i)bluestacks|msi.*app.*player') {
                        Add-RegRecord $key.PSPath $p
                    }
                } catch { }
            }
        } catch { }
    }
    return @($records | ForEach-Object { $_ })
}

function Get-DataRootFromPath([string]$value) {
    $p = Normalize-DiscoveryPath $value
    if (-not $p -or -not (Test-Path -LiteralPath $p)) { return $null }
    try {
        if (-not (Get-Item -LiteralPath $p -ErrorAction Stop).PSIsContainer) {
            if ((Split-Path -Leaf $p) -ieq 'bluestacks.conf') { $p = Split-Path -Parent $p }
            else { return $null }
        }
    } catch { return $null }
    for ($i = 0; $i -lt 5 -and $p; $i++) {
        if (Test-Path -LiteralPath (Join-Path $p 'bluestacks.conf') -PathType Leaf) {
            return (Resolve-Path -LiteralPath $p).Path.TrimEnd('\', '/')
        }
        $parent = Split-Path -Parent $p
        if (-not $parent -or $parent -eq $p) { break }
        $p = $parent
    }
    return $null
}

function Get-InstallRootFromPath([string]$value) {
    $p = Normalize-DiscoveryPath $value
    if (-not $p -or -not (Test-Path -LiteralPath $p)) { return $null }
    try {
        if (-not (Get-Item -LiteralPath $p -ErrorAction Stop).PSIsContainer) { $p = Split-Path -Parent $p }
    } catch { return $null }
    for ($i = 0; $i -lt 4 -and $p; $i++) {
        if ((Test-Path -LiteralPath (Join-Path $p 'HD-Player.exe') -PathType Leaf) -and
            (Test-Path -LiteralPath (Join-Path $p 'HD-Adb.exe') -PathType Leaf)) {
            return (Resolve-Path -LiteralPath $p).Path.TrimEnd('\', '/')
        }
        $parent = Split-Path -Parent $p
        if (-not $parent -or $parent -eq $p) { break }
        $p = $parent
    }
    return $null
}

function Test-SamePath([string]$left, [string]$right) {
    if (-not $left -or -not $right) { return $false }
    try {
        return ([IO.Path]::GetFullPath($left).TrimEnd('\', '/') -ieq
                [IO.Path]::GetFullPath($right).TrimEnd('\', '/'))
    } catch { return ($left.TrimEnd('\', '/') -ieq $right.TrimEnd('\', '/')) }
}

function Get-RecordDataRoot($record) {
    if (-not $record) { return $null }
    foreach ($p in @($record.DataDir, $record.UserDefinedDir)) {
        $root = Get-DataRootFromPath $p
        if ($root) { return $root }
    }
    return $null
}

function Get-RuntimeInstallRoots {
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($name in @('HD-Player', 'HD-Adb')) {
        try {
            foreach ($proc in @(Get-Process -Name $name -ErrorAction SilentlyContinue)) {
                try {
                    $root = Get-InstallRootFromPath $proc.Path
                    if ($root) { [void]$out.Add($root) }
                } catch { }
            }
        } catch { }
    }
    try {
        foreach ($svc in @(Get-CimInstance Win32_Service -ErrorAction Stop |
                           Where-Object { $_.Name -match '(?i)bstk|bluestacks' -or
                                          $_.DisplayName -match '(?i)bluestacks|msi.*app.*player' })) {
            $root = Get-InstallRootFromPath (Get-ExePathFromCommand $svc.PathName)
            if ($root) { [void]$out.Add($root) }
        }
    } catch { }
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths',
                        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths')) {
        foreach ($exeName in @('HD-Player.exe', 'HD-Adb.exe')) {
            $key = Join-Path $root $exeName
            try {
                $raw = (Get-Item -LiteralPath $key -ErrorAction Stop).GetValue('')
                $found = Get-InstallRootFromPath $raw
                if ($found) { [void]$out.Add($found) }
            } catch { }
        }
    }
    foreach ($exeName in @('HD-Player.exe', 'HD-Adb.exe')) {
        try {
            $cmd = Get-Command $exeName -ErrorAction SilentlyContinue
            if ($cmd) {
                $root = Get-InstallRootFromPath $cmd.Source
                if ($root) { [void]$out.Add($root) }
            }
        } catch { }
    }
    return @($out | Select-Object -Unique)
}

function Resolve-BsrLayout([string]$CustomPath, [string]$DataDir, [string]$InstallDir,
                           [string]$UserDef, [switch]$DataOnly) {
    $customData = Get-DataRootFromPath $CustomPath
    $customInstall = Get-InstallRootFromPath $CustomPath
    if ($CustomPath -and -not ($customData -or $customInstall)) {
        throw 'The saved custom path is neither a BlueStacks install nor a data folder. Use option 8 to replace it.'
    }
    $data = $customData
    if (-not $data) { $data = Get-DataRootFromPath $DataDir }
    if (-not $data) { $data = Get-DataRootFromPath $UserDef }
    $install = if ($customInstall) { $customInstall } else { Get-InstallRootFromPath $InstallDir }
    # Resolve each registry pair once. Never mix the first valid install with
    # the first valid data directory from a different record.
    $pairs = @(foreach ($record in Get-RegBlueStacksRecords) {
        [pscustomobject]@{ Data=(Get-RecordDataRoot $record); Install=(Get-InstallRootFromPath $record.InstallDir) }
    })
    if ($install -and -not $customData -and ($customInstall -or -not $data)) {
        $matchesForInstall = @($pairs | Where-Object { $_.Install -ieq $install -and $_.Data } |
            Select-Object -ExpandProperty Data | Sort-Object -Unique)
        if ($matchesForInstall.Count -eq 1) { $data = $matchesForInstall[0] }
        if ($matchesForInstall.Count -gt 1 -and $data -notin $matchesForInstall) {
            throw 'Multiple data folders match this installation. Select a data folder with option 8.'
        }
    }
    if (-not $data) {
        $roots = @($pairs | Where-Object Data | Select-Object -ExpandProperty Data | Sort-Object -Unique)
        if ($roots.Count -gt 1) { throw 'Multiple BlueStacks data folders found. Select one with option 8.' }
        if (-not $roots.Count) { throw 'No validated BlueStacks data folder found. Select the folder containing bluestacks.conf with option 8.' }
        $data = $roots[0]
    }
    if ($DataOnly) { return $data }
    $paired = @($pairs | Where-Object { $_.Data -ieq $data -and $_.Install } |
        Select-Object -ExpandProperty Install | Sort-Object -Unique)
    if ($paired.Count -and $install -notin $paired) {
        if ($customInstall -or $paired.Count -gt 1) { throw 'Conflicting BlueStacks install and data folders. Check option 8.' }
        $install = $paired[0]
    }
    if (-not $install) {
        $candidates = @((@(Get-RuntimeInstallRoots) + @($pairs | Select-Object -ExpandProperty Install)) |
            Where-Object { $_ } | Sort-Object -Unique)
        if ($candidates.Count -gt 1) { throw 'Multiple BlueStacks installations found. Select one with option 8.' }
        if (-not $candidates.Count) { throw 'No validated BlueStacks install folder found. Select the folder containing HD-Player.exe and HD-Adb.exe with option 8.' }
        $install = $candidates[0]
    }
    [pscustomobject]@{ Data=$data; Install=$install }
}

function Get-Ext4Target($diskNumber, $physical) {
    # Returns @{ Device; Start; Length } for the ext4 region, by probing +0x438 == 0xEF53.
    $disk = Get-Disk -Number $diskNumber -ErrorAction Stop
    $parts = @()
    if ($disk.PartitionStyle -ne 'RAW') {
        $parts = @(Get-Partition -DiskNumber $diskNumber -ErrorAction Stop)
    }
    $target = $null
    foreach ($p in $parts) {
        $dev = "\\.\Harddisk$($diskNumber)Partition$($p.PartitionNumber)"
        $start = [long]0
        try {
            $m = Read-BsrDeviceBytes $dev 0x438 2
        } catch {
            # A partition handle may not be available. Preserve the absolute
            # offset when using the physical device for this same partition.
            $dev = $physical
            $start = [long]$p.Offset
            $m = Read-BsrDeviceBytes $dev ($start + 0x438) 2
        }
        if ($m[0] -eq 0x53 -and $m[1] -eq 0xEF) {
            if ($target) { throw "Multiple ext4 partitions on disk $diskNumber. Cannot safely select a target." }
            $target = @{ Device=$dev; Start=$start; Length=[long]$p.Size; Offset=[long]$p.Offset }
        }
    }
    if ($parts.Count) { return $target }
    # superfloppy: ext4 directly at disk offset 0
    try {
        $m = Read-BsrDeviceBytes $physical 0x438 2
        if ($m[0] -eq 0x53 -and $m[1] -eq 0xEF) {
            return @{ Device = $physical; Start = [long]0; Length = [long]$disk.Size; Offset = [long]0 }
        }
    }
    catch { }
    return $null
}
__BSR_HOST_END__
__BSR_PROBE_BEGIN__
$BSR_SU_SHA = '7eb6380ee26ce0b68d9f3f23ac04f50e0dfdd49359ef17d1a4978be1795913dd'
function Get-SelfText($path){
    if(-not $path){ return $null }
    if($script:SelfCmdTextCache.ContainsKey($path)){ return $script:SelfCmdTextCache[$path] }
    $script:SelfReadCount++
    $t=[System.IO.File]::ReadAllText($path)
    $script:SelfCmdTextCache[$path]=$t
    return $t
}
function Extract-Block($cmdPath,$begTok,$endTok){
    $t=Get-SelfText $cmdPath
    $b="__BSR_${begTok}_"+"BEGIN__"; $e="__BSR_${endTok}_"+"END__"
    $i=$t.IndexOf($b,[StringComparison]::Ordinal); $j=$t.IndexOf($e,[StringComparison]::Ordinal)
    if($i -lt 0 -or $j -le $i){ return $null }
    $i=$t.IndexOf([char]10,$i)+1
    $t.Substring($i,$j-$i)
}
function Get-AvHint {
    try {
        $av = @(Get-CimInstance -Namespace 'root/SecurityCenter2' -ClassName AntiVirusProduct -ErrorAction Stop |
                ForEach-Object { $_.displayName } | Where-Object { $_ } | Select-Object -Unique)
        if($av.Count){ return " Registered antivirus: $($av -join ', '). Registration alone does not establish that a file was quarantined." }
    } catch {}
    return ''
}
function Fail-Damaged($what){
    throw ("embedded $what payload is damaged or incomplete (format or integrity check failed). " +
           "Place debug.cmd beside this rooter and double-click it to collect a complete diagnostic report. " +
           "Re-download the complete blueStackRoot.cmd from GitHub Releases if this copy is damaged." + (Get-AvHint))
}
function Assert-Extracted($path,$expectedLen,$what){
    if(-not (Test-Path -LiteralPath $path)){
        throw ("the extracted $what is missing or inaccessible after writing: $path. " +
               "Place debug.cmd beside this rooter and double-click it to check temporary-file access and payload extraction." + (Get-AvHint))
    }
    if($expectedLen -and ((Get-Item -LiteralPath $path).Length -ne $expectedLen)){
        throw ("the extracted $what changed size after writing: $path (expected $expectedLen bytes). " +
               "Place debug.cmd beside this rooter and double-click it to capture the file and extraction evidence." + (Get-AvHint))
    }
}
function Get-BlockBytes($tok){
    if(-not ($SelfCmd -and (Test-Path -LiteralPath $SelfCmd))){ throw "no -SelfCmd path: cannot read the embedded $tok payload." }
    $b64 = Extract-Block $SelfCmd $tok $tok
    if($null -eq $b64){ Fail-Damaged $tok }                                    # BEGIN/END marker gone -> truncated
    # FromBase64String accepts the line wrapping and validates the encoded
    # length. Avoid another full string allocation for the 16 MB APK block.
    if($b64.Length -lt 16){ Fail-Damaged $tok }
    try { return ,([Convert]::FromBase64String($b64)) } catch { Fail-Damaged $tok }
}
function Ensure-MagiskApk {
    if($script:MagiskApk -and (Test-Path -LiteralPath $script:MagiskApk)){ return }
    # an external APK next to the .cmd already resolved by the caller; otherwise extract the EMBEDDED one
    if($SelfCmd -and (Test-Path -LiteralPath $SelfCmd)){
        $apkBytes=Get-BlockBytes 'APK'
        if((Get-BsrBytesHash $apkBytes) -ne 'fac319d2de262fcfff1684e13e1a5c61c486d2a773a7a8ffcfdbfe6f763a7fd4'){ Fail-Damaged 'APK' }
        $d=$script:WorkDir; New-Item -ItemType Directory -Path $d -Force | Out-Null; $p=Join-Path $d 'magisk.apk'; [System.IO.File]::WriteAllBytes($p,$apkBytes); Assert-Extracted $p $apkBytes.Length 'Magisk APK'; $script:MagiskApk=$p; Say "[*] using embedded Magisk APK ($([Math]::Round((Get-Item -LiteralPath $p).Length/1MB,1)) MB)." DarkGray
    }
    if(-not ($script:MagiskApk -and (Test-Path -LiteralPath $script:MagiskApk))){ throw "Magisk APK not found (pass -MagiskApk or -SelfCmd with an embedded APK)." }
}
function Ensure-BsrSu {
    if($script:BsrSu -and (Test-Path -LiteralPath $script:BsrSu)){ return }
    if($SelfCmd -and (Test-Path -LiteralPath $SelfCmd)){
        $gz=Get-BlockBytes 'BSRSU'
        if($gz.Length -lt 2 -or $gz[0] -ne 0x1F -or $gz[1] -ne 0x8B){ Fail-Damaged 'BSRSU' }   # gzip magic 1F 8B
        try{ $su=Expand-BsrGzip $gz }catch{ Fail-Damaged 'BSRSU' }
        $sha=Get-BsrBytesHash $su
        if($sha -ne $BSR_SU_SHA){ Fail-Damaged 'BSRSU' }                                       # decoded su must match the known-good hash
        $d=$script:WorkDir; New-Item -ItemType Directory -Path $d -Force | Out-Null; $p=Join-Path $d 'bsr_su'; [System.IO.File]::WriteAllBytes($p,$su); Assert-Extracted $p $su.Length 'bootstrap su'; $script:BsrSu=$p
    }
    if(-not ($script:BsrSu -and (Test-Path -LiteralPath $script:BsrSu))){ throw "bootstrap su (bsr_su) not found (pass -BsrSuPath or -SelfCmd)." }
}
function Ensure-Debugfs {
    if($script:Debugfs -and (Test-Path -LiteralPath $script:Debugfs)){ return }
    foreach($c in @((Join-Path $Here 'debugfs\debugfs.exe'), (Join-Path $script:WorkDir 'debugfs\debugfs.exe'))){ if(Test-Path -LiteralPath $c){ $script:Debugfs=$c; return } }
    if($SelfCmd -and (Test-Path -LiteralPath $SelfCmd)){
        $zipBytes=Get-BlockBytes 'DFS'
        if((Get-BsrBytesHash $zipBytes) -ne '008b6006e766d2591c8c7db7bf6d6a0a4b9cd6116b9a8e2737151828eb577632'){ Fail-Damaged 'DFS' }
        $d=Join-Path $script:WorkDir 'debugfs'
        [void][IO.Directory]::CreateDirectory($d)
        $zip=Join-Path $d '_d.zip'
        [IO.File]::WriteAllBytes($zip,$zipBytes)
        try { Expand-BsrZip $zip $d } finally { Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue }
        $exe=Join-Path $d 'debugfs.exe'; Assert-Extracted $exe $null 'debugfs.exe'; $script:Debugfs=$exe

    }
    if(-not ($script:Debugfs -and (Test-Path -LiteralPath $script:Debugfs))){ throw "debugfs.exe not found (pass -Debugfs or -SelfCmd)." }
}
__BSR_PROBE_END__
#>
