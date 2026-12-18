# Console layout and locale regressions. No BlueStacks processes or disks are used.
[CmdletBinding()]
param([string]$Culture = 'en-US')
$ErrorActionPreference='Stop'
# Set the culture before the launcher regex is first compiled (Windows PowerShell
# caches -match patterns). CI invokes each culture in a fresh powershell.exe.
[Threading.Thread]::CurrentThread.CurrentCulture=[Globalization.CultureInfo]::GetCultureInfo($Culture)
[Threading.Thread]::CurrentThread.CurrentUICulture=[Globalization.CultureInfo]::GetCultureInfo($Culture)
$repo=Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'tools\bsr_build.ps1')
. (Join-Path $PSScriptRoot 'Test-Support.ps1')
$work=Join-Path ([IO.Path]::GetTempPath()) ('bsr_launcher_test_'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$pass=0;$fail=0
function Check($ok,$name){if($ok){$script:pass++;Write-Host "[PASS] $name"}else{$script:fail++;Write-Host "[FAIL] $name"}}
function Read-MenuLines([int]$Width,[int]$Height) {
    $lines=New-Object System.Collections.Generic.List[string]
    $pending=New-Object Text.StringBuilder
    function Clear-Host {}
    function Write-Host($Object,$ForegroundColor,[switch]$NoNewline) {
        [void]$pending.Append([string]$Object)
        if(-not $NoNewline){$lines.Add($pending.ToString());[void]$pending.Clear()}
    }
    Show-LauncherMenu -Width $Width -Height $Height
    $lines.Add($pending.ToString())
    $lines
}
$originalSelf=$env:BSR_SELF
try {
    $env:BSR_SELF=Join-Path $repo 'blueStackRoot.cmd'
    . ([scriptblock]::Create((Get-BsrEmbeddedText ([IO.File]::ReadAllBytes($env:BSR_SELF)) 'LAUNCHER')))
    # Use the real resolver against a fixture, with no host registry/runtime input.
    $script:installDir=Join-Path $work 'Install [1]'
    $script:dataDir=Join-Path $work 'Data [1]'
    $script:customPath=$script:dataDir
    [void][IO.Directory]::CreateDirectory($script:installDir)
    [void][IO.Directory]::CreateDirectory((Join-Path $script:dataDir 'Engine\Pie64'))
    foreach($name in @('HD-Player.exe','HD-Adb.exe')){[IO.File]::WriteAllText((Join-Path $script:installDir $name),'fixture')}
    [IO.File]::WriteAllText((Join-Path $script:dataDir 'bluestacks.conf'),'bst.instance.Pie64.adb_port="5599"')
    [IO.File]::WriteAllText((Join-Path $script:dataDir 'Engine\Pie64\Pie64.bstk'),'<HardDisk location="Root.vhd"/>')
    [IO.File]::WriteAllText((Join-Path $script:dataDir 'Engine\Pie64\Root.vhd'),'fixture')
    & {
        function Get-LauncherBlock([string]$Name) {
            if($Name -eq 'MAGISK'){throw 'fixture interruption'}
            '# partial extraction'
        }
        try{Initialize-LauncherScripts}catch{if($_.Exception.Message -ne 'fixture interruption'){throw}}
    }
    $incomplete=$script:scriptsDir
    $reason='';$paths=$null
    try {$paths=Resolve-LauncherPaths 'Pie64'} catch {$reason=$_.Exception.Message}
    Check ($incomplete -and -not (Test-Path -LiteralPath $incomplete)) 'retry removes the incomplete launcher session'
    $complete=$script:scriptsDir
    Initialize-LauncherScripts
    Check ($complete -eq $script:scriptsDir) 'repeat actions reuse a complete session'
    Check ($paths -and $paths.BSR_INSTALL -ceq $script:installDir -and $paths.BSR_DATADIR -ceq $script:dataDir -and $paths.BSR_INSTANCE -ceq 'Pie64') "all resolver fields survive $Culture ($reason)"

    & {
        $configPath=Join-Path $work 'bluestacksconfig.txt'
        $firstInstall=$script:installDir; $firstData=$script:dataDir
        $secondInstall=Join-Path $work 'Second install'; $secondData=Join-Path $work 'Second data'
        [void][IO.Directory]::CreateDirectory($secondInstall)
        [void][IO.Directory]::CreateDirectory($secondData)
        foreach($name in 'HD-Player.exe','HD-Adb.exe'){[IO.File]::WriteAllText((Join-Path $secondInstall $name),'fixture')}
        [IO.File]::WriteAllText((Join-Path $secondData 'bluestacks.conf'),'fixture')
        $fixtures=@(
            [pscustomobject]@{InstallDir=$firstInstall;DataDir=(Join-Path $firstData 'Engine');UserDefinedDir=$firstData}
            [pscustomobject]@{InstallDir=$firstInstall;DataDir=$null}
            [pscustomobject]@{InstallDir=(Join-Path $work 'stale');DataDir=$null}
        )
        function Get-RegBlueStacksRecords { $fixtures }
        function Get-RuntimeInstallRoots { @() }
        function Initialize-LauncherScripts { throw 'menu must never extract scripts' }
        $script:customPath=''
        Update-LauncherLayout
        Check ($script:installDir -ceq $firstInstall -and $script:dataDir -ceq $firstData) 'product, service and uninstall keys resolve one normalized pair on startup'
        $fixtures+=[pscustomobject]@{InstallDir=$secondInstall;DataDir=$secondData}
        Update-LauncherLayout
        Check (-not $script:installDir -and -not $script:dataDir -and -not (Test-Path -LiteralPath $configPath)) 'ambiguous discovery never guesses or writes a preference'
        Set-LauncherCustomPath $secondInstall
        Check ($script:installDir -ceq $secondInstall -and $script:dataDir -ceq $secondData) 'option 8 selects the matching pair from an install folder'
        Set-LauncherCustomPath (Join-Path $firstData 'Engine')
        Check ($script:installDir -ceq $firstInstall -and $script:dataDir -ceq $firstData) 'switching the data folder replaces the previous install too'
        $saved=[IO.File]::ReadAllText($configPath)
        $rejected=$false
        try{Set-LauncherCustomPath (Join-Path $work 'missing')}catch{$rejected=$true}
        Check ($rejected -and [IO.File]::ReadAllText($configPath) -ceq $saved -and $script:installDir -ceq $firstInstall) 'a bad manual path preserves the saved selection'
        $script:customPath=Join-Path $work 'missing'
        Update-LauncherLayout
        Check (-not $script:installDir -and -not $script:dataDir) 'a stale override leaves option 8 usable with no misleading fallback'
        $script:customPath='C:\bad<name>|'
        Update-LauncherLayout
        Check ((Read-MenuLines 80 25) -match 'use option 8') 'malformed saved paths leave manual recovery on the menu'
        $fixtures=@()
        Set-LauncherCustomPath $secondInstall
        Check ($script:installDir -ceq $secondInstall -and -not $script:dataDir) 'unregistered manual install remains visible even if its data cannot be resolved'
    }

    # Capture the actual colored output, checking both column boundaries and
    # retention of every action. Sizes are terminal cells, independent of DPI.
    $script:installDir='C:\Games\'+('Long install directory\'*8)
    $script:dataDir='C:\Users\PrivateName\'+('Long data directory\'*8)
    $script:defenderProtection=[pscustomobject]@{Context=[pscustomobject]@{Active=$true}}
    $expected=@('>> blueStackRoot <<','ROOT (apply)','UNROOT (undo)',
        '1  Android 9  Pie64','2  Android 11 Rvc64','3  Android 13 Tiramisu64',
        '4  Android 9  Pie64','5  Android 11 Rvc64','6  Android 13 Tiramisu64',
        '7  Full host scrub (pick version)','8  Set custom path','0  Exit',
        'Every version installs Magisk as the final root; undo removes it.',
        'Defender exclusions stay in place')
    foreach($width in @(20,29,30,40,44,60,61,62,63,64,80,100,120,160,240)) {
        $lines=@(Read-MenuLines $width 60)
        $overflow=@($lines | Where-Object {$_.Length -ge $width})
        Check ($overflow.Count -eq 0) "menu fits $width columns with a spare column (longest=$((($lines | ForEach-Object {$_.Length}) | Measure-Object -Maximum).Maximum))"
        $text=($lines -join ' ') -replace '\s+',' '
        $missing=@($expected | Where-Object {$text -notlike ('*'+($_ -replace '\s+',' ')+'*')})
        Check ($missing.Count -eq 0 -and $text -notmatch 'PrivateName') "all actions and help remain readable at $width columns"
    }
    # Small windows / large fonts also reduce the available rows. Decorative
    # text may go, but every numbered action and the input prompt must fit.
    $script:defenderProtection.Context.Active=$false
    foreach($size in @(@(40,18),@(40,20),@(60,20),@(62,16),@(80,16),@(80,25),@(120,30),@(240,60))) {
        $lines=@(Read-MenuLines $size[0] $size[1])
        $text=($lines -join ' ') -replace '\s+',' '
        $missing=@($expected[1..11] | Where-Object {$text -notlike ('*'+($_ -replace '\s+',' ')+'*')})
        Check ($lines.Count -le $size[1] -and $missing.Count -eq 0 -and $text -match 'Defender exclusions skipped' -and
            $text -match 'DataDir :' -and $text -match 'Install :' -and $lines[-1] -match 'Enter option >' -and
            @($lines | Where-Object {$_.Length -ge $size[0]}).Count -eq 0) "paths, actions, Defender status and prompt fit $($size[0]) x $($size[1]) cells"
        if($size[0] -lt 62) {
            Check ($text.IndexOf('3 Android') -lt $text.IndexOf('UNROOT (undo)') -and $text.IndexOf('UNROOT (undo)') -lt $text.IndexOf('4 Android')) 'stacked root and undo headings label the correct actions'
        }
    }
    $script:defenderProtection.Context.Active=$true
    foreach($size in @(@(20,14),@(20,20),@(30,16),@(39,16),@(62,12),@(80,12))) {
        $lines=@(Read-MenuLines $size[0] $size[1])
        $text=($lines -join ' ') -replace '\s+',' '
        $ok=$lines.Count -le $size[1] -and $lines[-1] -match 'Enter option >' -and
            $text -match 'DataDir :' -and $text -match 'Install :' -and $text -notmatch 'PrivateName' -and
            $text -match '7 Full host scrub.*8 Set custom path.*0 Exit' -and
            @($lines | Where-Object {$_.Length -ge $size[0]}).Count -eq 0
        if($text -match 'Android ROOT UNROOT'){
            $ok=$ok -and $text -match '9 1 4 11 2 5 13 3 6'
        }else{
            $ok=$ok -and $text -match '1 Android 9' -and $text -match '6 Android 13'
        }
        Check $ok "short layout retains action mapping and both paths at $($size[0]) x $($size[1])"
    }
} catch {$fail++;Write-Host "[FAIL] $_";Write-Host $_.ScriptStackTrace}
finally {
    $env:BSR_SELF=$originalSelf
    if($incomplete -and (Test-Path -LiteralPath $incomplete)){Remove-BsrTestDirectory $incomplete}
    if($script:scriptsDir){Remove-BsrTestDirectory $script:scriptsDir}
    Remove-BsrTestDirectory $work
}
Write-Host "RESULT: $pass passed, $fail failed ($Culture)"
exit ([int]($fail -gt 0))
