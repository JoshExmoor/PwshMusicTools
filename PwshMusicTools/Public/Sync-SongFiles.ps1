function Sync-SongFiles {
    <#
    .SYNOPSIS
        Renames audio files in one folder so their names match the corresponding
        files in a reference folder, pairing files by leading track number.

    .DESCRIPTION
        Both folders are expected to contain the same album in (possibly) different
        formats or taggings. Files are paired by the track number at the start of the
        file name (e.g. "01", "1"). For each matched pair whose names differ, the file
        in the rename folder is renamed to match the reference file's name.

        By default, a pair is only renamed when both files have the same extension.
        Use -IgnoreExtension to pair files regardless of extension (e.g. a .flac file
        with a .mp3 reference); in that mode each renamed file keeps its own original
        extension and only its base name is changed to match the reference.

        The reference folder is never modified. The function supports -WhatIf and
        -Confirm; use -WhatIf to preview the renames without changing anything.

    .PARAMETER RenameDir
        The folder whose files will be renamed. Aliased as SourceDir.

    .PARAMETER ReferenceDir
        The reference folder. File names here are treated as the desired names and
        are never changed. Aliased as DestDir.

    .PARAMETER AudioExtensions
        Audio file extensions to consider, without the leading dot.
        Defaults to m4a, flac, ogg, opus, mp3.

    .PARAMETER IgnoreExtension
        Pair files even when their extensions differ. Each renamed file keeps its own
        extension; only its base name is changed to match the reference file. Without
        this switch, a pair whose extensions differ is skipped with a warning.

    .PARAMETER TitleMatchThreshold
        Minimum title similarity (0.0 to 1.0, default 0.6) required before a
        number-matched pair is actually renamed. Pairing is by leading track number,
        but two folders that are not the same release can still share track numbers
        (e.g. one edition inserts bonus tracks, shifting every later title). This
        guard compares the title portion of each pair (the name after the track
        number, minus extension) and SKIPS with a warning any pair whose titles are
        less similar than the threshold, so a shifted track listing is flagged rather
        than silently renamed to the wrong song. Set to 0 to disable the check.

    .PARAMETER DiscAware
        Pair files on a disc-aware track key. '1-01' is read as 101, and a folder
        numbered 101, 102, ... (a single disc 1 written with a disc prefix) is
        paired with a plain 01, 02, ... folder using the track part of the number.
        The title check also ignores accents and bracketed tags. A multi-disc
        folder (101, 102, 201, ...) against a flat plain folder is not paired.
        Without this switch 101 and 01 are different tracks and are skipped.

    .PARAMETER TitleFallback
        After pairing by track number, pair the remaining files whose normalised
        titles (case, accents, punctuation and bracketed tags ignored) are equal,
        unique among the unpaired files on both sides, and at least
        -TitleMatchThreshold similar. This handles folders whose track numbers
        differ. Skip warnings for these files are shown only if no title pair is
        found.

    .EXAMPLE
        Sync-SongFiles -RenameDir 'D:\MP3\Album' -ReferenceDir 'D:\FLAC\Album' -WhatIf

        Previews which files in the MP3 folder would be renamed to match the FLAC folder.

    .EXAMPLE
        Sync-SongFiles -RenameDir 'D:\MP3\Album' -ReferenceDir 'D:\FLAC\Album'

        Renames the MP3 files to match the FLAC names, prompting for confirmation.

    .EXAMPLE
        Sync-SongFiles -RenameDir 'D:\FLAC\Album' -ReferenceDir 'D:\MP3\Album' -IgnoreExtension

        Renames the FLAC files to match the MP3 base names while keeping the .flac
        extension (e.g. "1 track.flac" -> "01 Track.flac" when the reference is
        "01 Track.mp3").

    .EXAMPLE
        Sync-SongFiles -RenameDir 'D:\FLAC\Album' -ReferenceDir 'D:\MP3\Album' -IgnoreExtension -DiscAware

        Pairs "101 - Song.flac" with "01 - Song.mp3" (and "1-01 - Song.flac" with
        "01 - Song.mp3"), then renames the FLAC file to the MP3 base name.

    .EXAMPLE
        Sync-SongFiles -RenameDir 'D:\FLAC\Album' -ReferenceDir 'D:\MP3\Album' -IgnoreExtension -TitleFallback -WhatIf

        Also previews renames for files whose track numbers differ but whose titles
        match uniquely (e.g. "05 - Alpha.flac" against "06 - Alpha.mp3").
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    Param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [Alias('SourceDir')]
        [String]$RenameDir,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [Alias('DestDir')]
        [String]$ReferenceDir,

        [Parameter(Mandatory = $false)]
        [String[]]$AudioExtensions = @('m4a', 'flac', 'ogg', 'opus', 'mp3'),

        [Parameter(Mandatory = $false)]
        [Switch]$IgnoreExtension,

        [Parameter(Mandatory = $false)]
        [ValidateRange(0.0, 1.0)]
        [double]$TitleMatchThreshold = 0.6,

        [Parameter(Mandatory = $false)]
        [Switch]$DiscAware,

        [Parameter(Mandatory = $false)]
        [Switch]$TitleFallback
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    # Build a regex that matches a leading track number followed by any name and an
    # allowed audio extension. The track number is captured so pairs can be matched.
    $extAlternation = ($AudioExtensions | ForEach-Object { [Regex]::Escape($_) }) -join '|'
    $audioPattern = "^(?<track>\d+).*\.($extAlternation)$"

    # Get-TrackNumber, Get-TrackTitle and Get-StringSimilarity are shared module
    # helpers defined in Private\TrackMatching.ps1.

    # --- Validate inputs -------------------------------------------------------

    if (-not (Test-Path -LiteralPath $RenameDir)) {
        Write-Error "Rename directory '$RenameDir' is not a valid path."
        return
    }

    if (-not (Test-Path -LiteralPath $ReferenceDir)) {
        Write-Error "Reference directory '$ReferenceDir' is not a valid path."
        return
    }

    # --- Gather candidate audio files -----------------------------------------

    # $ToRename  : files that will be renamed.
    # $Reference : files whose names are authoritative (never modified).
    $ToRename = @(Get-ChildItem -LiteralPath $RenameDir -File |
        Where-Object { $_.Name -match $audioPattern })
    $Reference = @(Get-ChildItem -LiteralPath $ReferenceDir -File |
        Where-Object { $_.Name -match $audioPattern })

    if ($ToRename.Count -eq 0) {
        Write-Warning "No matching audio files found in rename folder '$RenameDir'. Nothing to do."
        return
    }

    if ($ToRename.Count -ne $Reference.Count) {
        Write-Warning ("Unequal number of songs: rename folder has {0}, reference folder has {1}." -f $ToRename.Count, $Reference.Count)
        Write-Warning ("Rename Folder: {0}" -f $RenameDir)
        Write-Warning ("Reference Folder: {0}" -f $ReferenceDir)
    }

    # Pairing key per file (FullName -> key). By default this is the leading track
    # number. With -DiscAware it comes from Get-TrackInfo ('1-01' -> 101) and a
    # single-disc-prefixed side (101, 102, ...) is reduced to its track part when
    # the other side is plain numbering.
    $RenKey = @{}
    $RefKey = @{}
    if ($DiscAware) {
        foreach ($f in $ToRename) { $RenKey[$f.FullName] = (Get-TrackInfo -Name $f.Name).Value }
        foreach ($f in $Reference) { $RefKey[$f.FullName] = (Get-TrackInfo -Name $f.Name).Value }
        $renNums = [int[]]@($ToRename | ForEach-Object { $RenKey[$_.FullName] } | Where-Object { $null -ne $_ })
        $refNums = [int[]]@($Reference | ForEach-Object { $RefKey[$_.FullName] } | Where-Object { $null -ne $_ })
        $renSeq = Test-TrackSequence -Number $renNums
        $refSeq = Test-TrackSequence -Number $refNums
        $renSingle = $renSeq.DiscPrefixed -and @($renSeq.Discs).Count -eq 1 -and $renSeq.Discs[0] -eq 1
        $refSingle = $refSeq.DiscPrefixed -and @($refSeq.Discs).Count -eq 1 -and $refSeq.Discs[0] -eq 1
        if ($renSingle -and -not $refSeq.DiscPrefixed) {
            foreach ($f in $ToRename) { if ($null -ne $RenKey[$f.FullName]) { $RenKey[$f.FullName] = $RenKey[$f.FullName] % 100 } }
        }
        elseif ($refSingle -and -not $renSeq.DiscPrefixed) {
            foreach ($f in $Reference) { if ($null -ne $RefKey[$f.FullName]) { $RefKey[$f.FullName] = $RefKey[$f.FullName] % 100 } }
        }
    }
    else {
        foreach ($f in $ToRename) { $RenKey[$f.FullName] = Get-TrackNumber -Name $f.Name }
        foreach ($f in $Reference) { $RefKey[$f.FullName] = Get-TrackNumber -Name $f.Name }
    }

    # Index reference files by track number for O(1) lookup and duplicate detection.
    $ReferenceByTrack = @{}
    foreach ($RefFile in $Reference) {
        $track = $RefKey[$RefFile.FullName]
        if ($null -eq $track) { continue }
        if ($ReferenceByTrack.ContainsKey($track)) {
            $ReferenceByTrack[$track] += $RefFile
        }
        else {
            $ReferenceByTrack[$track] = @($RefFile)
        }
    }

    # Index rename-folder files the same way, so duplicate track numbers on the
    # rename side are detected up front rather than failing later at Rename-Item
    # (two files renamed to the same target name).
    $RenameByTrack = @{}
    foreach ($RenFile in $ToRename) {
        $track = $RenKey[$RenFile.FullName]
        if ($null -eq $track) { continue }
        if ($RenameByTrack.ContainsKey($track)) {
            $RenameByTrack[$track] += $RenFile
        }
        else {
            $RenameByTrack[$track] = @($RenFile)
        }
    }

    # --- Determine the renames -------------------------------------------------

    $WarnedDuplicateTracks = @{}

    # With -TitleFallback the skip warnings for unpaired files are held back until
    # the title pass has had a chance to pair them. $UsedRef records the reference
    # files consumed by the primary pass.
    $Deferred = [System.Collections.Generic.List[object]]::new()
    $UsedRef = @{}
    $SkipWarn = {
        param($SkippedFile, $Message)
        if ($TitleFallback) {
            $Deferred.Add([pscustomobject]@{ File = $SkippedFile; Message = $Message })
        }
        else {
            Write-Warning $Message
        }
    }

    $Renames = foreach ($File in $ToRename) {
        $track = $RenKey[$File.FullName]
        if ($null -eq $track) {
            Write-Warning "Could not determine a track number for '$($File.Name)'. Skipping."
            continue
        }

        if ($RenameByTrack[$track].Count -gt 1) {
            # The loop visits each duplicate file, so warn only once per track.
            if ($TitleFallback) {
                $names = ($RenameByTrack[$track] | ForEach-Object { $_.Name }) -join ', '
                & $SkipWarn $File "Multiple files in the rename folder share track $track ($names). Skipping this track to avoid renaming them to the same name."
            }
            elseif (-not $WarnedDuplicateTracks.ContainsKey($track)) {
                $names = ($RenameByTrack[$track] | ForEach-Object { $_.Name }) -join ', '
                Write-Warning "Multiple files in the rename folder share track $track ($names). Skipping this track to avoid renaming them to the same name."
                $WarnedDuplicateTracks[$track] = $true
            }
            continue
        }

        if (-not $ReferenceByTrack.ContainsKey($track)) {
            & $SkipWarn $File "No reference file matches track $track ('$($File.Name)'). Skipping."
            continue
        }

        $refMatches = $ReferenceByTrack[$track]
        if ($refMatches.Count -gt 1) {
            $names = ($refMatches | ForEach-Object { $_.Name }) -join ', '
            Write-Warning "Multiple reference files match track $track ($names). Skipping this track."
            continue
        }

        $RefFile = $refMatches[0]

        if ($File.Extension -ne $RefFile.Extension) {
            if (-not $IgnoreExtension) {
                Write-Warning ("Extension mismatch for track {0}: rename '{1}' vs reference '{2}'. Skipping (use -IgnoreExtension to pair across extensions)." -f `
                    $track, $File.Name, $RefFile.Name)
                continue
            }
        }

        # Guard against pairing the wrong song. Files are matched by track number, but
        # two different releases can share numbers (e.g. an edition with extra tracks
        # shifts every later title). Compare the title portions and skip if they are
        # too dissimilar, so a shifted listing is flagged rather than mis-renamed.
        # The score is always computed so it can be shown in the preview table; the
        # threshold only governs whether a pair is skipped.
        if ($DiscAware) {
            $renameTitle = (Get-TrackInfo -Name $File.Name).Title
            $refTitle = (Get-TrackInfo -Name $RefFile.Name).Title
        }
        else {
            $renameTitle = Get-TrackTitle -Name $File.Name
            $refTitle = Get-TrackTitle -Name $RefFile.Name
        }
        $titleScore = Get-StringSimilarity -A $renameTitle -B $refTitle
        if ($TitleMatchThreshold -gt 0 -and $titleScore -lt $TitleMatchThreshold) {
            & $SkipWarn $File ("Title mismatch for track {0} (similarity {1:N2} < {2:N2}): rename '{3}' vs reference '{4}'. Skipping - these may be different releases. Lower -TitleMatchThreshold to override." -f `
                $track, $titleScore, $TitleMatchThreshold, $File.Name, $RefFile.Name)
            continue
        }
        $UsedRef[$RefFile.FullName] = $true

        # Determine the target name. Normally this is the reference file's full name.
        # With -IgnoreExtension, keep the rename file's own extension and take only
        # the reference file's base name.
        if ($IgnoreExtension) {
            $NewName = [System.IO.Path]::GetFileNameWithoutExtension($RefFile.Name) + $File.Extension
        }
        else {
            $NewName = $RefFile.Name
        }

        if ($File.Name -ne $NewName) {
            [PSCustomObject]@{
                Track       = $track
                CurrentName = $File.Name
                NewName     = $NewName
                FullPath    = $File.FullName
                TitleScore  = [Math]::Round($titleScore, 2)
                PairedBy    = 'Track'
            }
        }
    }

    $Renames = @($Renames)

    # --- Title fallback ----------------------------------------------------------

    if ($TitleFallback) {
        $leftRen = @($Deferred | ForEach-Object { $_.File } | Sort-Object FullName -Unique)
        $leftRef = @($Reference | Where-Object { -not $UsedRef.ContainsKey($_.FullName) })

        $renInfo = @{}
        foreach ($f in $leftRen) { $renInfo[$f.FullName] = Get-TrackInfo -Name $f.Name }
        $refInfo = @{}
        foreach ($f in $leftRef) { $refInfo[$f.FullName] = Get-TrackInfo -Name $f.Name }

        $renCount = @{}
        foreach ($i in $renInfo.Values) { $renCount[$i.Key] = 1 + [int]$renCount[$i.Key] }
        $refCount = @{}
        foreach ($i in $refInfo.Values) { $refCount[$i.Key] = 1 + [int]$refCount[$i.Key] }

        # Names that planned renames must not collide with: planned targets plus the
        # current names of files that are not being renamed.
        $taken = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $renamingPaths = @{}
        foreach ($r in $Renames) { [void]$taken.Add($r.NewName); $renamingPaths[$r.FullPath] = $true }
        foreach ($f in $ToRename) { if (-not $renamingPaths.ContainsKey($f.FullName)) { [void]$taken.Add($f.Name) } }

        $titlePaired = @{}
        $extra = [System.Collections.Generic.List[object]]::new()
        foreach ($File in $leftRen) {
            $ri = $renInfo[$File.FullName]
            if ($ri.Key -eq '' -or $renCount[$ri.Key] -ne 1 -or $refCount[$ri.Key] -ne 1) { continue }
            $RefFile = @($leftRef | Where-Object { $refInfo[$_.FullName].Key -eq $ri.Key })[0]
            if ($File.Extension -ne $RefFile.Extension -and -not $IgnoreExtension) { continue }
            $titleScore = Get-StringSimilarity -A $ri.Title -B $refInfo[$RefFile.FullName].Title
            if ($TitleMatchThreshold -gt 0 -and $titleScore -lt $TitleMatchThreshold) { continue }

            if ($IgnoreExtension) {
                $NewName = [System.IO.Path]::GetFileNameWithoutExtension($RefFile.Name) + $File.Extension
            }
            else {
                $NewName = $RefFile.Name
            }
            $titlePaired[$File.FullName] = $true
            if ($File.Name -ne $NewName) {
                if ($taken.Contains($NewName)) { continue }
                [void]$taken.Add($NewName)
                $extra.Add([PSCustomObject]@{
                    Track       = $RenKey[$File.FullName]
                    CurrentName = $File.Name
                    NewName     = $NewName
                    FullPath    = $File.FullName
                    TitleScore  = [Math]::Round($titleScore, 2)
                    PairedBy    = 'Title'
                })
            }
        }
        $Renames = @($Renames) + @($extra)

        $warned = @{}
        foreach ($d in $Deferred) {
            if ($titlePaired.ContainsKey($d.File.FullName)) { continue }
            if ($warned.ContainsKey($d.Message)) { continue }
            $warned[$d.Message] = $true
            Write-Warning $d.Message
        }
    }

    # --- Apply the renames -----------------------------------------------------

    if ($Renames.Count -eq 0) {
        Write-Host "No files to rename. Names already match the reference folder."
        return
    }

    Write-Host "The following files will be renamed to match the reference folder:"
    if ($TitleFallback) {
        $Renames | Format-Table -Property Track, CurrentName, NewName, TitleScore, PairedBy -AutoSize
    }
    else {
        $Renames | Format-Table -Property Track, CurrentName, NewName, TitleScore -AutoSize
    }

    # Confirm once for the whole batch rather than once per file. ShouldProcess also
    # drives -WhatIf: under -WhatIf it reports the batch and returns $false without
    # prompting, so no renames are performed.
    $target = "$($Renames.Count) file(s) in '$RenameDir'"
    if (-not $PSCmdlet.ShouldProcess($target, "Rename to match reference folder")) {
        return
    }

    foreach ($Rename in $Renames) {
        # Confirmation already handled once above; suppress any per-item prompt that
        # an elevated $ConfirmPreference would otherwise trigger here.
        Rename-Item -LiteralPath $Rename.FullPath -NewName $Rename.NewName -Confirm:$false
    }
}
