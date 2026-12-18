# Embedded entry point for blueStackRoot.cmd. No repository files are required.
param([string]$DistributionText)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$selfPath = $env:BSR_SELF
$homeDir = Split-Path -Parent $selfPath
$selfText = if ($DistributionText) { $DistributionText } else { [IO.File]::ReadAllText($selfPath) }

function Get-LauncherBlock([string]$Name) {
    $begin = '__BSR_' + $Name + '_BEGIN__'
    $end = '__BSR_' + $Name + '_END__'
    $pattern = '(?m)^' + [regex]::Escape($begin) + '\r?$'
    $match = [regex]::Match($selfText, $pattern)
    if (-not $match.Success) { throw "Embedded $Name block is missing. Re-download the complete blueStackRoot.cmd." }
    $start = $selfText.IndexOf([char]10, $match.Index) + 1
    $stop = $selfText.IndexOf($end, $start, [StringComparison]::Ordinal)
    if ($start -le 0 -or $stop -le $start) { throw "Embedded $Name block is incomplete." }
    return $selfText.Substring($start, $stop - $start)
}
. ([scriptblock]::Create((Get-LauncherBlock 'HOST')))
. ([scriptblock]::Create((Get-LauncherBlock 'DEFENDER')))

function Say([string]$Message, [string]$Color='Gray') { Write-Host (Redact-UserPath $Message) -ForegroundColor $Color }

$configPath = Join-Path $homeDir 'bluestacksconfig.txt'
$script:customPath = if (Test-Path -LiteralPath $configPath) { ([IO.File]::ReadAllText($configPath)).Trim() } else { '' }

function Update-LauncherLayout {
    # Use the same read-only discovery as the engine. An uninstall entry and
    # the product key can describe one installation. Never count raw records.
    try {
        $layout = Resolve-BsrLayout -CustomPath $script:customPath
    } catch {
        # A missing or ambiguous pair must leave option 8 available. Retain
        # only a validated manual selection, never half of the previous pair.
        $layout = $null
        if ($script:customPath) {
            try {
                $layout = [pscustomobject]@{
                    Install = Get-InstallRootFromPath $script:customPath
                    Data = Get-DataRootFromPath $script:customPath
                }
            } catch { } # A hand-edited path can contain invalid characters.
        }
    }
    $script:installDir = [string]$layout.Install
    $script:dataDir = [string]$layout.Data
}

function Set-LauncherCustomPath([string]$Path) {
    $savedPath = Normalize-DiscoveryPath $Path
    if (-not (Get-InstallRootFromPath $savedPath) -and -not (Get-DataRootFromPath $savedPath)) {
        throw 'That path is not a BlueStacks install or data folder.'
    }
    Write-BsrTextFile $configPath $savedPath
    $script:customPath = $savedPath
    Update-LauncherLayout
}

Update-LauncherLayout
$script:scriptsDir = $null
$script:enginePath = $null
$script:magiskPath = $null
$script:defenderProtection = $null
function Remove-LauncherScripts {
    if (-not $script:scriptsDir) { return }
    $resolved=[IO.Path]::GetFullPath($script:scriptsDir)
    if($script:defenderProtection){
        Remove-BsrRuntimeSession $resolved $script:defenderProtection.RuntimeRoot
    } elseif ((Test-SamePath ([IO.Path]::GetDirectoryName($resolved)) ([IO.Path]::GetTempPath())) -and
              [IO.Path]::GetFileName($resolved) -match '^bsr_launcher_[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction Stop
    }
    $script:scriptsDir=$null; $script:enginePath=$null; $script:magiskPath=$null
}

