# Private helpers for Invoke-TrackReencode. Each external step (Python, the
# encoder, the decode check, the Recycle Bin) is its own function so tests can
# mock it.

function Find-ReencodePython {
    <#
        The command that runs Python 3 with mutagen: -PythonPath when given,
        else 'python', else 'py -3'. Returns the command as [string[]] (exe
        first). Throws, saying what is missing, when none works.
    #>
    [OutputType([string[]])]
    param([string]$PythonPath)
    $tries = [System.Collections.Generic.List[string[]]]::new()
    if ($PythonPath) { $tries.Add([string[]]@($PythonPath)) }
    else { $tries.Add([string[]]@('python')); $tries.Add([string[]]@('py', '-3')) }
    foreach ($cmd in $tries) {
        if (-not (Get-Command $cmd[0] -ErrorAction SilentlyContinue)) { continue }
        $rest = @($cmd | Select-Object -Skip 1)
        $null = & $cmd[0] @rest -c 'import mutagen' 2>&1
        if ($LASTEXITCODE -eq 0) { return [string[]]$cmd }
        if ($PythonPath) { throw "Invoke-TrackReencode: '$PythonPath' cannot import mutagen. Install it with: $PythonPath -m pip install mutagen" }
    }
    throw 'Invoke-TrackReencode: needs Python 3 with mutagen (python -m pip install mutagen). None was found; give -PythonPath if it is not on the PATH.'
}

function Invoke-ReencodeHelper {
    <#
        Runs Private/reencode_helper.py once for a whole batch: writes -Item as a
        JSON job file, runs the helper in -Mode ('read' or 'write') and returns
        its per-item results in the same order. Throws when the helper fails.
    #>
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string[]]$Python,
        [Parameter(Mandatory)][ValidateSet('read', 'write')][string]$Mode,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Item,
        [string]$CheckOgg
    )
    if ($Item.Count -eq 0) { return [object[]]@() }
    $helper = Join-Path $PSScriptRoot 'reencode_helper.py'
    if (-not (Test-Path -LiteralPath $helper -PathType Leaf)) {
        throw "Invoke-TrackReencode: the module file '$helper' is missing; copy the whole module folder."
    }
    $job = [System.IO.Path]::GetTempFileName()
    $result = [System.IO.Path]::GetTempFileName()
    try {
        $json = ConvertTo-Json -InputObject @($Item) -Depth 5
        [System.IO.File]::WriteAllText($job, $json, [System.Text.UTF8Encoding]::new($false))
        $rest = @($Python | Select-Object -Skip 1)
        $args2 = @($rest) + @($helper, $Mode, $job, $result)
        if ($CheckOgg) { $args2 += $CheckOgg }
        $err = & $Python[0] @args2 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) { throw "Invoke-TrackReencode: the Python helper failed ($Mode): $($err.Trim())" }
        $out = Get-Content -LiteralPath $result -Raw -Encoding UTF8 | ConvertFrom-Json
        return [object[]]@($out)
    }
    finally {
        Remove-Item -LiteralPath $job, $result -ErrorAction SilentlyContinue
    }
}

function Get-OpusEncoder {
    <#
        Resolves -Encoder ('auto', 'opusenc' or 'ffmpeg') to { Name; Path }.
        auto prefers opusenc and falls back to ffmpeg. ffmpeg must have the
        libopus encoder. Throws when the requested encoder is not available.
    #>
    param([ValidateSet('auto', 'opusenc', 'ffmpeg')][string]$Encoder = 'auto')
    if ($Encoder -in 'auto', 'opusenc') {
        $c = Get-Command 'opusenc' -ErrorAction SilentlyContinue
        if ($c) { return [pscustomobject]@{ Name = 'opusenc'; Path = $c.Source } }
        if ($Encoder -eq 'opusenc') { throw 'Invoke-TrackReencode: opusenc (opus-tools) is not on the PATH.' }
    }
    $f = Get-Command 'ffmpeg' -ErrorAction SilentlyContinue
    if (-not $f) { throw 'Invoke-TrackReencode: neither opusenc nor ffmpeg is on the PATH.' }
    $enc = & $f.Source -hide_banner -encoders 2>&1 | Out-String
    if ($enc -notmatch '\blibopus\b') { throw 'Invoke-TrackReencode: this ffmpeg has no libopus encoder; install opusenc or an ffmpeg build with libopus.' }
    return [pscustomobject]@{ Name = 'ffmpeg'; Path = $f.Source }
}

