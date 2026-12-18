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
    Commit=$env:GITHUB_SHA
    RooterSHA256=(Get-FileHash -LiteralPath (Join-Path $PSScriptRoot '..\blueStackRoot.cmd') -Algorithm SHA256).Hash.ToLowerInvariant()
    ImageOS=$env:ImageOS;ImageVersion=$env:ImageVersion
    Windows=(Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,BuildNumber,OSArchitecture)
    PowerShell=$PSVersionTable.PSVersion.ToString()
    Defender=($status | Select-Object AMServiceEnabled,AntivirusEnabled,RealTimeProtectionEnabled,BehaviorMonitorEnabled,IoavProtectionEnabled,IsTamperProtected,AMRunningMode,AMProductVersion,AMEngineVersion,AntivirusSignatureVersion)
    Service=(Get-Service -Name WinDefend | Select-Object Name,Status,StartType)
    Preferences=(Get-MpPreference | Select-Object ExclusionPath,ExclusionProcess,ExclusionExtension,DisableRealtimeMonitoring,DisableBehaviorMonitoring,DisableIOAVProtection,DisableScriptScanning,DisableLocalAdminMerge)
}
$capability | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $evidence 'capability.json') -Encoding UTF8
$capability | ConvertTo-Json -Depth 6 | Write-Output