function Initialize-LauncherScripts {
    if($script:defenderProtection){
        Set-BsrDefenderCoverage $script:defenderProtection.Context -Files @($selfPath) -RuntimeRoot $script:defenderProtection.RuntimeRoot
    }
    if ([IO.File]::Exists($script:enginePath) -and [IO.File]::Exists($script:magiskPath)) { return }
    # Do not lose the only reference to a partial session on retry.
    Remove-LauncherScripts
    if($script:defenderProtection){
        $script:scriptsDir=New-BsrRuntimeSession $script:defenderProtection.RuntimeRoot 'launcher'
    }else{
        # Dot-sourced developer fixtures perform no protection changes.
        $script:scriptsDir = Join-Path ([IO.Path]::GetTempPath()) ('bsr_launcher_' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($script:scriptsDir)
    }
    foreach ($name in @('ENGINE','MAGISK')) {
        $code = Get-LauncherBlock $name
        $tokens=$null; $parseErrors=$null
        [void][Management.Automation.Language.Parser]::ParseInput($code,[ref]$tokens,[ref]$parseErrors)
        if ($parseErrors) { throw "Embedded $name script is damaged: $($parseErrors[0].Message)" }
        $path = Join-Path $script:scriptsDir ('bsr_' + $name.ToLowerInvariant() + '.ps1')
        # Windows PowerShell 5.1 uses ANSI for BOM-less -File input.
        [IO.File]::WriteAllText($path, $code, (New-Object Text.UTF8Encoding($true)))
    }
    $script:enginePath = Join-Path $script:scriptsDir 'bsr_engine.ps1'
    $script:magiskPath = Join-Path $script:scriptsDir 'bsr_magisk.ps1'
}

function Resolve-LauncherPaths([string]$Base) {
    Initialize-LauncherScripts
    $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:enginePath,'-Action','Resolve','-Base',$Base,'-SelfPath',$selfPath)
    foreach ($pair in @(@('-InstallDir',$script:installDir),@('-DataDir',$script:dataDir),@('-CustomPath',$script:customPath))) {
        if ($pair[1]) { $arguments += $pair }
    }
    $result = Invoke-BsrNative 'powershell.exe' $arguments 120
    if ($result.ExitCode) { throw $result.Output }
    $paths = @{}
    foreach ($line in ($result.Output -split '\r?\n')) {
        # The engine emits uppercase ASCII keys. IgnoreCase regexes use the
        # current culture in Windows PowerShell 5.1 (Turkish I drops INSTALL).
        if ($line -cmatch '^(BSR_[A-Z]+)=(.*)$') { $paths[$Matches[1]]=$Matches[2] }
    }
    foreach ($key in @('BSR_BSTK','BSR_CONF','BSR_VHD','BSR_INSTALL')) {
        if (-not $paths[$key] -or -not (Test-Path -LiteralPath $paths[$key])) {
            throw "BlueStacks path is missing: $key=$($paths[$key]). Launch the intended instance once, close it, and retry."
        }
    }
    if ($paths['BSR_INSTANCE'] -notmatch '^[A-Za-z0-9_]+$') { throw 'Invalid resolved instance identifier.' }
    $script:installDir = $paths['BSR_INSTALL']; $script:dataDir = $paths['BSR_DATADIR']
    return $paths
}

function Initialize-LauncherWindow {
    # Only size a dedicated Explorer-launched console. Windows Terminal owns
    # its outer window, which may also contain unrelated tabs and panes.
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected -or $env:WT_SESSION -or $env:TERM_PROGRAM) { return }
    try {
        $parentId = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID" -Property ParentProcessId).ParentProcessId
        $shell = Get-CimInstance Win32_Process -Filter "ProcessId=$parentId AND Name='cmd.exe'" -Property ParentProcessId,CommandLine
        if (-not $shell -or $shell.CommandLine -notmatch '\s/c\s' -or
            (Get-Process -Id $shell.ParentProcessId).ProcessName -ne 'explorer') { return }
        $cols=[int][Math]::Floor([Console]::LargestWindowWidth * 0.8)
        $rows=[int][Math]::Floor([Console]::LargestWindowHeight * 0.8)
        if ($cols -ge 40 -and $rows -ge 18) { [Console]::SetWindowSize($cols,$rows) }
    } catch { } # Some hosts only support reading the current viewport.
}

