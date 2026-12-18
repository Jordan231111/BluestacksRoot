<# Refresh the single-file launchers from tools sources. Validate both builds in
   memory, then publish each atomically; binary payload blocks stay unchanged. #>
[CmdletBinding()]
param(
    [string]$Cmd, [string]$Engine, [string]$Magisk,
    [string]$HostHelpers, [string]$Diagnostic, [string]$Launcher, [string]$Defender
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'bsr_build.ps1')
trap { Write-Host (Redact-UserPath $_.Exception.Message) -ForegroundColor Red; exit 1 }
if(-not $Cmd){$Cmd=Join-Path $PSScriptRoot '..\blueStackRoot.cmd'}
if(-not $Engine){$Engine=Join-Path $PSScriptRoot 'bsr_engine.ps1'}
if(-not $Magisk){$Magisk=Join-Path $PSScriptRoot 'bsr_magisk.ps1'}
if(-not $HostHelpers){$HostHelpers=Join-Path $PSScriptRoot 'bsr_host.ps1'}
if(-not $Diagnostic){$Diagnostic=Join-Path $PSScriptRoot '..\debug.cmd'}
if(-not $Launcher){$Launcher=Join-Path $PSScriptRoot 'bsr_launcher.ps1'}
if(-not $Defender){$Defender=Join-Path $PSScriptRoot 'bsr_defender.ps1'}
$Cmd=(Resolve-Path -LiteralPath $Cmd).Path
$Diagnostic=(Resolve-Path -LiteralPath $Diagnostic).Path
if(Test-SamePath $Cmd $Diagnostic){throw 'The two distribution paths must be distinct.'}
$bytes=[IO.File]::ReadAllBytes($Cmd)
$original=$bytes.Length
$sources=[ordered]@{ENGINE=$Engine;MAGISK=$Magisk;HOST=$HostHelpers;LAUNCHER=$Launcher;DEFENDER=$Defender}
$blocks=@{}
foreach($tag in $sources.Keys){
    $source=[IO.File]::ReadAllText((Resolve-Path -LiteralPath $sources[$tag]).Path).TrimEnd("`r","`n")
    Assert-BsrScript $source $sources[$tag]
    if($tag -eq 'HOST'){$hostText=$source}
    if($tag -eq 'MAGISK'){$probeText=Get-BsrProbeSource $source}
    $blocks[$tag]=[Text.Encoding]::UTF8.GetBytes($source+"`r`n")
}
if((Find-BsrMarker $bytes '__BSR_DEFENDER_BEGIN__') -lt 0){
    # Upgrade an older distribution template without rewriting its payloads.
    $tail=[Text.Encoding]::ASCII.GetBytes("`r`n__BSR_DEFENDER_BEGIN__`r`n__BSR_DEFENDER_END__`r`n")
    $extended=[byte[]]::new($bytes.Length+$tail.Length)
    [Array]::Copy($bytes,0,$extended,0,$bytes.Length)
    [Array]::Copy($tail,0,$extended,$bytes.Length,$tail.Length)
    $bytes=$extended
}
$bytes=Set-BsrEmbeddedBlocks $bytes $blocks
foreach($tag in $blocks.Keys){
    if((Get-BsrEmbeddedText $bytes $tag) -cne [Text.Encoding]::UTF8.GetString($blocks[$tag])){throw "Embedded $tag differs from its source"}
}
# cmd.exe requires CRLF in the batch header; leave all payload bytes alone.
$headerEnd=(Get-BsrBlockBounds $bytes 'ENGINE').Begin
$header=[Text.Encoding]::UTF8.GetBytes(([Text.Encoding]::UTF8.GetString($bytes,0,$headerEnd) -replace '\r?\n',"`r`n"))
if($header.Length -ne $headerEnd){
    $joined=[byte[]]::new($header.Length+$bytes.Length-$headerEnd)
    [Array]::Copy($header,0,$joined,0,$header.Length)
    [Array]::Copy($bytes,$headerEnd,$joined,$header.Length,$bytes.Length-$headerEnd)
    $bytes=$joined
}
$debugBytes=Set-BsrEmbeddedBlocks ([IO.File]::ReadAllBytes($Diagnostic)) @{
    HOST=$blocks.HOST
    PROBE=[Text.Encoding]::UTF8.GetBytes($probeText+"`r`n")
}
$debugText=[Text.Encoding]::UTF8.GetString($debugBytes) -replace '\r?\n',"`r`n"
$debugBytes=[Text.Encoding]::UTF8.GetBytes($debugText)
$body=$debugText.IndexOf('#__BSR'+'_DEBUG_PS__',[StringComparison]::Ordinal)
if($body -lt 0){throw 'Missing diagnostic script marker.'}
Assert-BsrScript $debugText.Substring($body) $Diagnostic
Assert-BsrScript (Get-BsrEmbeddedText $debugBytes 'PROBE') 'PROBE'
if(((Get-BsrEmbeddedText $debugBytes 'HOST') -replace "`r`n","`n").TrimEnd("`n") -cne ($hostText -replace "`r`n","`n")){throw 'Diagnostic HOST differs from its source'}
Write-BsrBuild $Cmd $bytes
Write-BsrBuild $Diagnostic $debugBytes
Write-Host "Re-embedded $original -> $($bytes.Length) bytes. Validated $($sources.Count) scripts and the diagnostic helpers." -ForegroundColor Green