$repo=Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'tools\bsr_host.ps1')
. (Join-Path $repo 'tools\bsr_defender.ps1')
$results=New-Object System.Collections.Generic.List[object]
function Assert-BsrCi([bool]$Condition,[string]$Name){
    $results.Add([pscustomobject]@{Name=$Name;Passed=$Condition;Time=(Get-Date -Format o)})
    $results | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $evidence 'results.json') -Encoding UTF8
    if(-not $Condition){throw "FAIL: $Name"}
    Write-Output "PASS: $Name"
}
function Write-BsrEicar([string]$Path){
    # Official harmless 68-byte antivirus test string. It is never executed.
    $test='X5O!P%@AP[4\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*'
    [IO.File]::WriteAllBytes($Path,[Text.Encoding]::ASCII.GetBytes($test))
}
function Get-BsrCiDetection([string]$Path){
    @(Get-MpThreatDetection -ErrorAction Stop | Where-Object {
        @($_.Resources | Where-Object {$_ -match [regex]::Escape($Path)}).Count -gt 0
    })
}
function Get-BsrCiUnrelatedPreferences {
    Get-MpPreference -ErrorAction Stop |
        Select-Object ExclusionProcess,ExclusionExtension,DisableRealtimeMonitoring,DisableBehaviorMonitoring,DisableIOAVProtection,DisableScriptScanning,DisableLocalAdminMerge |
        ConvertTo-Json -Depth 4 -Compress
}
function Invoke-BsrCiMenu($StartInfo,[string]$Choices,[string]$LogName,[int]$TimeoutSec=120){
    $originalInput=[Console]::InputEncoding
    $process=$null
    try{
        # A BOM becomes part of the first menu selection on hosted Windows.
        [Console]::InputEncoding=New-Object Text.UTF8Encoding($false)
        $process=[Diagnostics.Process]::Start($StartInfo)
        $stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync()
        $process.StandardInput.WriteLine($Choices);$process.StandardInput.Close()
        if(-not $process.WaitForExit($TimeoutSec*1000)){throw "Standalone menu timed out ($LogName)."}
        $output=$stdout.GetAwaiter().GetResult()+$stderr.GetAwaiter().GetResult()
        [IO.File]::WriteAllText((Join-Path $evidence $LogName),$output)
        [pscustomobject]@{ExitCode=$process.ExitCode;Output=$output}
    }finally{
        [Console]::InputEncoding=$originalInput
        if($process){
            if(-not $process.HasExited){$null=Invoke-BsrNative taskkill.exe @('/PID',[string]$process.Id,'/T','/F') 20}
            $process.Dispose()
        }
    }
}
$testRoot=Join-Path $env:SystemDrive ('bsr_defender_ci_'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testRoot)
try{
    # Hosted images deliberately disable scanning and exclude C:/D:. Remove
    # those test-host defaults and enable protection before claiming coverage.
    # These calls are unreachable outside an explicitly opted-in hosted job.
    Set-MpPreference -DisableRealtimeMonitoring $false -DisableBehaviorMonitoring $false -DisableIOAVProtection $false -DisableScriptScanning $false -ErrorAction Stop
    foreach($entry in @($capability.Preferences.ExclusionPath | Where-Object {$_ -in 'C:\','D:\'})){
        Remove-MpPreference -ExclusionPath $entry -ErrorAction Stop
    }
    try{Update-MpSignature -ErrorAction Stop}catch{Write-Warning "Signature update unavailable: $($_.Exception.Message)"}
    # Definition/platform updates can restart the service and CIM provider.
    # Require both status and the verification endpoint to settle afterward.
    $probe=Join-Path $testRoot 'readiness.txt'
    [IO.File]::WriteAllText($probe,'readiness probe')
    $ready=$false;$lastReadinessError=''
    for($attempt=0;$attempt -lt 60;$attempt++){
        try{
            $active=Get-MpComputerStatus -ErrorAction Stop
            if($active.AntivirusEnabled -and $active.RealTimeProtectionEnabled){
                $context=New-BsrDefenderContext
                if(-not $context.Active){$lastReadinessError=$context.Reason}
                elseif(-not (Test-BsrDefenderExclusion $context $probe)){$ready=$true;break}
                else{$lastReadinessError='The readiness probe still has inherited exclusion coverage.'}
            }else{$lastReadinessError='Antivirus or real-time scanning is still inactive.'}
        }catch{$lastReadinessError=$_.Exception.Message}
        Start-Sleep -Seconds 2
    }
    if(-not $ready){throw "Defender did not become ready after CI setup: $lastReadinessError"}
    $active | Select-Object AMProductVersion,AMEngineVersion,AntivirusSignatureVersion,AntivirusSignatureLastUpdated,RealTimeProtectionEnabled,BehaviorMonitorEnabled,IoavProtectionEnabled,IsTamperProtected |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $evidence 'active-status.json') -Encoding UTF8
    Assert-BsrCi ($active.AntivirusEnabled -and $active.RealTimeProtectionEnabled) 'real Defender antivirus and real-time scanning are active'
    Assert-BsrCi $context.Active 'production detector recognizes the real active backend'
    $control=Join-Path $testRoot 'outside-control.txt'
    [IO.File]::WriteAllText($control,'ordinary baseline')
    Assert-BsrCi (-not (Test-BsrDefenderExclusion $context $control)) 'control file has no inherited CI exclusion'
    try{Write-BsrEicar $control}catch{Write-Output "Control write was intercepted: $($_.Exception.Message)"}
    $detected=@()
    for($attempt=0;$attempt -lt 30;$attempt++){
        $detected=@(Get-BsrCiDetection $control)
        if($detected.Count -and -not [IO.File]::Exists($control)){break}
        Start-Sleep -Seconds 2
    }
    Assert-BsrCi ($detected.Count -gt 0 -and -not [IO.File]::Exists($control)) 'unexcluded harmless EICAR control is detected and removed'

    $protectedFile=Join-Path $testRoot ("protected O'Brien [1] & ! "+[char]0xe9+'.txt')
    [IO.File]::WriteAllText($protectedFile,'ordinary baseline')
    $sentinel=Join-Path $testRoot 'existing-user-setting.txt'
    [IO.File]::WriteAllText($sentinel,'existing setting')
    Add-MpPreference -ExclusionPath $sentinel -ErrorAction Stop
    $beforeProtection=Get-MpComputerStatus
    $beforePreferences=Get-BsrCiUnrelatedPreferences
    Set-BsrDefenderCoverage $context -Files @($protectedFile)
    Assert-BsrCi (Test-BsrDefenderExclusion $context $protectedFile) 'production addition creates effective exact-file coverage'
    $beforeCount=@((Get-MpPreference).ExclusionPath).Count
    Set-BsrDefenderCoverage $context -Files @($protectedFile,$protectedFile.ToUpperInvariant())
    Assert-BsrCi (@((Get-MpPreference).ExclusionPath).Count -eq $beforeCount) 'existing coverage and differently cased duplicates are reused'
    Assert-BsrCi (Test-BsrDefenderExclusion $context $sentinel) 'pre-existing user exclusion is preserved'
    Write-BsrEicar $protectedFile
    Start-Sleep -Seconds 4
    Assert-BsrCi ([IO.File]::Exists($protectedFile) -and (Get-Item -LiteralPath $protectedFile).Length -eq 68 -and @(Get-BsrCiDetection $protectedFile).Count -eq 0) 'exact excluded file survives active real-time scanning'
    # Remove only this test-file entry to prove the retained bytes are actually
    # detectable and were not merely skipped because the engine was inactive.
    Remove-MpPreference -ExclusionPath $protectedFile -ErrorAction Stop
    $removed=$false
    for($attempt=0;$attempt -lt 20;$attempt++){
        if(-not (Test-BsrDefenderExclusion $context $protectedFile)){$removed=$true;break}
        Start-Sleep -Milliseconds 500
    }
    Assert-BsrCi $removed 'test removal makes the same file eligible for scanning'
    try{Start-MpScan -ScanType CustomScan -ScanPath $protectedFile -ErrorAction Stop}catch{Write-Output "Control scan result: $($_.Exception.Message)"}
    for($attempt=0;$attempt -lt 30;$attempt++){
        if(@(Get-BsrCiDetection $protectedFile).Count -gt 0 -and -not [IO.File]::Exists($protectedFile)){break}
        Start-Sleep -Seconds 2
    }
    Assert-BsrCi (@(Get-BsrCiDetection $protectedFile).Count -gt 0 -and -not [IO.File]::Exists($protectedFile)) 'same EICAR bytes are detected after test exclusion removal'

    $runtime=Initialize-BsrRuntimeRoot
    Set-BsrDefenderCoverage $context -RuntimeRoot $runtime
    $session=New-BsrRuntimeSession $runtime 'session'
    $runtimeProbe=Join-Path $session 'runtime-control.txt'
    Write-BsrEicar $runtimeProbe
    Start-Sleep -Seconds 3
    Assert-BsrCi ([IO.File]::Exists($runtimeProbe) -and (Test-BsrDefenderExclusion $context $runtimeProbe)) 'private session inherits the verified stable runtime exclusion'
    $acl=Get-Acl -LiteralPath $runtime
    $allow=@($acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]) | Where-Object AccessControlType -eq 'Allow')
    Assert-BsrCi ($acl.AreAccessRulesProtected -and @($allow | Where-Object {$_.IdentityReference.Value -notin @('S-1-5-18','S-1-5-32-544')}).Count -eq 0) 'persistent runtime directory allows only administrators and SYSTEM'
    Remove-BsrRuntimeSession $session $runtime
    Assert-BsrCi (-not [IO.Directory]::Exists($session) -and (Test-BsrDefenderExclusion $context $runtime)) 'session files are cleaned while requested exclusion remains'

    # Start the exact standalone distribution. Input is explicitly BOM-free.
    $rooterDirectory=Join-Path $testRoot ("Standalone [1] & O'Brien ! "+[char]0xe9)
    [void][IO.Directory]::CreateDirectory($rooterDirectory)
    $rooter=Join-Path $rooterDirectory 'blueStackRoot.cmd'
    Copy-Item -LiteralPath (Join-Path $repo 'blueStackRoot.cmd') -Destination $rooter
    # Extract the actual shipped components into the protected runtime and run
    # the native tool on the x64 platforms supported by the emulator.
    . (Join-Path $repo 'tools\bsr_build.ps1')
    $payloadSession=New-BsrRuntimeSession $runtime 'session'
    try{
        $payloads=& {
            $SelfCmd=$rooter;$Here=$payloadSession
            $script:WorkDir=$payloadSession
            $script:MagiskApk=$null;$script:BsrSu=$null;$script:Debugfs=$null
            $script:SelfCmdTextCache=@{};$script:SelfReadCount=0
            function Say($message,$color){Write-Host $message}
            $source=Get-BsrProbeSource (Get-BsrEmbeddedText ([IO.File]::ReadAllBytes($rooter)) 'MAGISK')
            . ([scriptblock]::Create($source))
            Ensure-MagiskApk;Ensure-BsrSu;Ensure-Debugfs
            [pscustomobject]@{Apk=$script:MagiskApk;Bootstrap=$script:BsrSu;Debugfs=$script:Debugfs}
        }
        Assert-BsrCi ((Get-BsrFileHash $payloads.Apk) -eq 'fac319d2de262fcfff1684e13e1a5c61c486d2a773a7a8ffcfdbfe6f763a7fd4' -and
            (Get-BsrFileHash $payloads.Bootstrap) -eq '7eb6380ee26ce0b68d9f3f23ac04f50e0dfdd49359ef17d1a4978be1795913dd') 'actual bundled APK and bootstrap survive extraction with their pinned hashes'
        if($env:RUNNER_ARCH -eq 'X64'){
            $tool=Invoke-BsrNative $payloads.Debugfs @('-V') 20
            Assert-BsrCi ($tool.ExitCode -eq 0 -and $tool.Output -match 'debugfs') 'bundled debugfs and DLLs execute with active Defender'
            $oldTemp=$env:TEMP;$oldTmp=$env:TMP
            try{
                $env:TEMP=$payloadSession;$env:TMP=$payloadSession
                $arguments=@('-NoProfile','-File',(Join-Path $repo 'tests\Run-E2E.ps1'),'-Cmd',$rooter,'-Debugfs',$payloads.Debugfs)
                $mkeCandidates=@((Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\mke2fs.exe'))
                if($env:ANDROID_HOME){$mkeCandidates+=@(Join-Path $env:ANDROID_HOME 'platform-tools\mke2fs.exe')}
                $mke=@($mkeCandidates | Where-Object {[IO.File]::Exists($_)} | Select-Object -First 1)
                if($mke.Count){$arguments+=@('-Mke2fs',$mke[0])}
                $diskTest=Invoke-BsrNative powershell.exe $arguments 180
                [IO.File]::WriteAllText((Join-Path $evidence 'scratch-vhd.log'),$diskTest.Output)
                Assert-BsrCi ($diskTest.ExitCode -eq 0 -and $diskTest.Output -match 'VHD carve \+ write-back is byte-identical') 'real disposable VHD writeback is intact with active Defender'
                if($mke.Count){Assert-BsrCi ($diskTest.Output -match 'PASS=6\s+FAIL=0\s+SKIP=0') 'full disposable ext4 install and removal pass with active Defender'}
            }finally{$env:TEMP=$oldTemp;$env:TMP=$oldTmp}
        }else{Write-Output 'Native emulator payload execution is outside the Windows ARM Defender-only scope.'}
    }finally{Remove-BsrRuntimeSession $payloadSession $runtime}
    $info=New-Object Diagnostics.ProcessStartInfo
    $info.FileName=$env:ComSpec;$info.Arguments='/d /v:off /c ""'+$rooter+'""'
    $info.UseShellExecute=$false;$info.CreateNoWindow=$true
    $info.RedirectStandardInput=$true;$info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
    for($run=1;$run -le 2;$run++){
        $menu=Invoke-BsrCiMenu $info '0' "standalone-$run.log"
        Assert-BsrCi ($menu.ExitCode -eq 0 -and $menu.Output -match '(?s)Defender coverage verified.*Defender exclusions stay in place.*Android 13') "standalone run $run verifies protection before showing its menu"
        Assert-BsrCi (Test-BsrDefenderExclusion $context $rooter) "standalone run $run retains its exact script exclusion after exit"
        $count=@((Get-MpPreference).ExclusionPath).Count
        if($run -eq 1){$firstCount=$count}else{Assert-BsrCi ($count -eq $firstCount) 'repeated standalone launches do not grow the exclusion list'}
    }
    Assert-BsrCi (-not (Test-BsrDefenderExclusion $context $rooterDirectory)) 'script exemption does not exempt its containing download directory'
    Assert-BsrCi ((Get-BsrFileHash $rooter) -ceq (Get-BsrFileHash (Join-Path $repo 'blueStackRoot.cmd'))) 'real-time-protected standalone build retains the exact distribution bytes'

    $interrupted=Join-Path $rooterDirectory 'interrupted.cmd'
    Copy-Item -LiteralPath $rooter -Destination $interrupted
    $info.Arguments='/d /v:off /c ""'+$interrupted+'""'
    $process=[Diagnostics.Process]::Start($info)
    try{
        $stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync()
        $covered=$false
        for($attempt=0;$attempt -lt 30;$attempt++){
            if(Test-BsrDefenderExclusion $context $interrupted){$covered=$true;break}
            if($process.HasExited){break}
            Start-Sleep -Seconds 1
        }
        Assert-BsrCi ($covered -and -not $process.HasExited) 'running standalone launcher establishes coverage before user input'
        $terminated=Invoke-BsrNative taskkill.exe @('/PID',[string]$process.Id,'/T','/F') 20
        Assert-BsrCi ($terminated.ExitCode -eq 0 -and $process.WaitForExit(10000)) 'owned test launcher process tree is forcibly interrupted'
        Assert-BsrCi ((Test-BsrDefenderExclusion $context $interrupted) -and (Test-BsrDefenderExclusion $context $runtime)) 'requested persistent exclusions survive forced launcher termination'
    }finally{
        if(-not $process.HasExited){$null=Invoke-BsrNative taskkill.exe @('/PID',[string]$process.Id,'/T','/F') 20}
        $process.Dispose()
        $info.Arguments='/d /v:off /c ""'+$rooter+'""'
    }

    # Resolve an isolated BlueStacks-shaped layout through the real launcher.
    # Its invalid disk forces a stop before patching or booting anything.
    $layout=Join-Path $testRoot 'BlueStacks fixture'
    $instanceFolder=Join-Path $layout 'Engine\Pie64'
    $peerFolder=Join-Path $layout 'Engine\Tiramisu64'
    foreach($folder in @($layout,$instanceFolder,$peerFolder)){[void][IO.Directory]::CreateDirectory($folder)}
    $configuration=Join-Path $layout 'bluestacks.conf'
    [IO.File]::WriteAllText($configuration,'bst.instance.Pie64.enable_root_access="0"')
    $disk=Join-Path $instanceFolder 'Root.vhd'
    $dataDisk=Join-Path $instanceFolder 'Data.vhdx'
    $player=Join-Path $layout 'HD-Player.exe'
    $peerDisk=Join-Path $peerFolder 'Data.vhdx'
    foreach($path in @($disk,$dataDisk,$player,$peerDisk,(Join-Path $layout 'HD-Adb.exe'))){[IO.File]::WriteAllText($path,'harmless invalid fixture')}
    [IO.File]::WriteAllText((Join-Path $instanceFolder 'Pie64.bstk'),'<VirtualBox><HardDisk location="Root.vhd"/><HardDisk location="Data.vhdx"/></VirtualBox>')
    [IO.File]::WriteAllText((Join-Path $rooterDirectory 'bluestacksconfig.txt'),$layout)
    $beforeFiles=@{}
    foreach($path in @($disk,$dataDisk,$player,$configuration)){$beforeFiles[$path]=Get-BsrFileHash $path}
    $choices="1`r`n`r`n0"
    $pathsBefore=@((Get-MpPreference).ExclusionPath)
    $operationLock=Enter-BsrOperationLock
    try{$busy=Invoke-BsrCiMenu $info $choices 'standalone-busy.log'}
    finally{$operationLock.ReleaseMutex();$operationLock.Dispose()}
    Assert-BsrCi ($busy.ExitCode -ne 0 -and $busy.Output -match 'Another blueStackRoot operation is running') 'a competing operation is refused at the lock'
    $pathsAfter=@((Get-MpPreference).ExclusionPath)
    Assert-BsrCi ($pathsBefore -contains $sentinel -and @(Compare-Object $pathsBefore $pathsAfter).Count -eq 0) 'a refused action leaves the path exclusion list unchanged'

    $preflight=Invoke-BsrCiMenu $info $choices 'standalone-preflight.log' 180
    Assert-BsrCi ($preflight.ExitCode -ne 0 -and $preflight.Output -match 'Truncated|Unknown disk content|detected Unknown') 'real standalone pipeline reaches the disk preflight and rejects the invalid fixture'
    foreach($path in @($disk,$dataDisk,$player)){
        Assert-BsrCi (Test-BsrDefenderExclusion $context $path) ("actual selected target has effective coverage: "+[IO.Path]::GetFileName($path))
    }
    Assert-BsrCi (-not (Test-BsrDefenderExclusion $context $peerDisk)) 'other Android instance data receives no exclusion'
    Assert-BsrCi (-not (Test-BsrDefenderExclusion $context $layout)) 'the BlueStacks install/data directory itself receives no exclusion'
    $unchanged=$true
    foreach($path in $beforeFiles.Keys){if((Get-BsrFileHash $path) -cne $beforeFiles[$path]){$unchanged=$false}}
    Assert-BsrCi $unchanged 'failed preflight leaves the player, disks and configuration byte-identical'
    Assert-BsrCi (@(Get-ChildItem -LiteralPath $runtime -Directory | Where-Object Name -match '^(launcher|session)_').Count -eq 0) 'real launcher and orchestrator clean their private session files after failure'
    $afterProtection=Get-MpComputerStatus
    Assert-BsrCi ($afterProtection.RealTimeProtectionEnabled -and $afterProtection.AntivirusEnabled -and $afterProtection.IsTamperProtected -eq $beforeProtection.IsTamperProtected) 'production preparation and standalone runs preserve real-time and tamper-protection state'
    Assert-BsrCi ((Get-BsrCiUnrelatedPreferences) -ceq $beforePreferences) 'process and extension exclusions, scanning preferences and local merge policy remain unchanged'
    Assert-BsrCi (Test-BsrDefenderExclusion $context $sentinel) 'pre-existing user exclusion survives all standalone runs'
    Write-Output "Defender integration complete: $($results.Count) checks passed."
}catch{
    $_ | Out-String | Set-Content -LiteralPath (Join-Path $evidence 'failure.txt') -Encoding UTF8
    throw
}finally{
    try{Get-MpComputerStatus | Select-Object AMProductVersion,AntivirusSignatureVersion,AntivirusEnabled,RealTimeProtectionEnabled,IsTamperProtected |
        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $evidence 'final-status.json') -Encoding UTF8}catch{Write-Warning $_.Exception.Message}
    try{Get-MpPreference | Select-Object ExclusionPath,ExclusionProcess,ExclusionExtension,DisableRealtimeMonitoring,DisableBehaviorMonitoring,DisableIOAVProtection,DisableScriptScanning |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $evidence 'final-preferences.json') -Encoding UTF8}catch{Write-Warning $_.Exception.Message}
    try{Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-Windows Defender/Operational';StartTime=(Get-Date).AddMinutes(-25)} -ErrorAction Stop |
        Select-Object TimeCreated,Id,Message | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $evidence 'events.json') -Encoding UTF8}catch{Write-Warning $_.Exception.Message}
    $mpLog=Join-Path $env:TEMP 'MpCmdRun.log'
    if(Test-Path -LiteralPath $mpLog){Get-Content -LiteralPath $mpLog -Tail 300 | Set-Content -LiteralPath (Join-Path $evidence 'MpCmdRun-tail.log') -Encoding UTF8}
}