function Show-LauncherMenu([int]$Width=0, [int]$Height=0) {
    try { Clear-Host } catch { }
    if ($Width -le 0) { try { $Width=[Console]::WindowWidth } catch { } }
    if ($Height -le 0) { try { $Height=[Console]::WindowHeight } catch { } }
    if ($Width -le 0) { $Width=80 }
    if ($Height -le 0) { $Height=25 }

    # Keep a spare column so writing the right edge never wraps the console.
    $box=[Math]::Max(1,[Math]::Min($Width-1,[Math]::Min(100,[Math]::Max(72,[int]($Width*0.8)))))
    $wide=$Width -ge 62
    $compact=($wide -and $Height -lt 20) -or (-not $wide -and $Height -lt 25) -or ($Width -lt 40 -and $Height -lt 36)
    $frame=$Width -ge 40 -and -not $compact
    $inset=if($frame){3}elseif($Width -ge 40){2}else{0}
    $inner=$box-2*$inset
    $pad=' '*[Math]::Max(0,[int][Math]::Floor(($Width-$box-1)/2))
    $edge=if($frame){[string][char]0x2502}else{''}
    $prefix=$pad+$edge+(' '*($inset-$edge.Length))
    $suffix=(' '*($inset-$edge.Length))+$edge
    $split=[int][Math]::Floor(($inner-5)/2)
    $shortTable=-not $wide -and ($Height -lt 15 -or ($inner -lt 33 -and $Height -lt 20))
    $rules=if($wide){$Height -ge 13}else{$Height -ge 18 -and -not $shortTable -and ($inner -ge 33 -or $Height -ge 22)}
    $rows=New-Object System.Collections.Generic.List[object]

    function Rule([int]$Left=0x251c,[int]$Right=0x2524,[int]$Join=0) {
        $bar=([string][char]0x2500)*$box
        if ($frame) {
            $bar=[string][char]$Left+$bar.Substring(1,$box-2)+[char]$Right
            if ($Join) {
                $at=$inset+$split+2
                $bar=$bar.Remove($at,1).Insert($at,[char]$Join)
            }
        }
        $rows.Add(@{Rule=$bar})
    }
    function Line([string]$Text='', [string]$Color='Gray', [string]$Right='', [string]$Other='Gray', [switch]$Pair, [switch]$Footer) {
        # Long English labels wrap at spaces. Paths are clipped separately.
        while($Text.Length -gt $inner){
            $end=$Text.LastIndexOf(' ',$inner)
            if($end -le 0){$end=$inner}
            $rows.Add(@{Text=$Text.Substring(0,$end);Color=$Color;Footer=$Footer})
            $Text=$Text.Substring($end).TrimStart()
        }
        $rows.Add(@{Text=$Text;Color=$Color;Right=$Right;Other=$Other;Pair=$Pair;Footer=$Footer})
    }
    function PathLine([string]$Label,[string]$Value) {
        if(-not $Value){$Value='(use option 8)'}
        $value=Redact-UserPath $Value
        $room=[Math]::Max(1,$inner-$Label.Length)
        if($value.Length -gt $room -and $room -gt 4){
            $head=if($room -ge 12){$value.Substring(0,3)}else{''}
            $value=$head+'...'+$value.Substring($value.Length-$room+3+$head.Length)
        }
        Line ($Label+$value)
    }
    if ($frame) { Rule 0x250c 0x2510 }
    $title='>> blueStackRoot <<'
    $author='Made with '+[char]0x2665+' by Nyxane'
    if (-not $compact -and $inner -ge $title.Length+$author.Length+2) {
        Line $title Cyan $author DarkGray
    } elseif ($Height -ge 11) {
        Line $title Cyan
        if (-not $compact) { Line $author DarkGray }
    }
    if ($script:defenderProtection) {
        if ($script:defenderProtection.Context.Active) { Line 'Defender exclusions stay in place' Yellow }
        else { Line 'Defender exclusions skipped' Yellow }
    }
    if (-not $compact) { Rule }
    PathLine 'DataDir : ' $script:dataDir
    PathLine 'Install : ' $script:installDir
    if (-not $compact) { Line 'Root    : Magisk Delta (Kitsune) - automated' }
    if ($rules) { Rule -Join $(if($wide){0x252c}else{0}) }
    $versions=@('Android 9  Pie64','Android 11 Rvc64','Android 13 Tiramisu64')
    if ($shortTable) {
        # Both actions for each Android version still fit in a 20-column pane.
        Line 'Android ROOT UNROOT' Cyan
        Line '    9     1     4'
        Line '   11     2     5'
        Line '   13     3     6'
    } elseif ($wide) {
        Line 'ROOT (apply)' Green 'UNROOT (undo)' Cyan -Pair
        for($i=0;$i -lt 3;$i++){ Line ("$($i+1)  "+$versions[$i]) Gray ("$($i+4)  "+$versions[$i]) Gray -Pair }
    } else {
        Line 'ROOT (apply)' Green
        for($i=0;$i -lt 3;$i++){ Line ("$($i+1)  "+$versions[$i]) }
        Line 'UNROOT (undo)' Cyan
        for($i=0;$i -lt 3;$i++){ Line ("$($i+4)  "+$versions[$i]) }
    }
    if ($rules) { Rule -Join $(if($wide){0x2534}else{0}) }
    if ($shortTable -and $inner -lt 33) { Line '7  Full host scrub' }
    else { Line '7  Full host scrub (pick version)' }
    if ($inner -ge 29) { Line '8  Set custom path' Gray '0  Exit' Gray }
    else { Line '8  Set custom path'; Line '0  Exit' }
    if ($frame) { Rule 0x2514 0x2518 }
    if (-not $compact) { Line 'Every version installs Magisk as the final root; undo removes it.' DarkGray -Footer }

    function Write-Cell([string]$Value,[string]$Color,[string]$KeyColor) {
        if ($Value -cmatch '^[0-9]  ') {
            Write-Host $Value[0] -NoNewline -ForegroundColor $KeyColor
            $Value=$Value.Substring(1)
        }
        Write-Host $Value -NoNewline -ForegroundColor $Color
    }
    $margin=[Math]::Max(0,[int][Math]::Floor(($Height-$rows.Count-2)/2))
    for($i=0;$i -lt $margin;$i++){Write-Host ''}
    foreach ($row in $rows) {
        if ($row.Rule) { Write-Host ($pad+$row.Rule) -ForegroundColor DarkCyan; continue }
        $left=$row.Text
        $tail=$suffix
        $start=$prefix
        if ($row.Footer -and $frame) {
            $start=$pad+'   '; $tail=''
        }
        Write-Host $start -NoNewline -ForegroundColor DarkCyan
        if ($row.Pair) {
            Write-Cell $left.PadRight($split) $row.Color Green
            $divider=if($frame){'  '+$edge+'  '}else{'     '}
            Write-Host $divider -NoNewline -ForegroundColor DarkCyan
            Write-Cell $row.Right.PadRight($inner-$split-5) $row.Other Cyan
        } elseif ($row.Right) {
            Write-Cell $left.PadRight($inner-$row.Right.Length) $row.Color Cyan
            Write-Cell $row.Right $row.Other Cyan
        } else {
            Write-Cell $left.PadRight($inner) $row.Color $(if($left -like '7  *'){'Yellow'}else{'Cyan'})
        }
        Write-Host $tail -ForegroundColor DarkCyan
    }
    if ($Height -gt $margin+$rows.Count+2) { Write-Host '' }
    $prompt=if($inner -ge 18){'Enter option > '}else{'> '}
    Write-Host ($pad+(' '*$inset)+$prompt) -NoNewline -ForegroundColor Cyan
}

