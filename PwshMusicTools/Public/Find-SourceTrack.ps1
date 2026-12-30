function Find-SourceTrack {
<#
.SYNOPSIS
    Find the source file (by default the FLAC) of each damaged or unwanted track
    in another folder tree, so it can be re-encoded.

.DESCRIPTION
    Find-SourceTrack takes a list of audio files - the CSV report written by
    check_ogg.py --csv, and/or files passed with -Path - and looks for the
    matching source file of each one under -SourceDirectory (or in a file
    listing, -SourceListing). The trees may be laid out differently and the
    names may differ slightly.

    Matching works in two steps:
      1. Album. Each damaged file's folder, with all its audio files, is
         matched to the best albums in the source tree by the same scoring as
         Find-AlbumMatch: shared track titles, artist folder, album name, year
         and track numbers. Genre levels, disc sub-folders (CD1 ...) and
         disc-prefixed numbering (101, 102 ...) are handled.
      2. Track. Within the best album, the track with the same disc and track
         number is taken when its title is similar enough (-MinTitleSimilarity);
         otherwise the most similar title (at least 0.85). When the best album
         has no match, the next candidate albums (-Top) are tried.

    Each damaged file gets one row:
      DamagedFile, SourceFile (blank when nothing matched), Confidence (High,
      Review or None), Reencode (TRUE for High rows only), MatchedBy ('track
      number' or 'title'), Reasons (semicolon-separated), Problems (from the
      check_ogg.py report), DamagedAlbum, SourceAlbum, AlbumScore,
      AlbumConfidence, TitleSimilarity.
    A row is High when the album is a High match, the track was found by its
    number with a title similarity of at least 0.85 in the best album, and no
    other damaged file matched the same source file. Review the CSV, correct
    SourceFile where needed and set Reencode to TRUE on the rows to re-encode.
    The CSV is UTF-8 with a byte order mark, so Excel opens it correctly.

    The command only reads; with -OutputCsv it writes that one file.

.PARAMETER InputCsv
    CSV report(s) listing the damaged files, e.g. from check_ogg.py --csv. The
    file paths are read from the Path column (or FullName); a file listed on
    several rows (one per problem) is matched once, and its Problem values are
    collected.

.PARAMETER Path
    Damaged files, as paths or from the pipeline (e.g. Get-ChildItem).

.PARAMETER SourceDirectory
    Folder tree(s) holding the source files. Give this or -SourceListing.

.PARAMETER SourceListing
    CSV listing(s) of the source tree (Name, FullName, Directory, Length, as
    written by Get-ChildItem -Recurse | Select-Object Name, FullName,
    Directory, Length | Export-Csv), for drives that are offline.

.PARAMETER Extension
    Source file extensions to match, with or without the dot. Default flac.

.PARAMETER OutputCsv
    Where to write the review CSV. Its folder must exist; it is checked before
    any work starts. With -WhatIf the rows are returned but nothing is written.

.PARAMETER MinTitleSimilarity
    Title similarity (0-1) a same-numbered track needs to be accepted. Default
    0.6; 0 accepts any same-numbered track.

.PARAMETER Top
    Candidate albums tried per damaged album (1-20). Default 3.

.PARAMETER MinScore
    Candidate albums scoring below this (0-1) are not considered. Default 0.3.

.EXAMPLE
    python check_ogg.py "E:\Unsorted MP3" --csv .\ogg-report.csv
    Find-SourceTrack -InputCsv .\ogg-report.csv -SourceDirectory 'H:\IncomingLossless', 'H:\Lossless' -OutputCsv .\sources.csv

    Finds the FLAC of every damaged Opus file and writes sources.csv for review.

.EXAMPLE
    Get-ChildItem 'E:\Music\Artist\Album' -Filter *.opus |
        Find-SourceTrack -SourceDirectory 'H:\Lossless' | Format-Table DamagedFile, SourceFile, Confidence

    Shows the source FLAC of each track of one album.
#>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Low')]
    [OutputType([object[]])]
    param(
        [string[]] $InputCsv,

        [Parameter(ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName')]
        [string[]] $Path,

        [string[]] $SourceDirectory,

        [string[]] $SourceListing,

        [ValidateNotNullOrEmpty()]
        [string[]] $Extension = @('flac'),

        [string] $OutputCsv,

        [ValidateRange(0, 1)]
        [double] $MinTitleSimilarity = 0.6,

        [ValidateRange(1, 20)]
        [int] $Top = 3,

        [ValidateRange(0, 1)]
        [double] $MinScore = 0.3
    )

    begin {
        Set-StrictMode -Version Latest
        if ([bool]$SourceDirectory -eq [bool]$SourceListing) {
            throw 'Find-SourceTrack: give either -SourceDirectory or -SourceListing.'
        }
        $csvFull = if ($OutputCsv) { Get-WritableReportPath -Value $OutputCsv -Name 'OutputCsv' } else { $null }
        $cmp = [System.StringComparer]::OrdinalIgnoreCase

        # Damaged files in input order, each with the problems reported for it.
        $damaged = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[string]]]::new($cmp)
        $order = [System.Collections.Generic.List[string]]::new()
        $addDamaged = {
            param([string] $File, [string] $Problem)
            $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($File)
            if (-not $damaged.ContainsKey($full)) {
                $damaged[$full] = [System.Collections.Generic.List[string]]::new()
                $order.Add($full)
            }
            if ($Problem -and -not $damaged[$full].Contains($Problem)) { $damaged[$full].Add($Problem) }
        }
        foreach ($c in @($InputCsv)) {
            if (-not $c) { continue }
            $cFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($c)
            if (-not (Test-Path -LiteralPath $cFull -PathType Leaf)) { throw "Find-SourceTrack: input CSV '$cFull' does not exist." }
            $rows = @(Import-Csv -LiteralPath $cFull -Encoding UTF8)
            if ($rows.Count -eq 0) { continue }
            $cols = @($rows[0].PSObject.Properties.Name)
            $col = if ($cols -contains 'Path') { 'Path' } elseif ($cols -contains 'FullName') { 'FullName' } else { $null }
            if (-not $col) { throw "Find-SourceTrack: '$cFull' needs a Path or FullName column (found: $($cols -join ', '))." }
            $hasProblem = $cols -contains 'Problem'
            foreach ($r in $rows) {
                if ([string]::IsNullOrWhiteSpace($r.$col)) { continue }
                & $addDamaged $r.$col $(if ($hasProblem) { $r.Problem } else { $null })
            }
        }
    }

    process {
        foreach ($p in @($Path)) { if ($p) { & $addDamaged $p $null } }
    }

    end {
        if ($order.Count -eq 0) {
            Write-Warning 'Find-SourceTrack: no damaged files given. Use -InputCsv and/or -Path.'
            return
        }
        $ext = [System.Collections.Generic.HashSet[string]]::new(
            [string[]]@($Extension | ForEach-Object { '.' + $_.Trim().TrimStart('.') }), $cmp)
        $audioExt = [System.Collections.Generic.HashSet[string]]::new([string[]](Get-AudioExtension), $cmp)

        # --- Source albums (only files with -Extension) -----------------------
        $albums = [System.Collections.Generic.List[object]]::new()
        $roots = if ($SourceDirectory) { $SourceDirectory } else { $SourceListing }
        foreach ($r in $roots) {
            Write-Progress -Activity 'Find-SourceTrack' -Status "Reading $r"
            $listing = if ($SourceDirectory) { Get-LiveListing -Path $r } else { Read-MusicListing -Path $r }
            $dirs = [System.Collections.Generic.List[string]]::new()
            $names = [System.Collections.Generic.List[string]]::new()
            for ($i = 0; $i -lt $listing.Name.Count; $i++) {
                if ($ext.Contains([System.IO.Path]::GetExtension($listing.Name[$i]))) {
                    $dirs.Add($listing.Dir[$i]); $names.Add($listing.Name[$i])
                }
            }
            $filtered = [pscustomobject]@{ Root = $listing.Root; Dir = $dirs.ToArray(); Name = $names.ToArray() }
            $albums.AddRange([object[]](New-AlbumTable -Files $filtered -Root $filtered.Root))
        }
        Write-Progress -Activity 'Find-SourceTrack' -Status 'Indexing source titles'
        $albumArray = [object[]]$albums.ToArray()
        $context = @{ Index = (Build-TitleIndex -Albums $albumArray); ArtistCache = @{} }

        # --- Group the damaged files by album folder ----------------------------
        $byAlbum = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[string]]]::new($cmp)
        $albumOrder = [System.Collections.Generic.List[string]]::new()
        foreach ($f in $order) {
            $dir = [System.IO.Path]::GetDirectoryName($f)
            $albumDir = $dir
            $parent = [System.IO.Path]::GetDirectoryName($dir)
            if ($parent -and $null -ne (Get-DiscFolderNumber -Name ([System.IO.Path]::GetFileName($dir)))) { $albumDir = $parent }
            if (-not $byAlbum.ContainsKey($albumDir)) {
                $byAlbum[$albumDir] = [System.Collections.Generic.List[string]]::new()
                $albumOrder.Add($albumDir)
            }
            $byAlbum[$albumDir].Add($f)
        }

        $rows = [System.Collections.Generic.List[object]]::new()
        $done = 0
        foreach ($albumDir in $albumOrder) {
            $done++
            Write-Progress -Activity 'Find-SourceTrack' -Status "Matching $albumDir ($done of $($albumOrder.Count))" `
                -PercentComplete ([int](100 * ($done - 1) / $albumOrder.Count))

            # The damaged album: every audio file in its folder (and disc sub-folders),
            # so the album can be recognised by all its titles, plus any listed
            # damaged file that is no longer on disk.
            $dirs = [System.Collections.Generic.List[string]]::new()
            $names = [System.Collections.Generic.List[string]]::new()
            $present = [System.Collections.Generic.HashSet[string]]::new($cmp)
            if (Test-Path -LiteralPath $albumDir -PathType Container) {
                $folders = @(Get-Item -LiteralPath $albumDir) + @(Get-ChildItem -LiteralPath $albumDir -Directory -ErrorAction SilentlyContinue |
                    Where-Object { $null -ne (Get-DiscFolderNumber -Name $_.Name) })
                foreach ($fd in $folders) {
                    foreach ($fi in (Get-ChildItem -LiteralPath $fd.FullName -File -ErrorAction SilentlyContinue)) {
                        if ($audioExt.Contains($fi.Extension)) {
                            $dirs.Add($fd.FullName.TrimEnd('\', '/')); $names.Add($fi.Name); [void]$present.Add($fi.FullName)
                        }
                    }
                }
            }
            foreach ($f in $byAlbum[$albumDir]) {
                if (-not $present.Contains($f)) {
                    $dirs.Add([System.IO.Path]::GetDirectoryName($f).TrimEnd('\', '/')); $names.Add([System.IO.Path]::GetFileName($f))
                }
            }
            # Root two levels up, so the folder above the album counts as its artist.
            $artistDir = [System.IO.Path]::GetDirectoryName($albumDir)
            $root = if ($artistDir -and [System.IO.Path]::GetDirectoryName($artistDir)) { [System.IO.Path]::GetDirectoryName($artistDir) }
                    elseif ($artistDir) { $artistDir } else { $albumDir }
            $listing = [pscustomobject]@{ Root = $root.TrimEnd('\', '/'); Dir = $dirs.ToArray(); Name = $names.ToArray() }
            $srcAlbum = @(New-AlbumTable -Files $listing -Root $listing.Root | Where-Object { $_.Path -eq $albumDir.TrimEnd('\', '/') }) | Select-Object -First 1
            # @() outside the if: assigning an if's empty result would give $null.
            $candidates = @(if ($srcAlbum -and $albumArray.Count) {
                Get-AlbumCandidate -Source $srcAlbum -Albums $albumArray -Context $context -Top $Top -MinScore $MinScore
            })

            foreach ($f in $byAlbum[$albumDir]) {
                $reasons = [System.Collections.Generic.List[string]]::new()
                if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { $reasons.Add('damaged file not found on disk') }
                $i = -1
                if ($srcAlbum) { $i = [array]::FindIndex([string[]]$srcAlbum.Tracks.File, [Predicate[string]] { param($x) $cmp.Equals($x, $f) }) }
                $disc = if ($i -ge 0) { $srcAlbum.Tracks.Disc[$i] } else { 1 }
                $track = if ($i -ge 0) { $srcAlbum.Tracks.Track[$i] } else { 0 }
                $title = if ($i -ge 0) { $srcAlbum.Tracks.Title[$i] } else { (Get-TrackInfo -Name $f).Title }
                $raw = Get-RawTrackTitle -Name $f

                $chosen = $null; $rank = 0; $fallback = $null; $fallbackRank = 0; $notes = [System.Collections.Generic.List[string]]::new()
                for ($k = 0; $k -lt $candidates.Count; $k++) {
                    $m = Find-TrackInAlbum -Disc $disc -Track $track -Title $title -RawTitle $raw -Album $candidates[$k].Album -MinTitleSimilarity $MinTitleSimilarity
                    if ($m.Note -and $k -eq 0) { $notes.Add($m.Note) }
                    if ($m.Index -lt 0) { continue }
                    if ($m.How -eq 'track number') { $chosen = $m; $rank = $k; break }
                    if (-not $fallback) { $fallback = $m; $fallbackRank = $k }
                }
                if (-not $chosen -and $fallback) { $chosen = $fallback; $rank = $fallbackRank }

                $cand = if ($chosen) { $candidates[$rank] } elseif ($candidates.Count) { $candidates[0] } else { $null }
                $tier = if ($cand) {
                    Get-AlbumMatchTier -Score $cand.Score -Matched $cand.Matched -SourceCount $srcAlbum.Count -MatchCount $cand.Album.Count -Close $cand.Close -SameAlbum $cand.SameAlbum
                } else { 'None' }
                if (-not $candidates.Count) { $reasons.Add('no matching album found') }
                elseif ($cand) { foreach ($r in $cand.Reasons) { $reasons.Add($r) } }
                if ($chosen) {
                    if ($rank -gt 0) { $reasons.Add("found in candidate album $($rank + 1), not the best match") }
                    if ($chosen.How -eq 'title') {
                        $srcTrack = $cand.Album.Tracks
                        $reasons.Add(("matched by title; track number differs ({0} vs {1})" -f $track, $srcTrack.Track[$chosen.Index]))
                    }
                    if ($chosen.Note) { $reasons.Add($chosen.Note) }
                }
                elseif ($candidates.Count) {
                    $reasons.Add('no matching track in the candidate albums')
                    foreach ($n in $notes) { $reasons.Add($n) }
                }

                $high = $chosen -and $chosen.How -eq 'track number' -and $rank -eq 0 -and $tier -eq 'High' -and
                        $null -ne $chosen.TitleSimilarity -and $chosen.TitleSimilarity -ge $script:SourceTrackSettings.HighTitleSimilarity
                $rows.Add([pscustomobject][ordered]@{
                        DamagedFile     = $f
                        SourceFile      = if ($chosen) { $cand.Album.Tracks.File[$chosen.Index] } else { '' }
                        Confidence      = if (-not $chosen) { 'None' } elseif ($high) { 'High' } else { 'Review' }
                        Reencode        = if ($high) { 'TRUE' } else { 'FALSE' }
                        MatchedBy       = if ($chosen) { $chosen.How } else { '' }
                        Reasons         = ($reasons -join '; ')
                        Problems        = ($damaged[$f] -join '; ')
                        DamagedAlbum    = $albumDir
                        SourceAlbum     = if ($cand) { $cand.Album.Path } else { '' }
                        AlbumScore      = if ($cand) { [Math]::Round($cand.Score, 3) } else { $null }
                        AlbumConfidence = $tier
                        TitleSimilarity = if ($chosen -and $null -ne $chosen.TitleSimilarity) { [Math]::Round($chosen.TitleSimilarity, 3) } else { $null }
                    })
            }
        }
        Write-Progress -Activity 'Find-SourceTrack' -Completed

        # The same source file matched to more than one damaged file needs a look.
        $bySource = $rows | Where-Object { $_.SourceFile } | Group-Object { $_.SourceFile.ToLowerInvariant() } | Where-Object Count -gt 1
        foreach ($g in $bySource) {
            foreach ($r in $g.Group) {
                $others = @($g.Group | Where-Object { $_ -ne $r } | ForEach-Object { [System.IO.Path]::GetFileName($_.DamagedFile) })
                $r.Reasons = (@($r.Reasons, "source file also matched to: $($others -join ', ')") | Where-Object { $_ }) -join '; '
                if ($r.Confidence -eq 'High') { $r.Confidence = 'Review'; $r.Reencode = 'FALSE' }
            }
        }

        $final = [object[]]$rows.ToArray()
        if ($csvFull -and (Confirm-ShouldProcess -Cmdlet $PSCmdlet -Target $csvFull -Action 'Write source track matches')) {
            $lines = if ($PSVersionTable.PSVersion.Major -ge 6) { $final | ConvertTo-Csv } else { $final | ConvertTo-Csv -NoTypeInformation }
            [System.IO.File]::WriteAllText($csvFull, (($lines -join "`r`n") + "`r`n"), [System.Text.UTF8Encoding]::new($true))
        }

        $count = @{ High = 0; Review = 0; None = 0 }
        foreach ($r in $final) { $count[$r.Confidence]++ }
        Write-Host ("Find-SourceTrack: {0} file(s): {1} High, {2} Review, {3} not found." -f $final.Count, $count.High, $count.Review, $count.None) `
            -ForegroundColor $(if ($count.Review -or $count.None) { 'Yellow' } else { 'Green' })
        if ($csvFull -and -not $WhatIfPreference) { Write-Host "Find-SourceTrack: review file written to $csvFull" }
        return $final
    }
}
