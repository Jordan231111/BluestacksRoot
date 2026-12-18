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
        function Get-Service {$script:fakeService}
        function Get-MpComputerStatus {$script:fakeStatus}
        function Get-BsrDefenderCommand {'fixture-MpCmdRun.exe'}
        Check ((New-BsrDefenderContext).Active) 'active Defender creates a verifiable context'
        $script:fakeStatus.RealTimeProtectionEnabled=$false
        Check ((New-BsrDefenderContext).Active) 'on-demand Defender still receives coverage when real-time scanning is off'
        $script:fakeStatus.AntivirusEnabled=$false;$script:fakeStatus.AMRunningMode='Passive Mode'
        Check (-not (New-BsrDefenderContext).Active) 'passive Defender is reported without claiming active coverage'
        $script:fakeService.Status='Stopped'
        Check (-not (New-BsrDefenderContext).Active) 'stopped Defender is reported without changing service settings'
        $script:fakeService=$null
        Check (-not (New-BsrDefenderContext).Active) 'absent Defender does not masquerade as verified protection'
        $script:fakeService=[pscustomobject]@{Status='StartPending'}
        Reject {New-BsrDefenderContext} 'settled' 'transitional service state stops before installation'
        $script:fakeService.Status='Running'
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
        Set-BsrDefenderCoverage $context -Files @($file,$file.ToUpperInvariant())
        Check ($script:adds -eq 1) 'repeated and differently cased requests add no duplicate exclusions'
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
        $before=$script:adds
        Reject {Set-BsrDefenderCoverage $context -Files @($file,(Join-Path $work 'missing.cmd'))} 'missing' 'validate every file before adding any coverage'
        Check ($script:adds -eq $before) 'a failed input precondition leaves preferences unchanged'
        Reject {Set-BsrDefenderCoverage $context -Files @($work)} 'missing' 'a general directory cannot enter through the file list'
        Reject {Set-BsrDefenderCoverage $context -RuntimeRoot $work} 'dedicated' 'an arbitrary directory cannot replace the dedicated runtime root'
        $context.Active=$false;$before=$script:checks
        Set-BsrDefenderCoverage $context -Files @($file)
        Check ($script:checks -eq $before) 'inactive Defender does not execute preference or verification commands'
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
        }finally{$env:BSR_SELF=$savedSelf}
    }
    $source=[IO.File]::ReadAllText((Join-Path $repo 'tools\bsr_defender.ps1'))
    Check ($source -notmatch '\b(?:Set|Remove)-MpPreference\b|DisableRealtimeMonitoring|DisableBehaviorMonitoring|Set-Service|Stop-Service') 'production helper changes only path exclusions and leaves protection enabled'
}catch{$fail++;Write-Host "[FAIL] $_";Write-Host $_.ScriptStackTrace}
finally{Remove-BsrTestDirectory $work}
Write-Host "RESULT: $pass passed, $fail failed"
exit ([int]($fail -gt 0))