function Read-LauncherChoice {
    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        Show-LauncherMenu
        return Read-Host
    }
    $choice=''; $width=-1; $height=-1
    while ($true) {
        if ($width -ne [Console]::WindowWidth -or $height -ne [Console]::WindowHeight) {
            $width=[Console]::WindowWidth; $height=[Console]::WindowHeight
            Show-LauncherMenu $width $height
            Write-Host $choice -NoNewline
        }
        if (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 100; continue }
        $key=[Console]::ReadKey($true)
        if ($key.Key -eq 'Enter') { Write-Host ''; return $choice }
        if ($key.Key -in 'Escape','Backspace') { $choice=''; $width=-1; continue }
        if (-not [char]::IsControl($key.KeyChar) -and $choice.Length -lt 2) {
            # Extra input must not be truncated to a valid destructive choice.
            $digit=if($key.KeyChar -cmatch '^[0-9]$'){[string]$key.KeyChar}else{'?'}
            $choice+=$digit
            Write-Host $digit -NoNewline
        }
    }
}

function Invoke-LauncherAction([string]$Base, [switch]$Undo, [switch]$Full) {
    $paths = Resolve-LauncherPaths $Base
    # Only the orchestrator can prepare target preferences, after taking the
    # operation lock and validating the selected installation.
    $action = if ($Undo) { 'Undo' } else { 'Auto' }
    $arguments = @('-NoProfile','-ExecutionPolicy','Bypass','-File',$script:magiskPath,'-Action',$action,
        '-SelfCmd',$selfPath,'-Engine',$script:enginePath,'-Instance',$paths['BSR_INSTANCE'],
        '-Vhd',$paths['BSR_VHD'],'-Conf',$paths['BSR_CONF'],'-Install',$paths['BSR_INSTALL'])
    if ($Full) { $arguments += '-Full' }
    if (-not $Undo) {
        foreach ($directory in @($homeDir,(Join-Path $homeDir 'Working Example & Fix'),(Join-Path $homeDir 'tools'))) {
            if (-not (Test-Path -LiteralPath $directory)) { continue }
            $apk = Get-ChildItem -LiteralPath $directory -Filter 'Magisk*.apk' -File | Sort-Object Name | Select-Object -First 1
            if ($apk) { $arguments += @('-MagiskApk',$apk.FullName); break }
        }
    }
    Say "$action Magisk: $($paths['BSR_INSTANCE'])" Cyan
    # Inherit the console so live pipeline progress remains visible. Exact Windows
    # argv quoting is shared with the captured native runner.
    $info=New-Object Diagnostics.ProcessStartInfo
    $info.FileName='powershell.exe'
    $info.Arguments=($arguments | ForEach-Object { Quote-BsrNativeArgument $_ }) -join ' '
    $info.UseShellExecute=$false
    $process=[Diagnostics.Process]::Start($info)
    try { $process.WaitForExit(); $code=$process.ExitCode } finally { $process.Dispose() }
    if ($code) { throw "Magisk $action failed (exit $code). Follow the specific error above. For host launch or mount errors, run debug.cmd." }
    Say "Magisk $action completed. Review the verification output above." Green
}