function Invoke-OpusEncode {
    <#
        Encodes -Source to the Opus file -Output at -Bitrate kbps (VBR), with
        no tags or pictures (they are written afterwards). Returns
        { ExitCode; Output } where Output is the encoder's messages.
    #>
    param(
        [Parameter(Mandatory)]$Encoder,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Output,
        [Parameter(Mandatory)][int]$Bitrate
    )
    if ($Encoder.Name -eq 'opusenc') {
        $msg = & $Encoder.Path --quiet --vbr --bitrate $Bitrate --discard-comments --discard-pictures $Source $Output 2>&1 | Out-String
    }
    else {
        $msg = & $Encoder.Path -nostdin -hide_banner -v error -y -i $Source -map 0:a:0 -map_metadata -1 `
            -c:a libopus -b:a "${Bitrate}k" -vbr on $Output 2>&1 | Out-String
    }
    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $msg.Trim() }
}

function Test-ReencodeDecode {
    <#
        Fully decodes -Path with ffmpeg. Returns $null when it decodes cleanly,
        the error text otherwise, or 'skipped' when ffmpeg is not available.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $f = Get-Command 'ffmpeg' -ErrorAction SilentlyContinue
    if (-not $f) { return 'skipped' }
    $msg = & $f.Source -nostdin -hide_banner -v error -i $Path -f null - 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0 -or $msg.Trim()) { return ($msg.Trim() -replace '\s+', ' ') }
    return $null
}

function Test-RecycleBinSupported {
    <# True when -Path is on a local fixed drive, where Windows keeps a Recycle Bin. #>
    param([Parameter(Mandatory)][string]$Path)
    if ($Path.StartsWith('\\')) { return $false }
    try { return ([System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($Path))).DriveType -eq 'Fixed' }
    catch { return $false }
}

function Remove-ToRecycleBin {
    <# Moves one file to the Recycle Bin (never deletes it outright). #>
    param([Parameter(Mandatory)][string]$LiteralPath)
    Add-Type -AssemblyName Microsoft.VisualBasic
    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($LiteralPath,
        [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
        [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
    if (Test-Path -LiteralPath $LiteralPath) { throw "Could not move '$LiteralPath' to the Recycle Bin." }
}

function Get-ReencodeTarget {
    <#
        Where the new file goes:
          Replace      -> the damaged file's own path
          NextToSource -> the source file's folder, with the damaged file's name
          OutputRoot   -> -OutputRoot + the damaged file's path without its drive
                          (E:\mp3\a\b.opus -> <root>\mp3\a\b.opus; UNC paths drop
                          \\server\share)
        The extension is always .opus.
    #>
    param(
        [Parameter(Mandatory)][ValidateSet('Replace', 'NextToSource', 'OutputRoot')][string]$Mode,
        [Parameter(Mandatory)][string]$DamagedFile,
        [string]$SourceFile,
        [string]$OutputRoot
    )
    $name = [System.IO.Path]::ChangeExtension([System.IO.Path]::GetFileName($DamagedFile), '.opus')
    switch ($Mode) {
        'Replace' { return [System.IO.Path]::ChangeExtension($DamagedFile, '.opus') }
        # Path.Combine rather than Join-Path, which fails for a drive that is not mounted.
        'NextToSource' { return [System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($SourceFile), $name) }
        'OutputRoot' {
            $rel = $DamagedFile.Substring([System.IO.Path]::GetPathRoot($DamagedFile).Length).TrimStart('\', '/')
            return [System.IO.Path]::Combine($OutputRoot, [System.IO.Path]::ChangeExtension($rel, '.opus'))
        }
    }
}
