# Defender compatibility helpers. Loading this file does not change settings.
# Exclusions intentionally persist. Only effective missing path coverage is added.

function Get-BsrRuntimeRoot {
    Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'BlueStacksRoot\Runtime'
}

function ConvertTo-BsrExclusionPath([string]$Path) {
    if([string]::IsNullOrWhiteSpace($Path) -or $Path -notmatch '^(?:[A-Za-z]:[\\/]|\\\\)' -or
       $Path.IndexOfAny([char[]]'*?%') -ge 0){throw 'Defender requires an absolute path without wildcards or environment variables.'}
    if($Path.Substring(2).Contains(':')){throw 'Alternate streams cannot be excluded by blueStackRoot.'}
    $full=[IO.Path]::GetFullPath($Path).TrimEnd('\','/')
    if($full -ieq [IO.Path]::GetPathRoot($full).TrimEnd('\','/') -or $full.Substring(2).Contains(':')){
        throw 'Drive roots, share roots and alternate streams cannot be excluded by blueStackRoot.'
    }
    $full
}

function Initialize-BsrRuntimeRoot {
    $root=ConvertTo-BsrExclusionPath (Get-BsrRuntimeRoot)
    $parent=Split-Path -Parent $root
    $admins=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $system=[Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $security=[Security.AccessControl.DirectorySecurity]::new()
    $security.SetAccessRuleProtection($true,$false)
    $security.SetOwner($admins)
    foreach($identity in @($admins,$system)){
        $security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $identity,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    # The persistent excluded directory must not be writable by an unelevated
    # process. Secure its dedicated parent as well, preventing child replacement.
    foreach($directory in @($parent,$root)){
        if(Test-Path -LiteralPath $directory){
            $item=Get-Item -LiteralPath $directory -Force -ErrorAction Stop
            if(-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){
                throw "Unsafe runtime directory: $directory"
            }
            $acl=Get-Acl -LiteralPath $directory -ErrorAction Stop
            if($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin @($admins.Value,$system.Value)){
                throw "The runtime directory has an unexpected owner: $directory"
            }
        }else{
            [void][IO.Directory]::CreateDirectory($directory,$security)
        }
        $item=Get-Item -LiteralPath $directory -Force -ErrorAction Stop
        if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Runtime directory became a reparse point: $directory"}
        Set-Acl -LiteralPath $directory -AclObject $security -ErrorAction Stop
        $actual=Get-Acl -LiteralPath $directory -ErrorAction Stop
        $allow=@($actual.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]) | Where-Object AccessControlType -eq 'Allow')
        if(-not $actual.AreAccessRulesProtected -or
           $actual.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $admins.Value -or
           @($allow | Where-Object {$_.IdentityReference.Value -notin @($admins.Value,$system.Value)}).Count){
            throw "Could not restrict the runtime directory to administrators and SYSTEM: $directory"
        }
    }
    $root
}

function New-BsrRuntimeSession([string]$RuntimeRoot,[ValidateSet('launcher','session')][string]$Kind) {
    $root=ConvertTo-BsrExclusionPath $RuntimeRoot
    $directory=Join-Path $root ($Kind+'_'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($directory)
    $directory
}

function Remove-BsrRuntimeSession([string]$Path,[string]$RuntimeRoot) {
    $full=[IO.Path]::GetFullPath($Path)
    if(-not (Test-SamePath (Split-Path -Parent $full) $RuntimeRoot) -or
       (Split-Path -Leaf $full) -notmatch '^(?:launcher|session)_[a-f0-9]{32}$'){
        throw 'Refusing cleanup outside the private runtime session.'
    }
    if(Test-Path -LiteralPath $full){
        if((Get-Item -LiteralPath $full -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Refusing recursive cleanup of a runtime reparse point.'}
        Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop
    }
}

function Get-BsrDefenderState {
    try{$service=Get-Service -Name WinDefend -ErrorAction Stop}
    catch{
        if($_.FullyQualifiedErrorId -notlike 'NoServiceFoundForGivenName*'){
            throw "Cannot inspect the Defender service: $($_.Exception.Message)"
        }
        $service=$null
    }
    if(-not $service){return [pscustomobject]@{Active=$false;Reason='Microsoft Defender is not installed.';Status=$null}}
    if($service.Status -eq 'Stopped'){
        if($service.StartType -eq 'Automatic'){throw 'Microsoft Defender is Stopped during automatic service startup. Retry after its service has settled.'}
        return [pscustomobject]@{Active=$false;Reason='Microsoft Defender is not running. Defender exclusion coverage is not active.';Status=$null}
    }
    if($service.Status -ne 'Running'){throw "Microsoft Defender is $($service.Status). Retry after its service has settled."}
    try{$status=Get-MpComputerStatus -ErrorAction Stop}
    catch{throw "Cannot verify the running Defender service [$($_.FullyQualifiedErrorId)]: $($_.Exception.Message)"}
    # A missing CIM property is also falsey. Only trust an explicit status.
    if($status.AMServiceEnabled -isnot [bool] -or $status.AntivirusEnabled -isnot [bool]){
        throw 'Cannot verify the running Defender service. Get-MpComputerStatus returned incomplete status.'
    }
    $mode=$status.AMRunningMode
    if(-not $status.AMServiceEnabled -or -not $status.AntivirusEnabled -or
       $mode -in 'Passive','Passive Mode','SxS Passive Mode'){
        return [pscustomobject]@{Active=$false;Reason="Microsoft Defender antivirus is inactive ($($status.AMRunningMode)). Other security products are not configured by this tool.";Status=$status}
    }
    if($mode -ne 'Normal'){
        throw "Cannot verify the running Defender antivirus mode '$mode'. Check the active antivirus provider in Windows Security."
    }
    [pscustomobject]@{Active=$true;Reason='Microsoft Defender antivirus is active.';Status=$status}
}

function Get-BsrDefenderCommand {
    $candidates=New-Object System.Collections.Generic.List[string]
    $servicePath=(Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\WinDefend' -Name ImagePath -ErrorAction SilentlyContinue).ImagePath
    if($servicePath){
        $serviceExe=Get-ExePathFromCommand $servicePath
        if($serviceExe){$candidates.Add((Join-Path (Split-Path -Parent $serviceExe) 'MpCmdRun.exe'))}
    }
    $location=(Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows Defender' -Name InstallLocation -ErrorAction SilentlyContinue).InstallLocation
    $platform=Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'Microsoft\Windows Defender\Platform'
    if(Test-Path -LiteralPath $platform){
        foreach($folder in (Get-ChildItem -LiteralPath $platform -Directory | Sort-Object Name -Descending)){
            $candidates.Add((Join-Path $folder.FullName 'MpCmdRun.exe'))
        }
    }
    if($location){$candidates.Add((Join-Path $location 'MpCmdRun.exe'))}
    $candidates.Add((Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Windows Defender\MpCmdRun.exe'))
    foreach($candidate in ($candidates | Select-Object -Unique)){
        if(-not [IO.File]::Exists($candidate)){continue}
        $version=(Get-Item -LiteralPath $candidate).VersionInfo
        $number=[version]::new($version.FileMajorPart,$version.FileMinorPart,$version.FileBuildPart,$version.FilePrivatePart)
        if($number -lt [version]'4.18.2111.5'){continue}
        $signature=Get-AuthenticodeSignature -LiteralPath $candidate -ErrorAction Stop
        if($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(?:^|,\s*)O=Microsoft Corporation(?:,|$)'){
            throw "Defender verification tool has an unexpected signature: $candidate"
        }
        return $candidate
    }
    throw 'The signed Defender verification tool MpCmdRun.exe was not found. Update or repair Microsoft Defender before continuing.'
}

function New-BsrDefenderContext {
    for($attempt=0;$attempt -lt 5;$attempt++){
        try{$state=Get-BsrDefenderState;break}
        catch{
            if($attempt -eq 4 -or $_.ToString() -notmatch '0x80041013|0x800106b[5a]|0x800706ba|Defender is (?:StartPending|StopPending|Stopped during automatic)'){throw}
            if($attempt -eq 0){Write-Host '[*] Waiting briefly for Defender to finish starting or updating...' -ForegroundColor DarkGray}
            Start-Sleep -Seconds 1
        }
    }
    $command=$null
    if($state.Active){$command=Get-BsrDefenderCommand}
    [pscustomobject]@{Active=$state.Active;Reason=$state.Reason;Command=$command;Added=0;Existing=0}
}

function Test-BsrDefenderExclusion($Context,[string]$Path) {
    for($attempt=0;$attempt -lt 5;$attempt++){
        $result=Invoke-BsrNative $Context.Command @('-CheckExclusion','-Path',$Path) 30
        if($result.ExitCode -in @(0,1) -or $result.Output -notmatch '0x800106b[5a]|0x800706ba' -or $attempt -eq 4){break}
        Start-Sleep -Seconds 1
    }
    if($result.ExitCode -eq 0){return $true}
    if($result.ExitCode -eq 1){return $false}
    throw "Defender could not verify exclusion coverage (exit $($result.ExitCode)): $($result.Output)"
}

function Set-BsrDefenderCoverage($Context,[string[]]$Files=@(),[string]$RuntimeRoot) {
    if(-not $Context.Active){return}
    # Validate the whole request before changing any preferences. The only
    # directory exemption is the dedicated, administrator-owned runtime folder.
    $paths=New-Object System.Collections.Generic.List[string]
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($file in $Files){
        $path=ConvertTo-BsrExclusionPath $file
        if(-not $seen.Add($path)){continue}
        if(-not [IO.File]::Exists($path)){throw "Required file is missing or inaccessible before Defender preparation: $path"}
        $paths.Add($path)
    }
    if($RuntimeRoot){
        $runtime=ConvertTo-BsrExclusionPath $RuntimeRoot
        if(-not (Test-SamePath $runtime (Get-BsrRuntimeRoot)) -or -not [IO.Directory]::Exists($runtime)){
            throw 'Only the dedicated blueStackRoot runtime directory can receive a directory exclusion.'
        }
        $paths.Add($runtime)
    }
    foreach($path in $paths){
        if(Test-BsrDefenderExclusion $Context $path){$Context.Existing++;continue}
        try{
            # Add preserves existing preferences. Never replace the exclusion
            # list, disable protection, or modify ASR / tamper-protection policy.
            Add-MpPreference -ExclusionPath $path -ErrorAction Stop
        }catch{throw "Defender refused the required exclusion for '$path'. No BlueStacks changes should proceed. $($_.Exception.Message)"}
        $verified=$false
        for($attempt=0;$attempt -lt 5;$attempt++){
            if(Test-BsrDefenderExclusion $Context $path){$verified=$true;break}
            if($attempt -lt 4){Start-Sleep -Milliseconds 400}
        }
        if(-not $verified){throw "Defender did not apply the exclusion for '$path'. A managed policy or tamper protection may prevent local changes. BlueStacks changes are blocked."}
        $Context.Added++
        Write-Host (Redact-UserPath "[+] Defender exclusion verified: $path") -ForegroundColor DarkGray
    }
}

function Initialize-BsrDefenderProtection([string]$SelfPath) {
    $runtime=Initialize-BsrRuntimeRoot
    $context=New-BsrDefenderContext
    Set-BsrDefenderCoverage $context -Files @($SelfPath) -RuntimeRoot $runtime
    if($context.Active){Write-Host '[+] Defender coverage verified. Exclusions stay in place for future runs.' -ForegroundColor Green}
    else{Write-Host ('[!] '+$context.Reason) -ForegroundColor Yellow}
    [pscustomobject]@{Context=$context;RuntimeRoot=$runtime}
}

function Get-BsrDefenderTargetFiles([string]$DataRoot,[string]$Install,[string]$Instance,[string]$Vhd) {
    if($Instance -cnotmatch '^[A-Za-z0-9_]+$'){throw 'Invalid instance identifier for Defender preparation.'}
    $engine=[IO.Path]::GetFullPath((Join-Path $DataRoot 'Engine')).TrimEnd('\')+'\'
    $directory=Join-Path $engine $Instance
    $bstk=Join-Path $directory ($Instance+'.bstk')
    $expected=Get-BsrRootImage $DataRoot $Instance
    if(-not (Test-SamePath $expected $Vhd)){throw 'Defender preparation found a conflicting master disk.'}
    $dataFile=$null
    $settings=[Xml.XmlReaderSettings]::new();$settings.DtdProcessing='Prohibit';$settings.XmlResolver=$null
    $reader=[Xml.XmlReader]::Create($bstk,$settings)
    try{
        while($reader.Read()){
            if($reader.NodeType -ne 'Element' -or $reader.LocalName -notin 'HardDisk','Disk'){continue}
            $location=$reader.GetAttribute('location')
            if(-not $location -or [IO.Path]::GetFileName($location) -notmatch '^Data\.(vhdx?|vdi)$'){continue}
            $path=[IO.Path]::GetFullPath([IO.Path]::Combine($directory,$location))
            if($path.StartsWith($engine,[StringComparison]::OrdinalIgnoreCase) -and
               -not (Test-SamePath (Split-Path -Parent $path) $directory)){throw 'The declared data disk belongs to another instance.'}
            if($dataFile -and -not $dataFile.Equals($path,[StringComparison]::OrdinalIgnoreCase)){
                throw 'Expected exactly one data disk. The instance declares conflicting data disks.'
            }
            $dataFile=$path
        }
    }finally{$reader.Dispose()}
    if(-not $dataFile){throw 'Cannot identify exactly one data disk for Defender preparation. Open the intended instance once and retry.'}
    @((Join-Path $Install 'HD-Player.exe'),$Vhd,$dataFile)
}