# The guard supports fixture tests without showing a menu or launching an instance.
if ($MyInvocation.InvocationName -ne '.') {
    $menuExitCode=0
    try {
        # Establish effective coverage before extracting or starting payloads.
        $script:defenderProtection=Initialize-BsrDefenderProtection $selfPath
        Initialize-LauncherWindow
        while ($true) {
            $choice=Read-LauncherChoice
            if ($null -eq $choice -or $choice -eq '0' -or ([Console]::IsInputRedirected -and $choice -eq '')) { break }
            try {
                switch -Exact ($choice.Trim()) {
                    '1' { Invoke-LauncherAction 'Pie64' }
                    '2' { Invoke-LauncherAction 'Rvc64' }
                    '3' { Invoke-LauncherAction 'Tiramisu64' }
                    '4' { Invoke-LauncherAction 'Pie64' -Undo }
                    '5' { Invoke-LauncherAction 'Rvc64' -Undo }
                    '6' { Invoke-LauncherAction 'Tiramisu64' -Undo }
                    '7' {
                        Say 'Full host scrub restores the shared master disk and HD-Player. It affects every instance using that master.' Yellow
                        $version=Read-Host '1 Android 9 / 2 Android 11 / 3 Android 13 (Enter to cancel)'
                        $base=@{'1'='Pie64';'2'='Rvc64';'3'='Tiramisu64'}[$version]
                        if ($base) { Invoke-LauncherAction $base -Undo -Full }
                    }
                    '8' {
                        $path=Read-Host 'BlueStacks install folder (HD-Player.exe + HD-Adb.exe) or data folder (bluestacks.conf)'
                        if ($path) {
                            Set-LauncherCustomPath $path
                            Say 'Saved to bluestacksconfig.txt.' Green
                        }
                    }
                    default { Say 'Invalid option -- type a number shown in the menu.' Yellow; continue }
                }
                $menuExitCode=0
            } catch { $menuExitCode=1; Say "[!] $($_.Exception.Message)" Red }
            [void](Read-Host 'Press Enter to return to the menu')
        }
    } catch {
        $menuExitCode=1; Say "[!] $($_.Exception.Message)" Red
        if(-not [Console]::IsInputRedirected){[void](Read-Host 'Press Enter to close')}
    }
    finally {
        try{Remove-LauncherScripts}
        catch{Say "[!] Runtime cleanup failed: $($_.Exception.Message)" Yellow;$menuExitCode=1}
    }
    exit $menuExitCode
}
