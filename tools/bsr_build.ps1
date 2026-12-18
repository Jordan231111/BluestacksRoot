# Authoring helpers only. The distributed .cmd never needs this file.
. (Join-Path $PSScriptRoot 'bsr_host.ps1')

function Find-BsrMarker([byte[]]$Bytes, [string]$Marker, [int]$Start=0) {
    $needle=[Text.Encoding]::ASCII.GetBytes($Marker)
    $index=[Array]::IndexOf($Bytes,$needle[0],$Start)
    while($index -ge 0 -and $index -le $Bytes.Length-$needle.Length){
        $end=$index+$needle.Length
        $match=($index -eq 0 -or $Bytes[$index-1] -eq 10) -and
               ($end -eq $Bytes.Length -or $Bytes[$end] -eq 10 -or
                ($Bytes[$end] -eq 13 -and $end+1 -lt $Bytes.Length -and $Bytes[$end+1] -eq 10))
        if($match){
            for($j=1;$j -lt $needle.Length;$j++){
                if($Bytes[$index+$j] -ne $needle[$j]){$match=$false;break}
            }
        }
        if($match){return $index}
        $index=[Array]::IndexOf($Bytes,$needle[0],$index+1)
    }
    return -1
}

function Get-BsrBlockBounds([byte[]]$Bytes, [string]$Tag) {
    $begin="__BSR_${Tag}_BEGIN__"; $end="__BSR_${Tag}_END__"
    $first=Find-BsrMarker $Bytes $begin
    if($first -lt 0){throw "BEGIN marker for $Tag not found"}
    $last=Find-BsrMarker $Bytes $end ($first+$begin.Length)
    if($last -lt 0){throw "END marker for $Tag not found"}
    if((Find-BsrMarker $Bytes $begin ($first+1)) -ge 0 -or
       (Find-BsrMarker $Bytes $end ($last+1)) -ge 0 -or
       (Find-BsrMarker $Bytes $end) -ne $last){throw "Duplicate or out-of-order markers for $Tag"}
    $start=[Array]::IndexOf($Bytes,[byte]10,$first)+1
    if($start -le $first -or $start -gt $last){throw "Invalid marker line for $Tag"}
    @{Begin=$first;Start=$start;End=$last}
}

function Get-BsrEmbeddedText([byte[]]$Bytes, [string]$Tag) {
    $bounds=Get-BsrBlockBounds $Bytes $Tag
    [Text.Encoding]::UTF8.GetString($Bytes,$bounds.Start,$bounds.End-$bounds.Start)
}

function Set-BsrEmbeddedBlocks([byte[]]$Bytes, [System.Collections.IDictionary]$Blocks) {
    # All offsets refer to the input. Copy the large binary spans once, even
    # when every script in the 21 MB distribution is being refreshed.
    $length=$Bytes.Length
    $edits=foreach($tag in $Blocks.Keys){
        $bounds=Get-BsrBlockBounds $Bytes $tag
        $content=[byte[]]$Blocks[$tag]
        $length+=$content.Length-($bounds.End-$bounds.Start)
        [pscustomobject]@{Begin=$bounds.Begin;Start=$bounds.Start;End=$bounds.End;Content=$content}
    }
    $result=[byte[]]::new($length)
    $read=0; $write=0
    foreach($edit in ($edits | Sort-Object Start)){
        if($edit.Begin -lt $read){throw 'Overlapping embedded blocks.'}
        $count=$edit.Start-$read
        [Array]::Copy($Bytes,$read,$result,$write,$count)
        $write+=$count
        [Array]::Copy($edit.Content,0,$result,$write,$edit.Content.Length)
        $write+=$edit.Content.Length
        $read=$edit.End
    }
    [Array]::Copy($Bytes,$read,$result,$write,$Bytes.Length-$read)
    return ,$result
}

function Set-BsrEmbeddedBlock([byte[]]$Bytes, [string]$Tag, [byte[]]$Content) {
    Set-BsrEmbeddedBlocks $Bytes @{ $Tag=$Content }
}

function Get-BsrProbeSource([string]$MagiskSource) {
    # Generate the diagnostic's extraction code from the same trusted source.
    # An adjacent, possibly damaged rooter must be treated strictly as data.
    $tokens=$null; $errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseInput($MagiskSource,[ref]$tokens,[ref]$errors)
    if($errors){throw 'Cannot build the diagnostic probe from invalid PowerShell.'}
    $names=@('Get-SelfText','Extract-Block','Get-AvHint','Fail-Damaged','Assert-Extracted',
             'Get-BlockBytes','Ensure-MagiskApk','Ensure-BsrSu','Ensure-Debugfs')
    $statements=$ast.EndBlock.Statements
    $parts=foreach($name in $names){
        $node=@($statements | Where-Object {$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $name})
        if($node.Count -ne 1){throw "Expected one extraction function: $name"}
        $node[0].Extent.Text
    }
    $hash=@($statements | Where-Object {$_.Extent.Text -cmatch '^\$BSR_SU_SHA\s*=\s*''[a-f0-9]{64}''$'})
    if($hash.Count -ne 1){throw 'Expected one literal bootstrap hash.'}
    ($hash[0].Extent.Text + "`n" + ($parts -join "`n"))
}

function Assert-BsrScript([string]$Text, [string]$Name) {
    $tokens=$null; $parseErrors=$null
    $null=[Management.Automation.Language.Parser]::ParseInput($Text,[ref]$tokens,[ref]$parseErrors)
    if($parseErrors.Count){throw "Invalid PowerShell in ${Name}: $($parseErrors[0].Message)"}
}

function Write-BsrBuild([string]$Path, [byte[]]$Bytes) {
    $temporary=$Path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try{
        [IO.File]::WriteAllBytes($temporary,$Bytes)
        if([IO.File]::Exists($Path)){[IO.File]::Replace($temporary,$Path,[NullString]::Value)}
        else{[IO.File]::Move($temporary,$Path)}
    }finally{
        if(Test-Path -LiteralPath $temporary){Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue}
    }
}
