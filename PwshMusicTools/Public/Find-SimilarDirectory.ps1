<#
.SYNOPSIS
    Suggests which directories in one list are the same album as directories in
    another list, by NAME only.

.DESCRIPTION
    Takes two lists of directories (typically from Get-ChildItem) and, for each
    directory in -FirstDir, suggests the best-named directories in -SecondDir. It
    is meant for folders that are named differently but probably hold the same
    album, for example:

        Artist - Album (some other stuff) [2026] [FLAC]
        Artist\2026 Album

    Each directory is parsed into artist, album and year. The artist is the
    'Artist - ' prefix of the folder name, or the PARENT folder name when the
    folder name has no such prefix (as in Artist\2026 Album). Format and quality
    tags ([FLAC], [320], [24bit 96kHz], [LP67]), edition tags (Deluxe, Remastered,
    Bonus Track, Reissue ...) and a year in [] or () are stripped. Any other text
    in brackets is optional: the name is scored with and without it and the better
    score wins, because it is sometimes part of the real title. Case, accents,
    '&' versus 'and', a leading 'The' and punctuation are ignored, and word order
    is tolerated.

    The score (0 to 1) is album similarity x (0.5 + 0.5 x artist similarity), plus
    a bonus when the years agree (+0.05 same, +0.02 off by one) or a penalty when
    they differ (-0.15).

    Sequel markers (II, III, Vol. 2, Part 2, Disc 2, a trailing or leading number)
    are treated as discriminators: when the two names carry different markers, or
    only one of them has one, the score is capped at 0.55 (below the default
    -Threshold) and the Reasons say so. 'Alone', 'Alone II' and 'Alone III' are
    therefore never paired with each other by default.

    A name is a weaker signal than the audio itself. Use Find-AlbumMatch (compares
    track content) to confirm suggestions; Find-MatchingDirectories matches
    identical or near-identical RELATIVE PATHS under two roots; Invoke-MusicIngest
    places incoming folders into a library. This command only reads names: it does
    not check that the directories exist, and writes nothing.

    To keep large lists fast, only directories that share at least one
    distinctive word (artist or album) are compared, at most 60 per source.

.PARAMETER FirstDir
    The source directories (what you want to find matches for). DirectoryInfo
    objects from Get-ChildItem, strings (treated as directory paths) or objects
    with a FullName property. Files are ignored (one verbose message). Duplicate
    paths are removed, so several lists can be added together. Accepts pipeline
    input.

.PARAMETER SecondDir
    The candidate directories to search, in the same formats as -FirstDir.

.PARAMETER Threshold
    Minimum score (0 to 1) for a suggestion. Default 0.6.

.PARAMETER Top
    Maximum suggestions returned per source directory. Default 3.

.PARAMETER IncludeUnmatched
    Also return a row (Rank 0, empty MatchPath, Score 0) for each source
    directory with no suggestion at or above -Threshold.

.PARAMETER FirstDepth
    0 to 3, default 0. Also consider the existing sub-directories of each
    -FirstDir directory down this many levels, with their full paths. Use it when
    you pass artist folders and the albums are one level down (-FirstDepth 1).
    The passed directories themselves stay in the list.

.PARAMETER SecondDepth
    The same as -FirstDepth, for -SecondDir.

.OUTPUTS
    An array of PSCustomObjects sorted by SourcePath, then Rank:
      SourcePath, MatchPath, Score (0-1, 3 places), Rank (1 = best),
      SourceArtist, SourceAlbum, SourceYear, MatchArtist, MatchAlbum, MatchYear,
      ArtistScore, AlbumScore, YearMatch (Same, OffByOne, Differs, Unknown),
      Reasons (semicolon-separated), Ambiguous (the two best candidates for the
      source are within 0.05 of each other).

.EXAMPLE
    $Dir1 = Get-ChildItem C:\Incoming -Directory
    $Dir2 = Get-ChildItem D:\Library\Rock -Directory
    Find-SimilarDirectory -FirstDir $Dir1 -SecondDir $Dir2

    'Artist - Album (Deluxe) [2026] [FLAC]' is suggested for 'Artist\2026 Album'
    style folders when both lists hold such names.

.EXAMPLE
    $Dir1  = Get-ChildItem C:\Incoming -Directory
    $Dir1 += Get-ChildItem E:\MoreIncoming -Directory
    Find-SimilarDirectory $Dir1 (Get-ChildItem D:\Library -Directory) -Top 1 -Threshold 0.7

    Lists are simply added together; duplicates are dropped.

