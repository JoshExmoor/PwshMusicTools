function Find-AlbumMatch {
    <#
    .SYNOPSIS
        Stage 1 of the album reconcile workflow: proposes, for every album folder
        in a source, the destination folders that probably are the same album.

    .DESCRIPTION
        Matching is done on the track titles, not on folder names, so albums with
        similar names but different content ('Alone The Home Recordings' and
        'Alone II The Home Recordings') are not confused.

        The three-stage flow:
          1. Find-AlbumMatch writes a candidates CSV: per source album the best
             destination albums, a score, a confidence tier (High, Review, Low,
             None), and the reasons the match may be incomplete. RenameDirectory
             and SyncSongs are written as FALSE on every row.
          2. You review the CSV, and set RenameDirectory and/or SyncSongs to TRUE
             on the rows you confirm. Keep one row per source album. Excel opens
             the file correctly: it is UTF-8 with a byte order mark.
          3. A later command reads the edited CSV and carries out the actions.

        An album is the folder that directly holds audio files. A folder named
        CD1, Disc 2, Volume 3 ... belongs to its parent album, and a flat folder
        numbered 101, 102 ... 201 ... is read as disc 1 track 1, 2 ... disc 2
        track 1 ... Genre levels and deeper nesting in the destination do not
        matter: the artist is looked for in any folder above the match. Syncing
        across a disc-subfolder layout is not supported and is flagged in
        Reasons.

        Source and destination can be live folders, or file listings (CSV with
        the columns Name, FullName, Directory, Length, as written by
        Get-ChildItem -Recurse | Select-Object Name, FullName, Directory, Length
        | Export-Csv), so drives that are offline can still be matched. A
        listing starts with the children of the folder it describes; that folder
        is the root.

        Columns written and returned: SourceRoot, SourceDirectory, PossibleMatch
        (full paths), Score (0-1), Confidence, Reasons (semicolon-separated),
        SourceTrackCount, MatchTrackCount, MatchedTracks, RenameDirectory,
        SyncSongs, Rank. A source with no candidate gets one row with a blank
        PossibleMatch and Confidence None. Albums whose titles all differ
        slightly cannot be found, because candidates come from exact titles.

    .PARAMETER SourceDirectory
        Live mode. Folder(s) to match from. One root per value.

    .PARAMETER DestinationDirectory
        Live mode. Folder(s) to search for matches.

    .PARAMETER SourceListing
        Listing mode. CSV listing(s) of the source. Each file's folder is its
        own SourceRoot.

    .PARAMETER DestinationListing
        Listing mode. CSV listing(s) of the destination.

    .PARAMETER OutputCsv
        Path of the candidates CSV. Its folder must exist; it is checked before
        any work starts. With -WhatIf the rows are computed and returned but
        nothing is written.

    .PARAMETER Top
        Candidates kept per source album (1-20). Default 3.

    .PARAMETER MinScore
        Candidates scoring below this (0-1) are dropped. Default 0.3.

    .EXAMPLE
        Find-AlbumMatch -SourceDirectory H:\IncomingLossless -DestinationDirectory E:\MP3 -OutputCsv .\candidates.csv

        Matches the live folders and writes candidates.csv for review.

    .EXAMPLE
        Find-AlbumMatch -SourceListing .\ReconcileFiles\IncomingLossless.csv, .\ReconcileFiles\Lossless2.csv -DestinationListing .\ReconcileFiles\MP3.csv -OutputCsv .\candidates.csv -Top 5

        Matches two source listings against the MP3 listing without touching
        the drives.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Low', DefaultParameterSetName = 'Live')]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Live')][string[]]$SourceDirectory,
        [Parameter(Mandatory, ParameterSetName = 'Live')][string[]]$DestinationDirectory,
        [Parameter(Mandatory, ParameterSetName = 'Listing')][string[]]$SourceListing,
        [Parameter(Mandatory, ParameterSetName = 'Listing')][string[]]$DestinationListing,
        [Parameter(Mandatory)][string]$OutputCsv,
        [ValidateRange(1, 20)][int]$Top = 3,
        [ValidateRange(0, 1)][double]$MinScore = 0.3
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $csvFull = Get-WritableReportPath -Value $OutputCsv -Name 'OutputCsv'

    $readSource = { param($p) if ($PSCmdlet.ParameterSetName -eq 'Live') { Get-LiveListing -Path $p } else { Read-MusicListing -Path $p } }
    $sourcePaths = if ($PSCmdlet.ParameterSetName -eq 'Live') { $SourceDirectory } else { $SourceListing }
    $destPaths = if ($PSCmdlet.ParameterSetName -eq 'Live') { $DestinationDirectory } else { $DestinationListing }

    $destAlbums = [System.Collections.Generic.List[object]]::new()
    foreach ($p in $destPaths) {
        Write-Progress -Activity 'Find-AlbumMatch' -Status "Reading destination $p"
        $listing = & $readSource $p
        $destAlbums.AddRange([object[]](New-AlbumTable -Files $listing -Root $listing.Root))
    }
    $sourceAlbums = [System.Collections.Generic.List[object]]::new()
    foreach ($p in $sourcePaths) {
        Write-Progress -Activity 'Find-AlbumMatch' -Status "Reading source $p"
        $listing = & $readSource $p
        $sourceAlbums.AddRange([object[]](New-AlbumTable -Files $listing -Root $listing.Root))
    }
    Write-Progress -Activity 'Find-AlbumMatch' -Status 'Indexing destination titles'
    $albums = [object[]]$destAlbums.ToArray()
    $context = @{ Index = (Build-TitleIndex -Albums $albums); ArtistCache = @{} }

    $groups = [System.Collections.Generic.List[object]]::new()
    $tierOrder = @{ High = 0; Review = 1; Low = 2; None = 3 }
    $bestOwners = @{}
    $done = 0
    foreach ($src in $sourceAlbums) {
        if ($done % 25 -eq 0) {
            Write-Progress -Activity 'Find-AlbumMatch' -Status "Matching albums ($done of $($sourceAlbums.Count))" `
                -PercentComplete ([int](100 * $done / [Math]::Max(1, $sourceAlbums.Count)))
        }
        $done++
        $cands = @(Get-AlbumCandidate -Source $src -Albums $albums -Context $context -Top $Top -MinScore $MinScore)
        $rows = [System.Collections.Generic.List[object]]::new()
        if ($cands.Count -eq 0) {
            $rows.Add([pscustomobject][ordered]@{
                    SourceRoot = $src.Root; SourceDirectory = $src.Path; PossibleMatch = ''
                    Score = [double]0; Confidence = 'None'; Reasons = 'no candidate above minimum score'
                    SourceTrackCount = $src.Count; MatchTrackCount = 0; MatchedTracks = 0
                    RenameDirectory = 'FALSE'; SyncSongs = 'FALSE'; Rank = 1
                })
        }
        else {
            $rank = 0
            foreach ($c in $cands) {
                $rank++
                $tier = Get-AlbumMatchTier -Score $c.Score -Matched $c.Matched -SourceCount $src.Count `
                    -MatchCount $c.Album.Count -Close $c.Close -SameAlbum $c.SameAlbum
                $rows.Add([pscustomobject][ordered]@{
                        SourceRoot = $src.Root; SourceDirectory = $src.Path; PossibleMatch = $c.Album.Path
                        Score = [Math]::Round($c.Score, 3); Confidence = $tier; Reasons = ''
                        SourceTrackCount = $src.Count; MatchTrackCount = $c.Album.Count; MatchedTracks = $c.Matched
                        RenameDirectory = 'FALSE'; SyncSongs = 'FALSE'; Rank = $rank
                        _Reasons = $c.Reasons
                    })
            }
            $first = $rows[0].PossibleMatch
            if (-not $bestOwners.ContainsKey($first)) { $bestOwners[$first] = 0 }
            $bestOwners[$first]++
        }
        $groups.Add([pscustomobject]@{
                Tier = $tierOrder[$rows[0].Confidence]; Best = $rows[0].Score
                Dir = $src.Path; Rows = $rows
            })
    }
    Write-Progress -Activity 'Find-AlbumMatch' -Completed

    $sorted = @($groups | Sort-Object -Property @{ Expression = 'Tier' }, @{ Expression = 'Best'; Descending = $true }, @{ Expression = 'Dir' })
    $result = [System.Collections.Generic.List[object]]::new()
    $counts = @{ High = 0; Review = 0; Low = 0; None = 0 }
    foreach ($g in $sorted) {
        foreach ($row in $g.Rows) {
            if ($row.PSObject.Properties['_Reasons']) {
                $reasons = [System.Collections.Generic.List[string]]$row._Reasons
                if ($row.Rank -eq 1 -and $bestOwners[$row.PossibleMatch] -gt 1) {
                    $reasons.Add('match is also the best candidate of another source album')
                }
                $row.Reasons = $reasons -join '; '
                $row.PSObject.Properties.Remove('_Reasons')
            }
            $counts[$row.Confidence]++
            $result.Add($row)
        }
    }
    $final = [object[]]$result.ToArray()
    if (Confirm-ShouldProcess -Cmdlet $PSCmdlet -Target $csvFull -Action 'Write album match candidates') {
        # -NoTypeInformation is required on 5.1 and obsolete (warns) on 7+.
        $lines = if ($PSVersionTable.PSVersion.Major -ge 6) { $final | ConvertTo-Csv } else { $final | ConvertTo-Csv -NoTypeInformation }
        $text = ($lines -join "`r`n") + "`r`n"
        [System.IO.File]::WriteAllText($csvFull, $text, [System.Text.UTF8Encoding]::new($true))
    }
    Write-Host ("Find-AlbumMatch: {0} source albums, {1} rows (High {2}, Review {3}, Low {4}, None {5}) -> {6}" -f `
            $sourceAlbums.Count, $final.Count, $counts.High, $counts.Review, $counts.Low, $counts.None, $csvFull)
    return $final
}
