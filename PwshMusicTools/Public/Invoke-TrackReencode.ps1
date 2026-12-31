function Invoke-TrackReencode {
<#
.SYNOPSIS
    Re-encode damaged Opus files from their source FLACs, keeping the damaged
    files' tags, as listed by Find-SourceTrack.

.DESCRIPTION
    Invoke-TrackReencode reads the review CSV written by Find-SourceTrack and
    re-encodes every row whose Reencode column is TRUE (also True, Yes or 1)
    from its SourceFile. For each file:

      1. The damaged file's tags are read and checked: the tag packet must be
         complete and readable, every value valid UTF-8 text and every embedded
         picture a JPEG, PNG, GIF, BMP or WebP image. How they differ from the
         source's tags is reported (TagDifferences).
      2. The source is encoded to a temporary file next to the target with
         opusenc, or ffmpeg's libopus when opusenc is not installed (-Encoder).
         The bitrate matches the damaged file (its audio size over its length,
         rounded to a standard rate) unless -Bitrate is given; -DefaultBitrate
         is used when it cannot be measured.
      3. The damaged file's tags, including embedded art, are written onto the
         new file, except ENCODER and ENCODER_OPTIONS, which describe the new
         encode. When the damaged file's tags fail the checks, the source's
         tags are used instead and the row says why.
      4. The new file is checked: Ogg structure (check_ogg.py, when it is
         next to the module), duration against the source (within 0.25 s) and
         a full decode with ffmpeg when ffmpeg is installed. A file failing a
         check is deleted and nothing else changes.
      5. The new file is put in place:
           -Replace       the damaged file is moved to the Recycle Bin and the
                          new file takes its path.
           -NextToSource  in the source file's folder, named like the damaged
                          file.
           -OutputRoot    under that folder, at the damaged file's path without
                          its drive: E:\mp3\Artist\Album\Song.opus with
                          -OutputRoot E:\fixed -> E:\fixed\mp3\Artist\Album\Song.opus.
         An existing file at the target (other than with -Replace) is skipped
         unless -Force, which moves it to the Recycle Bin first. Files are only
         ever moved to the Recycle Bin, never deleted outright, so -Replace and
         -Force need the target on a local fixed drive.

    The whole batch is confirmed once. Under -WhatIf nothing is encoded or
    moved, but the tags are checked and the plan is returned.

    Needs Python 3 with mutagen (for the tags) and opusenc or ffmpeg.

.PARAMETER InputCsv
    The review CSV from Find-SourceTrack (columns DamagedFile, SourceFile,
    Reencode).

.PARAMETER Replace
    Replace each damaged file; the damaged file goes to the Recycle Bin.

.PARAMETER NextToSource
    Write each new file next to its source FLAC.

.PARAMETER OutputRoot
    Write each new file under this folder, mirroring the damaged file's path.

.PARAMETER Bitrate
    Encode every file at this bitrate (kbps) instead of matching the damaged
    file.

.PARAMETER DefaultBitrate
    Bitrate (kbps) when the damaged file's cannot be measured. Default 160.

.PARAMETER Encoder
    auto (default: opusenc, else ffmpeg), opusenc or ffmpeg.

.PARAMETER Force
    Replace an existing file at the target (it goes to the Recycle Bin).

.PARAMETER PythonPath
    Python 3 to use, when 'python' / 'py -3' on the PATH is not the right one.

.PARAMETER LogCsv
    Also write the result rows to this CSV.

.OUTPUTS
    One PSCustomObject per row with Reencode TRUE: DamagedFile, SourceFile,
    OutputFile, Status (Done, Failed, Skipped or WhatIf), Encoder, Bitrate,
    Tags (where the tags came from), TagDifferences, Detail.

.EXAMPLE
    Invoke-TrackReencode -InputCsv .\sources.csv -OutputRoot 'E:\fixed' -WhatIf

    Shows what would be encoded where, and checks the damaged files' tags.

.EXAMPLE
    Invoke-TrackReencode -InputCsv .\sources.csv -Replace -LogCsv .\reencode-log.csv

    Replaces every confirmed damaged file with a fresh encode of its FLAC.
#>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium', DefaultParameterSetName = 'OutputRoot')]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string]$InputCsv,
        [Parameter(Mandatory, ParameterSetName = 'Replace')][switch]$Replace,
        [Parameter(Mandatory, ParameterSetName = 'NextToSource')][switch]$NextToSource,
        [Parameter(Mandatory, ParameterSetName = 'OutputRoot')][string]$OutputRoot,
        [ValidateRange(6, 512)][int]$Bitrate,
        [ValidateRange(6, 512)][int]$DefaultBitrate = 160,
        [ValidateSet('auto', 'opusenc', 'ffmpeg')][string]$Encoder = 'auto',
        [switch]$Force,
        [string]$PythonPath,
        [string]$LogCsv
    )
    Set-StrictMode -Version Latest
    $mode = $PSCmdlet.ParameterSetName

    # --- Input -------------------------------------------------------------------
    $csvFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($InputCsv)
    if (-not (Test-Path -LiteralPath $csvFull -PathType Leaf)) { throw "Invoke-TrackReencode: '$csvFull' does not exist." }
    $all = @(Import-Csv -LiteralPath $csvFull -Encoding UTF8)
    if ($all.Count -eq 0) { Write-Warning "Invoke-TrackReencode: '$csvFull' has no rows."; return }
    $cols = @($all[0].PSObject.Properties.Name)
    foreach ($c in 'DamagedFile', 'SourceFile', 'Reencode') {
        if ($cols -notcontains $c) { throw "Invoke-TrackReencode: '$csvFull' needs the columns DamagedFile, SourceFile and Reencode (found: $($cols -join ', '))." }
    }
    $rows = @($all | Where-Object { "$($_.Reencode)".Trim() -in 'TRUE', 'True', 'true', 'Yes', 'yes', '1' })
    if ($rows.Count -eq 0) { Write-Warning 'Invoke-TrackReencode: no row has Reencode set to TRUE.'; return }
    $logFull = if ($LogCsv) { Get-WritableReportPath -Value $LogCsv -Name 'LogCsv' } else { $null }
    $rootFull = if ($mode -eq 'OutputRoot') { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputRoot) } else { $null }

    # --- Prerequisites, before anything is touched ---------------------------------
    $python = Find-ReencodePython -PythonPath $PythonPath
    $enc = Get-OpusEncoder -Encoder $Encoder
    $moduleRoot = Split-Path $PSScriptRoot -Parent
    $checkOgg = @((Join-Path $moduleRoot 'check_ogg.py'), (Join-Path (Split-Path $moduleRoot -Parent) 'check_ogg.py')) |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (-not $checkOgg) { Write-Warning 'Invoke-TrackReencode: check_ogg.py not found next to the module; the Ogg structure check is skipped.' }

    # --- Plan ----------------------------------------------------------------------
    $results = [System.Collections.Generic.List[object]]::new()
    $plan = [System.Collections.Generic.List[object]]::new()
    $targets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $rows) {
        $res = [pscustomobject][ordered]@{
            DamagedFile    = $r.DamagedFile
            SourceFile     = $r.SourceFile
            OutputFile     = $null
            Status         = 'Pending'
            Encoder        = $enc.Name
            Bitrate        = $null
            Tags           = $null
            TagDifferences = $null
            Detail         = $null
        }
        $results.Add($res)
        if ([string]::IsNullOrWhiteSpace($r.SourceFile)) { $res.Status = 'Skipped'; $res.Detail = 'no SourceFile'; continue }
        if (-not (Test-Path -LiteralPath $r.SourceFile -PathType Leaf)) { $res.Status = 'Failed'; $res.Detail = 'source file not found'; continue }
        $target = Get-ReencodeTarget -Mode $mode -DamagedFile $r.DamagedFile -SourceFile $r.SourceFile -OutputRoot $rootFull
        $res.OutputFile = $target
        if (-not $targets.Add($target)) { $res.Status = 'Skipped'; $res.Detail = 'another row has the same output file'; continue }
        $exists = Test-Path -LiteralPath $target -PathType Leaf
        $mustRecycle = ($mode -eq 'Replace' -and (Test-Path -LiteralPath $r.DamagedFile -PathType Leaf)) -or ($mode -ne 'Replace' -and $exists -and $Force)
        if ($mode -ne 'Replace' -and $exists -and -not $Force) { $res.Status = 'Skipped'; $res.Detail = 'output file already exists (use -Force to replace it)'; continue }
        if ($mustRecycle -and -not (Test-RecycleBinSupported -Path $target)) {
            $res.Status = 'Failed'; $res.Detail = 'the Recycle Bin is not available on this drive, so the old file cannot be kept'; continue
        }
        $plan.Add([pscustomobject]@{ Row = $r; Result = $res; Target = $target; Recycle = $mustRecycle })
    }

    # Check the damaged files' tags and measure their bitrate (one Python run).
    $read = Invoke-ReencodeHelper -Python $python -Mode read -Item @($plan | ForEach-Object { @{ damaged = $_.Row.DamagedFile; source = $_.Row.SourceFile } })
    for ($i = 0; $i -lt $plan.Count; $i++) {
        $p = $plan[$i]; $info = $read[$i]
        if (-not $info.ok) { $p.Result.Status = 'Failed'; $p.Result.Detail = $info.error; continue }
        $p.Result.Bitrate = if ($PSBoundParameters.ContainsKey('Bitrate')) { $Bitrate } elseif ($info.bitrate) { [int]$info.bitrate } else { $DefaultBitrate }
        $p | Add-Member -NotePropertyName Origin -NotePropertyValue $(if ($info.tagsValid) { 'damaged' } else { 'source' })
        $p.Result.Tags = if ($info.tagsValid) { 'damaged file' } else { 'source (damaged file''s tags not usable: ' + (@($info.tagProblems) -join '; ') + ')' }
        $p.Result.TagDifferences = @($info.differences) -join '; '
    }
    $work = @($plan | Where-Object { $_.Result.Status -eq 'Pending' })

    $action = switch ($mode) {
        'Replace' { 'Re-encode and replace (damaged files go to the Recycle Bin)' }
        'NextToSource' { 'Re-encode next to the source files' }
        'OutputRoot' { "Re-encode into '$rootFull'" }
    }
    if ($work.Count -gt 0 -and -not (Confirm-ShouldProcess -Cmdlet $PSCmdlet -Target ("{0} file(s)" -f $work.Count) -Action $action)) {
        foreach ($p in $work) { $p.Result.Status = 'WhatIf' }
        $work = @()
    }

    # --- Encode, tag, check, place ---------------------------------------------------
    $n = 0
    foreach ($p in $work) {
        $n++
        Write-Progress -Activity 'Invoke-TrackReencode' -Status ("{0} of {1}: {2}" -f $n, $work.Count, [System.IO.Path]::GetFileName($p.Target)) `
            -PercentComplete ([int](100 * ($n - 1) / $work.Count))
        $dir = [System.IO.Path]::GetDirectoryName($p.Target)
        $tmp = Join-Path $dir ('{0}.reencode-{1}.opus' -f [System.IO.Path]::GetFileNameWithoutExtension($p.Target), [guid]::NewGuid().ToString('N').Substring(0, 8))
        try {
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) { New-Item -ItemType Directory -Path $dir -Force -WhatIf:$false -Confirm:$false | Out-Null }
            $e = Invoke-OpusEncode -Encoder $enc -Source $p.Row.SourceFile -Output $tmp -Bitrate $p.Result.Bitrate
            if ($e.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $tmp -PathType Leaf)) { throw "encoder failed (exit $($e.ExitCode)): $($e.Output)" }

            $w = @(Invoke-ReencodeHelper -Python $python -Mode write -CheckOgg $checkOgg -Item @(@{
                    output = $tmp; origin = $p.Origin; damaged = $p.Row.DamagedFile; source = $p.Row.SourceFile }))[0]
            if ($w.error) { throw "writing the tags failed: $($w.error)" }
            if (-not $w.ok) { throw "new file failed its check: $(@($w.problems) -join '; ')" }
            $decode = Test-ReencodeDecode -Path $tmp
            if ($decode -and $decode -ne 'skipped') { throw "new file does not decode cleanly: $decode" }

            if ($p.Recycle) {
                $old = if ($mode -eq 'Replace') { $p.Row.DamagedFile } else { $p.Target }
                Remove-ToRecycleBin -LiteralPath $old
            }
            Move-Item -LiteralPath $tmp -Destination $p.Target -WhatIf:$false -Confirm:$false
            $p.Result.Status = 'Done'
            $p.Result.Detail = if ($decode -eq 'skipped') { 'decode check skipped (ffmpeg not installed)' } else { $null }
        }
        catch {
            $p.Result.Status = 'Failed'
            $p.Result.Detail = $_.Exception.Message
            Write-Warning "Invoke-TrackReencode: $($p.Row.DamagedFile): $($_.Exception.Message)"
        }
        finally {
            if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -WhatIf:$false -Confirm:$false -ErrorAction SilentlyContinue }
        }
    }
    Write-Progress -Activity 'Invoke-TrackReencode' -Completed

    $final = [object[]]$results.ToArray()
    if ($logFull -and -not $WhatIfPreference) {
        $lines = if ($PSVersionTable.PSVersion.Major -ge 6) { $final | ConvertTo-Csv } else { $final | ConvertTo-Csv -NoTypeInformation }
        [System.IO.File]::WriteAllText($logFull, (($lines -join "`r`n") + "`r`n"), [System.Text.UTF8Encoding]::new($true))
    }
    $count = @{}
    foreach ($r in $final) { $count[$r.Status] = 1 + $(if ($count.ContainsKey($r.Status)) { $count[$r.Status] } else { 0 }) }
    $summary = ($count.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0} {1}' -f $_.Value, $_.Name }) -join ', '
    Write-Host "Invoke-TrackReencode: $($final.Count) file(s): $summary." -ForegroundColor $(if ($count.ContainsKey('Failed')) { 'Yellow' } else { 'Green' })
    return $final
}
