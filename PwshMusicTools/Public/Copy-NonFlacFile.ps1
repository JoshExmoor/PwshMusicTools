function Copy-NonFlacFile {
    <#
    .SYNOPSIS
        Copies every file except FLAC (or other excluded extensions) from one or
        more source folders to a destination folder, keeping the folder tree.
    .DESCRIPTION
        Walks each -Source folder recursively and copies every file whose
        extension is not in -ExcludeExtension to the same relative path under
        -Destination. By default only .flac is skipped, so the result is the
        "everything except the lossless audio" side of a music library: MP3s,
        cue sheets, covers, logs.
        Rules:
          - Destination folders are created only when they receive a file. A
            folder holding only excluded files is not created.
          - An existing destination file is skipped when it is unchanged (same
            size and a modified time within 2 seconds of the source, which covers
            FAT/exFAT timestamp rounding). A destination file that is newer than
            the source by more than 2 seconds is not overwritten unless -Force is
            given. Anything else is copied. The source modified time is kept on
            the copy, and the copy's length is checked afterwards.
          - All paths are used literally, so names containing [ ] * ? are copied
            correctly.
          - Hidden and system files and folders are skipped unless
            -IncludeHidden is given.
          - Junctions and symbolic links to folders are never followed.
          - -Destination may not be the same folder as a -Source. A -Destination
            inside a -Source is left out of the walk, so copies are not re-copied.
          - With several -Source folders the results merge into one destination
            tree. If two sources map to the same destination file in one run, the
            first wins and the later one is skipped with a warning.
          - A file that cannot be copied (locked, access denied, path too long)
            gives a warning and a Failed count, and the run continues.
        The files are listed first, then the copy runs. Progress is shown with
        Write-Progress (percentage of files handled, the current folder, and
        running counts), and -Verbose writes one line per file with its action.
        Silence the progress bar with -ProgressAction SilentlyContinue or by
        setting $ProgressPreference = 'SilentlyContinue'.
        The copy is confirmed once for the whole batch. Under -WhatIf nothing is
        copied or created, but the walk, progress, verbose lines, report and
        summary are produced as usual, with WouldCopy in place of Copied.
        Returns one summary object: Source, Destination, Copied, WouldCopy,
        SkippedUnchanged, SkippedNewer, SkippedHidden, SkippedDuplicate,
        Excluded, Failed, BytesCopied, Duration, StartTime and EndTime (ISO 8601
        text) and Partial (true when the run was cut short).
    .PARAMETER Source
        One or more folders to copy from. Accepts pipeline input, including
        folder objects from Get-Item/Get-ChildItem. Used literally.
    .PARAMETER Destination
        The folder to copy into. Created when the first file is copied.
    .PARAMETER ExcludeExtension
        Extensions to skip, with or without the leading dot, case-insensitive.
        Default is .flac. A value you pass replaces the default, so
        '.mp3','.jpg' skips mp3 and jpg files and copies flac files. An empty
        array excludes nothing.
    .PARAMETER IncludeHidden
        Also copy hidden and system files and walk hidden folders.
    .PARAMETER Force
        Overwrite a destination file that is newer than its source.
    .PARAMETER ReportPath
        Writes a UTF-8 CSV with one row per file considered (columns SourcePath,
        DestinationPath, Action, Note). The path is checked before anything is
        copied, and the file is written even when the run is interrupted.
    .EXAMPLE
        Copy-NonFlacFile -Source 'D:\Music' -Destination 'E:\Unsorted MP3\00 - Converted'
        Copies everything except .flac files from D:\Music, keeping the tree.
    .EXAMPLE
        Copy-NonFlacFile -Source 'D:\Music' -Destination 'E:\Lossy' -ExcludeExtension .flac,.wav
        Skips both .flac and .wav files.
    .EXAMPLE
        Copy-NonFlacFile -Source 'D:\Music' -Destination 'E:\Lossy' -WhatIf -Verbose
        Previews the run: one verbose line per file, nothing copied or created.
    .EXAMPLE
        Copy-NonFlacFile -Source 'D:\Music' -Destination 'E:\Lossy' -ReportPath 'C:\Temp\copy.csv'
        Copies the files and writes a CSV of every file and what happened to it.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
        [Alias('Path', 'PSPath')]
        [ValidateNotNullOrEmpty()]
        [string[]]$Source,

        [Parameter(Mandatory = $true, Position = 1)]
        [ValidateNotNullOrEmpty()]
        [string]$Destination,

        [AllowEmptyCollection()]
        [string[]]$ExcludeExtension = @('.flac'),

        [switch]$IncludeHidden,

        [switch]$Force,

        [string]$ReportPath
    )
    begin {
        Set-StrictMode -Version Latest
        $csvFull = $null
        if ($PSBoundParameters.ContainsKey('ReportPath')) {
            # Checked before anything is walked or copied (Private\ReportPath.ps1).
            $csvFull = Get-WritableReportPath -Value $ReportPath -Name 'ReportPath'
        }
        $sources = [System.Collections.Generic.List[string]]::new()
    }
    process {
        foreach ($s in $Source) { $sources.Add($s) }
    }
    end {
        $cmp = [StringComparison]::OrdinalIgnoreCase
        $sep = [System.IO.Path]::DirectorySeparatorChar
        $fullOf = {
            param([string]$p)
            $f = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($p)
            $root = [System.IO.Path]::GetPathRoot($f)
            if ($f.Length -gt $root.Length) { $f = $f.TrimEnd('\', '/') }
            return $f
        }

        # --- Validate everything before touching anything ----------------------
        $destFull = & $fullOf $Destination
        if (Test-Path -LiteralPath $destFull -PathType Leaf) {
            throw "Destination '$destFull' is a file, not a folder."
        }
        $roots = [System.Collections.Generic.List[string]]::new()
        foreach ($s in $sources) {
            $full = & $fullOf $s
            if (-not (Test-Path -LiteralPath $full -PathType Container)) {
                throw "Source '$s' is not an existing folder."
            }
            $item = Get-Item -LiteralPath $full -Force
            if ($item.LinkType -in @('Junction', 'SymbolicLink')) {
                throw "Source '$full' is a $($item.LinkType); refusing to copy through it."
            }
            if ($full.Equals($destFull, $cmp)) {
                throw "Destination '$destFull' is the same folder as the source."
            }
            $roots.Add($full)
        }

        $excluded = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($e in $ExcludeExtension) {
            $t = $e.Trim()
            if ($t -eq '' -or $t -eq '.') { continue }
            if (-not $t.StartsWith('.')) { $t = ".$t" }
            $null = $excluded.Add($t)
        }
        $skipAttr = [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System

        $rows = [System.Collections.Generic.List[object]]::new()
        $count = @{
            Copied = 0; WouldCopy = 0; SkippedUnchanged = 0; SkippedNewer = 0; SkippedHidden = 0
            SkippedDuplicate = 0; Excluded = 0; Failed = 0
        }
        [long]$bytesCopied = 0
        $addRow = {
            param([string]$Src, [string]$Dst, [string]$Action, [string]$Note)
            $rows.Add([pscustomobject]@{ SourcePath = $Src; DestinationPath = $Dst; Action = $Action; Note = $Note })
            $count[$Action]++
            if ($Note) { Write-Verbose "${Action}: $Src ($Note)" }
            elseif ($Dst) { Write-Verbose "${Action}: $Src -> $Dst" }
            else { Write-Verbose "${Action}: $Src" }
        }

        $start = [DateTime]::Now
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        $partial = $true
        try {
            # --- Enumerate -----------------------------------------------------
            $files = [System.Collections.Generic.List[object]]::new()
            foreach ($root in $roots) {
                $stack = [System.Collections.Generic.Stack[string]]::new()
                $stack.Push($root)
                while ($stack.Count -gt 0) {
                    $dir = $stack.Pop()
                    try {
                        $entries = [System.IO.DirectoryInfo]::new($dir).GetFileSystemInfos()
                    }
                    catch {
                        Write-Warning "Copy-NonFlacFile: cannot read '$dir': $($_.Exception.Message)"
                        & $addRow $dir '' 'Failed' "Cannot read folder: $($_.Exception.Message)"
                        continue
                    }
                    $subDirs = [System.Collections.Generic.List[string]]::new()
                    foreach ($entry in $entries) {
                        $isDir = $entry.Attributes -band [System.IO.FileAttributes]::Directory
                        if ($isDir) {
                            if ($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
                                Write-Verbose "Not following link: $($entry.FullName)"
                                continue
                            }
                            if ($entry.FullName.Equals($destFull, $cmp)) {
                                Write-Verbose "Skipping destination folder inside the source: $($entry.FullName)"
                                continue
                            }
                            if (-not $IncludeHidden -and ($entry.Attributes -band $skipAttr)) {
                                Write-Verbose "Skipping hidden folder: $($entry.FullName)"
                                continue
                            }
                            $subDirs.Add($entry.FullName)
                        }
                        else {
                            $files.Add([pscustomobject]@{
                                Root = $root; Info = $entry; Hidden = [bool]($entry.Attributes -band $skipAttr)
                            })
                        }
                    }
                    for ($i = $subDirs.Count - 1; $i -ge 0; $i--) { $stack.Push($subDirs[$i]) }
                }
            }

            # --- Confirm once for the batch ------------------------------------
            $copyForReal = Confirm-ShouldProcess -Cmdlet $PSCmdlet -Action 'Copy files' `
                -Target "$($files.Count) file(s) from $($roots.Count) source folder(s) to '$destFull'"

            # --- Copy ----------------------------------------------------------
            $total = $files.Count
            $done = 0
            $lastFolder = $null
            $lastProgress = -1
            $madeDirs = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $claimed = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($f in $files) {
                $info = $f.Info
                $folder = $info.DirectoryName
                if ($folder -ne $lastFolder -or ($clock.ElapsedMilliseconds - $lastProgress) -ge 250) {
                    $pct = if ($total -gt 0) { [int][Math]::Min(100, [Math]::Floor($done * 100 / $total)) } else { 100 }
                    $failedNow = $count['Failed']
                    $skippedNow = $count['SkippedUnchanged'] + $count['SkippedNewer'] + $count['SkippedHidden'] + $count['SkippedDuplicate'] + $count['Excluded']
                    $doneNow = $count['Copied'] + $count['WouldCopy']
                    $verb = if ($copyForReal) { 'Copied' } else { 'Would copy' }
                    Write-Progress -Activity 'Copy-NonFlacFile' -Status $folder -PercentComplete $pct `
                        -CurrentOperation "$verb $doneNow, skipped $skippedNow, failed $failedNow"
                    $lastFolder = $folder
                    $lastProgress = $clock.ElapsedMilliseconds
                }
                $done++
                $src = $info.FullName
                if ($excluded.Contains($info.Extension)) {
                    & $addRow $src '' 'Excluded' "Extension $($info.Extension)"
                    continue
                }
                if ($f.Hidden -and -not $IncludeHidden) {
                    & $addRow $src '' 'SkippedHidden' 'Hidden or system file'
                    continue
                }
                $rel = [System.IO.Path]::GetRelativePath($f.Root, $src)
                $dst = [System.IO.Path]::Combine($destFull, $rel)
                if (-not $claimed.Add($dst)) {
                    Write-Warning "Copy-NonFlacFile: '$src' maps to '$dst', already taken by an earlier source; skipped."
                    & $addRow $src $dst 'SkippedDuplicate' 'Same destination as an earlier file in this run'
                    continue
                }
                try {
                    $dstInfo = [System.IO.FileInfo]::new($dst)
                    if ([System.IO.Directory]::Exists($dst)) {
                        throw "Destination '$dst' is an existing folder."
                    }
                    if ($dstInfo.Exists) {
                        $diff = ($info.LastWriteTimeUtc - $dstInfo.LastWriteTimeUtc).TotalSeconds
                        if ($dstInfo.Length -eq $info.Length -and [Math]::Abs($diff) -le 2) {
                            & $addRow $src $dst 'SkippedUnchanged' ''
                            continue
                        }
                        if ($diff -lt -2 -and -not $Force) {
                            & $addRow $src $dst 'SkippedNewer' 'Destination is newer; use -Force to overwrite'
                            continue
                        }
                    }
                    if (-not $copyForReal) {
                        & $addRow $src $dst 'WouldCopy' ''
                        continue
                    }
                    $dstDir = [System.IO.Path]::GetDirectoryName($dst)
                    if ($madeDirs.Add($dstDir)) {
                        $null = [System.IO.Directory]::CreateDirectory($dstDir)
                    }
                    if ($dstInfo.Exists -and ($dstInfo.Attributes -band [System.IO.FileAttributes]::ReadOnly)) {
                        $dstInfo.Attributes = $dstInfo.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)
                    }
                    [System.IO.File]::Copy($src, $dst, $true)
                    [System.IO.File]::SetLastWriteTimeUtc($dst, $info.LastWriteTimeUtc)
                    $newLen = [System.IO.FileInfo]::new($dst).Length
                    if ($newLen -ne $info.Length) {
                        throw "Copied length $newLen does not match source length $($info.Length)."
                    }
                    $bytesCopied += $info.Length
                    & $addRow $src $dst 'Copied' ''
                }
                catch {
                    Write-Warning "Copy-NonFlacFile: failed to copy '$src': $($_.Exception.Message)"
                    & $addRow $src $dst 'Failed' $_.Exception.Message
                }
            }
            $partial = $false
        }
        finally {
            Write-Progress -Activity 'Copy-NonFlacFile' -Completed
            $clock.Stop()
            # Written in 'finally' so an interrupted run still leaves a report.
            if ($csvFull) {
                try {
                    $rows | Export-Csv -LiteralPath $csvFull -NoTypeInformation -Encoding UTF8 -WhatIf:$false -Confirm:$false
                }
                catch {
                    Write-Warning "Copy-NonFlacFile: could not write ReportPath '$csvFull': $($_.Exception.Message)"
                }
            }
        }

        $iso = 'yyyy-MM-ddTHH:mm:sszzz'
        $summary = [pscustomobject][ordered]@{
            Source           = [string[]]$roots.ToArray()
            Destination      = $destFull
            Copied           = $count['Copied']
            WouldCopy        = $count['WouldCopy']
            SkippedUnchanged = $count['SkippedUnchanged']
            SkippedNewer     = $count['SkippedNewer']
            SkippedHidden    = $count['SkippedHidden']
            SkippedDuplicate = $count['SkippedDuplicate']
            Excluded         = $count['Excluded']
            Failed           = $count['Failed']
            BytesCopied      = $bytesCopied
            Duration         = $clock.Elapsed
            StartTime        = $start.ToString($iso)
            EndTime          = [DateTime]::Now.ToString($iso)
            Partial          = $partial
        }
        Write-Host ("Copy-NonFlacFile: {0} {1}, skipped {2}, excluded {3}, failed {4}." -f
            $(if ($copyForReal) { 'copied' } else { 'would copy' }),
            ($count['Copied'] + $count['WouldCopy']),
            ($count['SkippedUnchanged'] + $count['SkippedNewer'] + $count['SkippedHidden'] + $count['SkippedDuplicate']),
            $count['Excluded'], $count['Failed']) -ForegroundColor $(if ($count['Failed']) { 'Yellow' } else { 'Green' })
        return $summary
    }
}