.EXAMPLE
    # D:\Library\<Artist>\<Year Album>: pass the artist folders and look one level down.
    Find-SimilarDirectory -FirstDir (Get-ChildItem C:\Incoming -Directory) `
        -SecondDir (Get-ChildItem D:\Library -Directory) -SecondDepth 1

.EXAMPLE
    Get-ChildItem C:\Incoming -Directory |
        Find-SimilarDirectory -SecondDir (Get-ChildItem D:\Library -Directory) -IncludeUnmatched |
        Export-Csv .\similar.csv -NoTypeInformation
#>
function Find-SimilarDirectory {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline)]
        [AllowNull()][AllowEmptyCollection()]
        [object[]]$FirstDir,

        [Parameter(Mandatory, Position = 1)]
        [AllowNull()][AllowEmptyCollection()]
        [object[]]$SecondDir,

        [ValidateRange(0.0, 1.0)]
        [double]$Threshold = 0.6,

        [ValidateRange(1, 100)]
        [int]$Top = 3,

        [switch]$IncludeUnmatched,

        [ValidateRange(0, 3)]
        [int]$FirstDepth = 0,

        [ValidateRange(0, 3)]
        [int]$SecondDepth = 0
    )

    begin {
        $collected = [System.Collections.Generic.List[object]]::new()
    }
    process {
        foreach ($item in $FirstDir) { $collected.Add($item) }
    }
    end {
        $maxCandidates = 60
        try {
            $src = Resolve-DirectoryInput -InputObject $collected.ToArray() -Depth $FirstDepth
            $dst = Resolve-DirectoryInput -InputObject $SecondDir -Depth $SecondDepth
            if ($src.Skipped + $dst.Skipped -gt 0) {
                Write-Verbose ('Find-SimilarDirectory: ignored {0} file(s) in the input lists.' -f ($src.Skipped + $dst.Skipped))
            }
            Write-Verbose ('Find-SimilarDirectory: {0:N0} source and {1:N0} candidate directories.' -f $src.Paths.Count, $dst.Paths.Count)

            # Parse every candidate once and build an inverted index of its words.
            # Album words and artist words are indexed separately; album words count
            # double when picking candidates because they discriminate better.
            $cands = [System.Collections.Generic.List[object]]::new()
            $postings = @{}
            $stop = [System.Collections.Generic.HashSet[string]]::new([string[]]$script:DirStopTokens)
            $getTokens = {
                param($parsed)
                $art = [System.Collections.Generic.HashSet[string]]::new()
                $alb = [System.Collections.Generic.HashSet[string]]::new()
                foreach ($i in $parsed.Interpretations) {
                    $ak = $i.ArtistKey
                    if ($ak) {
                        foreach ($t in $ak.Split(' ')) { if ($t.Length -gt 1 -and -not $stop.Contains($t)) { [void]$art.Add($t) } }
                        if ($ak.Contains(' ') -and $ak.Length -le 20) { [void]$art.Add($ak.Replace(' ', '')) }
                    }
                    if ($i.Forms[0]) {
                        foreach ($t in $i.Forms[0].Split(' ')) { if ($t.Length -gt 1 -and -not $stop.Contains($t)) { [void]$alb.Add($t) } }
                    }
                }
                [pscustomobject]@{ Artist = $art; Album = $alb }
            }
            foreach ($p in $dst.Paths) {
                $parsed = ConvertFrom-DirectoryName -Path $p
                $idx = $cands.Count
                $cands.Add($parsed)
                $tok = & $getTokens $parsed
                foreach ($t in $tok.Album) {
                    $k = 'b|' + $t
                    if (-not $postings.ContainsKey($k)) { $postings[$k] = [System.Collections.Generic.List[int]]::new() }
                    $postings[$k].Add($idx)
                }
                foreach ($t in $tok.Artist) {
                    $k = 'a|' + $t
                    if (-not $postings.ContainsKey($k)) { $postings[$k] = [System.Collections.Generic.List[int]]::new() }
                    $postings[$k].Add($idx)
                }
            }
            $commonLimit = [Math]::Max(30, [int]($cands.Count * 0.015))
            $cache = @{}
            $rows = [System.Collections.Generic.List[object]]::new()
            $total = $src.Paths.Count
            $n = 0

            foreach ($sp in $src.Paths) {
                $n++
                if ($n -eq 1 -or $n -eq $total -or $n % 25 -eq 0) {
                    Write-Progress -Activity 'Find-SimilarDirectory' -Status $sp -CurrentOperation ('{0:N0} of {1:N0}' -f $n, $total) -PercentComplete ([int](100 * $n / [Math]::Max(1, $total)))
                }
                $source = ConvertFrom-DirectoryName -Path $sp

                # Candidate selection: shared distinctive words, weighted by rarity.
                $tok = & $getTokens $source
                $keys = [System.Collections.Generic.List[string]]::new()
                $mult = [System.Collections.Generic.List[double]]::new()
                $anyRare = $false
                foreach ($t in $tok.Album) { $k = 'b|' + $t; if ($postings.ContainsKey($k)) { $keys.Add($k); $mult.Add(2.0); if ($postings[$k].Count -le $commonLimit) { $anyRare = $true } } }
                foreach ($t in $tok.Artist) { $k = 'a|' + $t; if ($postings.ContainsKey($k)) { $keys.Add($k); $mult.Add(1.0); if ($postings[$k].Count -le $commonLimit) { $anyRare = $true } } }
                $weights = @{}
                for ($ki = 0; $ki -lt $keys.Count; $ki++) {
                    $list = $postings[$keys[$ki]]
                    if ($anyRare -and $list.Count -gt $commonLimit) { continue }
                    $w = $mult[$ki] * ([Math]::Log($cands.Count / [double]$list.Count) + 1.0)
                    foreach ($ci in $list) { $weights[$ci] += $w }
                }
                $ids = [int[]]@($weights.Keys)
                if ($ids.Count -gt $maxCandidates) {
                    $vals = [double[]]::new($ids.Count)
                    for ($vi = 0; $vi -lt $ids.Count; $vi++) { $vals[$vi] = $weights[$ids[$vi]] }
                    [Array]::Sort($vals, $ids)
                    $ids = $ids[($ids.Count - $maxCandidates)..($ids.Count - 1)]
                }
                $scored = [System.Collections.Generic.List[object]]::new()
                foreach ($ci in $ids) {
                    $m = $cands[$ci]
                    $r = Get-DirectoryPairScore -Source $source -Match $m -Cache $cache
                    if ($r.Score -ge $Threshold) { $scored.Add([pscustomobject]@{ Match = $m; Result = $r }) }
                }
                $ordered = @($scored | Sort-Object @{ Expression = { $_.Result.Score }; Descending = $true }, @{ Expression = { $_.Match.Path } })
                $ambiguous = $ordered.Count -ge 2 -and ($ordered[0].Result.Score - $ordered[1].Result.Score) -le 0.05

                $first = $source.Interpretations[0]
                if ($ordered.Count -eq 0) {
                    if ($IncludeUnmatched) {
                        $rows.Add([pscustomobject][ordered]@{
                                SourcePath = $sp; MatchPath = ''; Score = 0.0; Rank = 0
                                SourceArtist = $first.Artist; SourceAlbum = $first.Album; SourceYear = $source.Year
                                MatchArtist = $null; MatchAlbum = $null; MatchYear = $null
                                ArtistScore = $null; AlbumScore = $null; YearMatch = 'Unknown'
                                Reasons = 'no candidate above threshold'; Ambiguous = $false
                            })
                    }
                    continue
                }
                $rank = 0
                foreach ($o in ($ordered | Select-Object -First $Top)) {
                    $rank++
                    $r = $o.Result
                    $mi = $r.MatchInterp
                    $si = $r.SourceInterp
                    $rows.Add([pscustomobject][ordered]@{
                            SourcePath   = $sp
                            MatchPath    = $o.Match.Path
                            Score        = [Math]::Round($r.Score, 3)
                            Rank         = $rank
                            SourceArtist = $si.Artist
                            SourceAlbum  = $si.Album
                            SourceYear   = $source.Year
                            MatchArtist  = $mi.Artist
                            MatchAlbum   = $mi.Album
                            MatchYear    = $o.Match.Year
                            ArtistScore  = if ($null -ne $r.ArtistScore) { [Math]::Round($r.ArtistScore, 3) } else { $null }
                            AlbumScore   = [Math]::Round($r.AlbumScore, 3)
                            YearMatch    = $r.YearMatch
                            Reasons      = ($r.Reasons -join '; ')
                            Ambiguous    = $ambiguous
                        })
                }
            }

            Write-Verbose ('Find-SimilarDirectory: {0:N0} row(s) for {1:N0} source directories.' -f $rows.Count, $total)
            $sorted = @($rows | Sort-Object SourcePath, Rank)
            return [object[]]$sorted
        }
        finally {
            Write-Progress -Activity 'Find-SimilarDirectory' -Completed
        }
    }
}
