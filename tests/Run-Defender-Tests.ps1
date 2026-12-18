# Defender control-flow fixtures. No real antivirus preferences are changed.
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'tools\bsr_host.ps1')
. (Join-Path $repo 'tools\bsr_defender.ps1')
. (Join-Path $PSScriptRoot 'Test-Support.ps1')
$work=[IO.Path]::GetFullPath((Join-Path $env:TEMP ('bsr_defender_test_'+[guid]::NewGuid().ToString('N'))))
[void][IO.Directory]::CreateDirectory($work)
$pass=0;$fail=0
function Check($condition,$message){if($condition){$script:pass++;Write-Host "[PASS] $message"}else{$script:fail++;Write-Host "[FAIL] $message"}}
function Reject([scriptblock]$action,[string]$pattern,[string]$message){$failure='';try{& $action | Out-Null}catch{$failure=$_.Exception.Message};Check ($failure -match $pattern) "$message ($failure)"}
try{
    foreach($path in @('C:\','C:\*','C:\Users\%USERNAME%\test.cmd','relative.cmd','C:\test.cmd:stream','\\server\share\')){
        Reject {ConvertTo-BsrExclusionPath $path} 'absolute|roots|streams' "reject overly broad or ambiguous exclusion $path"
    }
    $file=Join-Path $work ("O'Brien [1] & ! "+[char]0xe9+'.cmd')
    [IO.File]::WriteAllText($file,'fixture')
    Check ((ConvertTo-BsrExclusionPath $file) -ceq $file) 'literal punctuation and Unicode survive normalization'
    & {
        $script:fakeService=[pscustomobject]@{Status='Running'}
        $script:fakeStatus=[pscustomobject]@{AMServiceEnabled=$true;AntivirusEnabled=$true;RealTimeProtectionEnabled=$true;AMRunningMode='Normal'}
        $script:waits=0
        function Start-Sleep {$script:waits++}
        function Get-Service {$script:fakeService}
        function Get-MpComputerStatus {$script:fakeStatus}
        function Get-BsrDefenderCommand {'fixture-MpCmdRun.exe'}
        Check ((New-BsrDefenderContext).Active) 'active Defender creates a verifiable context'
        $script:fakeStatus.RealTimeProtectionEnabled=$false
        Check ((New-BsrDefenderContext).Active) 'on-demand Defender still receives coverage when real-time scanning is off'
        foreach($mode in 'Passive','Passive Mode','SxS Passive Mode'){
            $script:fakeStatus.AMRunningMode=$mode
            Check (-not (New-BsrDefenderContext).Active) "$mode prevents preference changes even with both enabled flags set"
        }
        $script:fakeStatus.AntivirusEnabled=$false;$script:fakeStatus.AMRunningMode='Passive Mode'
        Check (-not (New-BsrDefenderContext).Active) 'passive Defender is reported without claiming active coverage'
        $script:fakeStatus=$null
        Reject {New-BsrDefenderContext} 'Cannot verify' 'an empty provider response is not an inactive antivirus'
        $script:fakeStatus=[pscustomobject]@{AMServiceEnabled=$true;AMRunningMode='Normal'}
        Reject {New-BsrDefenderContext} 'Cannot verify' 'incomplete status blocks preference changes'
        $script:fakeStatus=[pscustomobject]@{AMServiceEnabled=$true;AntivirusEnabled='False';AMRunningMode='Normal'}
        Reject {New-BsrDefenderContext} 'Cannot verify' 'a string cannot stand in for a Boolean status'
        $script:fakeStatus=[pscustomobject]@{AMServiceEnabled=$true;AntivirusEnabled=$true;AMRunningMode='EDR Block Mode'}
        Reject {New-BsrDefenderContext} 'Cannot verify.*EDR Block Mode' 'an ambiguous running mode cannot authorize preference changes'
        $script:fakeService.Status='Stopped'
        Check (-not (New-BsrDefenderContext).Active) 'stopped Defender is reported without changing service settings'
        $script:fakeService=$null
        Check (-not (New-BsrDefenderContext).Active) 'absent Defender does not masquerade as verified protection'
        $script:fakeService=[pscustomobject]@{Status='StartPending'}
        Reject {New-BsrDefenderContext} 'settled' 'transitional service state stops before installation'
        Check ($script:waits -eq 4) 'only transient startup failures wait, with four delays at most'
        $script:fakeService=[pscustomobject]@{Status='Stopped';StartType='Automatic'}
        $script:fakeStatus.AMRunningMode='Normal';$script:waits=0
        function Start-Sleep {$script:waits++;$script:fakeService.Status='Running'}
        Check ((New-BsrDefenderContext).Active -and $script:waits -eq 1) 'automatic startup is retried until the service reports a verifiable state'
        function Get-MpComputerStatus {throw 'fixture denied status query'}
        Reject {New-BsrDefenderContext} 'Cannot verify' 'status failures on a running service fail closed'
        function Get-Service {throw 'fixture service query denied'}
        Reject {New-BsrDefenderContext} 'Cannot inspect' 'service inspection failures cannot masquerade as absent Defender'
    }
    & {
        $context=[pscustomobject]@{Active=$true;Command='fixture';Added=0;Existing=0}
        $script:covered=@{};$script:adds=0;$script:checks=0
        $script:mode='Normal';$script:delay=0
        function Start-Sleep { }
        function Invoke-BsrNative($command,$arguments){
            $script:checks++
            if($script:mode -eq 'CheckFailure'){return [pscustomobject]@{ExitCode=-2147024891;Output='verification denied'}}
            if($script:delay -gt 0){$script:delay--;return [pscustomobject]@{ExitCode=1;Output='not covered'}}
            [pscustomobject]@{ExitCode=if($script:covered[$arguments[2]]){0}else{1};Output='fixture'}
        }
        function Add-MpPreference([string[]]$ExclusionPath){
            $script:adds++
            if($script:mode -eq 'Denied'){throw 'fixture policy denied the write'}
            if($script:mode -ne 'Ignored'){$script:covered[$ExclusionPath[0]]=$true}
            if($script:mode -eq 'Delayed'){$script:delay=2}
        }
        $unrelated='C:\KeepExisting';$script:covered[$unrelated]=$true
        Set-BsrDefenderCoverage $context -Files @($file)
        Check ($script:adds -eq 1 -and $context.Added -eq 1 -and $script:covered[$file]) 'missing file coverage is added and verified'
        Check ($script:covered[$unrelated]) 'existing unrelated coverage remains untouched'
        $before=$script:checks
        Set-BsrDefenderCoverage $context -Files @($file,$file.ToUpperInvariant())
        Check ($script:adds -eq 1 -and $script:checks-$before -eq 1 -and $context.Existing -eq 1) 'recheck a path once per request regardless of case'
        $script:covered.Clear();$script:mode='Ignored';$before=$script:checks
        Reject {Set-BsrDefenderCoverage $context -Files @($file)} 'did not apply' 'a silently ignored addition cannot report success'
        Check (($script:checks-$before) -eq 6) 'ineffective coverage has bounded verification retries'
        $script:mode='Denied'
        Reject {Set-BsrDefenderCoverage $context -Files @($file)} 'refused' 'permission and policy denials retain their cause'
        $script:mode='CheckFailure';$before=$script:adds
        Reject {Set-BsrDefenderCoverage $context -Files @($file)} 'could not verify' 'unknown native verification status fails closed'
        Check ($script:adds -eq $before) 'failed verification does not guess or add a broader exclusion'
        $script:mode='Delayed'
        Set-BsrDefenderCoverage $context -Files @($file)
        Check ($script:covered[$file] -and $context.Added -eq 2) 'a delayed Defender update is confirmed before proceeding'
        $script:covered.Clear();$before=$script:adds;$checksBefore=$script:checks
        Reject {Set-BsrDefenderCoverage $context -Files @($file,(Join-Path $work 'missing.cmd'))} 'missing' 'validate every file before adding any coverage'
        Check ($script:adds -eq $before -and $script:checks -eq $checksBefore) 'invalid input stops before checking or changing the first path'
        Reject {Set-BsrDefenderCoverage $context -Files @($work)} 'missing' 'a general directory cannot enter through the file list'
        Reject {Set-BsrDefenderCoverage $context -RuntimeRoot $work} 'dedicated' 'an arbitrary directory cannot replace the dedicated runtime root'
        $context.Active=$false;$before=$script:checks
        $literal=Join-Path $work '100% literal.cmd'
        [IO.File]::WriteAllText($literal,'fixture')
        Set-BsrDefenderCoverage $context -Files @($literal)
        Check ($script:checks -eq $before) 'inactive Defender skips exclusion-specific validation and commands'
    }
    & {
        $context=[pscustomobject]@{Command='fixture'};$script:transientCalls=0
        function Start-Sleep { }
        function Invoke-BsrNative {
            $script:transientCalls++
            if($script:transientCalls -lt 3){return [pscustomobject]@{ExitCode=2;Output='[Failed][0x800106b5] The interface is unknown.'}}
            [pscustomobject]@{ExitCode=0;Output='covered'}
        }
        Check ((Test-BsrDefenderExclusion $context $file) -and $script:transientCalls -eq 3) 'temporary Defender update/RPC failures recover through bounded read-only retries'
        $script:transientCalls=0
        function Invoke-BsrNative {$script:transientCalls++;[pscustomobject]@{ExitCode=2;Output='0x800106ba'}}
        Reject {Test-BsrDefenderExclusion $context $file} 'could not verify' 'persistent backend failure still blocks verification'
        Check ($script:transientCalls -eq 5) 'backend readiness retries have a fixed upper bound'
    }
    $data=Join-Path $work 'Data';$install=Join-Path $work 'Install'
    $target=Join-Path $data 'Engine\Pie64_2';$master=Join-Path $data 'Engine\Pie64'
    foreach($folder in @($install,$target,$master)){[void][IO.Directory]::CreateDirectory($folder)}
    $vhd=Join-Path $master 'Root.vhd';$dataDisk=Join-Path $target 'Data.vhdx'
    foreach($path in @($vhd,$dataDisk,(Join-Path $install 'HD-Player.exe'))){[IO.File]::WriteAllText($path,'fixture')}
    $bstk=Join-Path $target 'Pie64_2.bstk'
    [IO.File]::WriteAllText($bstk,'<VirtualBox><HardDisk location="../Pie64/Root.vhd"/><HardDisk location="Data.vhdx"/></VirtualBox>')
    $targets=@(Get-BsrDefenderTargetFiles $data $install 'Pie64_2' $vhd)
    Check ($targets.Count -eq 3 -and $targets -contains $vhd -and $targets -contains $dataDisk) 'target coverage includes only the player, actual shared master and selected data disk'
    [IO.File]::WriteAllText($bstk,'<VirtualBox><HardDisk location="Data.vhdx"/><Disk location="./DATA.VHDX"/></VirtualBox>')
    $targets=@(Get-BsrDefenderTargetFiles $data $install 'Pie64_2' $vhd)
    Check ($targets.Count -eq 3 -and $targets -contains $dataDisk) 'equivalent data disk declarations identify a single Windows path'
    [IO.File]::WriteAllText($bstk,'<VirtualBox><HardDisk location="Data.vhdx"/><Disk location="Data.vdi"/></VirtualBox>')
    Reject {Get-BsrDefenderTargetFiles $data $install 'Pie64_2' $vhd} 'exactly one' 'distinct data mappings remain ambiguous'
    [IO.File]::WriteAllText($bstk,'<VirtualBox><HardDisk location="../Pie64/Root.vhd"/><HardDisk location="../Pie64/Data.vhdx"/></VirtualBox>')
    Reject {Get-BsrDefenderTargetFiles $data $install 'Pie64_2' $vhd} 'another instance' 'peer data disks are never silently excluded'
    [IO.File]::WriteAllText($bstk,'<VirtualBox><HardDisk location="../Pie64/Root.vhd"/></VirtualBox>')
    Reject {Get-BsrDefenderTargetFiles $data $install 'Pie64_2' $vhd} 'exactly one' 'missing data mapping fails before a host mutation'
    Reject {Get-BsrDefenderTargetFiles $data $install 'Pie64_2' $dataDisk} 'conflicting' 'a different supplied master is rejected'
    [IO.File]::WriteAllText($bstk,'<!DOCTYPE v [<!ENTITY x SYSTEM "file:///C:/fixture">]><v>&x;</v>')
    Reject {Get-BsrDefenderTargetFiles $data $install 'Pie64_2' $vhd} 'DTD|prohibited' 'XML external entities are prohibited'

    # Exercise the real launcher ordering using harmless injected dependencies.
    $bytes=[IO.File]::ReadAllBytes((Join-Path $repo 'blueStackRoot.cmd'))
    . (Join-Path $repo 'tools\bsr_build.ps1')
    $launcher=Get-BsrEmbeddedText $bytes 'LAUNCHER'
    & {
        $savedSelf=$env:BSR_SELF
        try{
            $env:BSR_SELF=Join-Path $repo 'blueStackRoot.cmd'
            . ([scriptblock]::Create($launcher))
            $script:extractionStarted=$false
            function Set-BsrDefenderCoverage {throw 'fixture coverage refused'}
            function New-BsrRuntimeSession {$script:extractionStarted=$true;throw 'should not extract'}
            $script:defenderProtection=[pscustomobject]@{Context=[pscustomobject]@{Active=$true};RuntimeRoot=$work}
            Reject {Initialize-LauncherScripts} 'coverage refused' 'launcher refuses extraction before unverified protection'
            Check (-not $script:extractionStarted) 'no runtime session or payload starts after coverage refusal'
            function Resolve-LauncherPaths { @{BSR_INSTANCE='Pie64_2'} }
            function Get-BsrDefenderTargetFiles {throw 'unexpected target processing before the operation lock'}
            function Say {throw 'ready to dispatch'}
            Reject {Invoke-LauncherAction 'Pie64' -Undo} 'ready to dispatch' 'launcher leaves target preferences to the locked operation'
        }finally{$env:BSR_SELF=$savedSelf}
    }
    & {
        . (Join-Path $repo 'tools\bsr_magisk.ps1')
        $events=New-Object System.Collections.Generic.List[string]
        function Initialize-BsrDefenderProtection {
            [pscustomobject]@{Context=[pscustomobject]@{Active=$true};RuntimeRoot=$work}
        }
        function Get-BsrDefenderTargetFiles { 'player','master','data' }
        function Set-BsrDefenderCoverage($Context,[string[]]$Files,$RuntimeRoot){
            if($RuntimeRoot){
                if($RuntimeRoot -ne $work -or $Files.Count -ne 4){throw 'wrong stage targets'}
                $events.Add('recheck')
                if($refuse){throw 'fixture policy changed'}
            }else{$events.Add(($Files -join '+'))}
        }
        function Do-Prep {$events.Add('prep')}
        function Do-Data {$events.Add('data')}
        function Do-Clean {$events.Add('clean')}
        function Do-Finalize {$events.Add('finalize')}
        function Do-Verify {$events.Add('verify')}
        $MagiskApk='external.apk';$Action='Undo'
        Initialize-BsrActionProtection
        Check (($events -join ',') -eq 'player+master+data') 'undo never adds an unused external APK'
        $events.Clear();$Action='Auto';$refuse=$false
        Initialize-BsrActionProtection
        Invoke-BsrAuto
        Check (($events -join ',') -eq 'player+master+data+external.apk,prep,recheck,data,recheck,clean,recheck,finalize,verify') 'one initial target check precedes Prep and later changes have fresh checks'
        $events.Clear();$refuse=$true
        Reject {Invoke-BsrAuto} 'fixture policy changed' 'a policy failure between stages stops Auto'
        Check (($events -join ',') -eq 'prep,recheck') 'no later stage runs after the failed check'
    }
    $source=[IO.File]::ReadAllText((Join-Path $repo 'tools\bsr_defender.ps1'))
    Check ($source -notmatch '\b(?:Set|Remove)-MpPreference\b|DisableRealtimeMonitoring|DisableBehaviorMonitoring|Set-Service|Stop-Service') 'production helper changes only path exclusions and leaves protection enabled'
}catch{$fail++;Write-Host "[FAIL] $_";Write-Host $_.ScriptStackTrace}
finally{Remove-BsrTestDirectory $work}
Write-Host "RESULT: $pass passed, $fail failed"
exit ([int]($fail -gt 0))
