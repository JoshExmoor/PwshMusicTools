# Private scoring for Find-AlbumMatch. Every tunable constant lives in
# $script:AlbumMatchSettings so calibration touches one place.
$script:AlbumMatchSettings = @{
    # Candidate selection
    TopVoted             = 10      # albums scored per source album, ranked by weighted title votes
    MaxVoteDf            = 400     # titles held by more albums than this do not vote ('intro')
    WeightLogFactor      = 1.0     # title weight = 1 / (1 + factor * ln(document frequency))
    # Fuzzy title rule (candidate album only)
    FuzzyMinExactShare   = 0.5     # fuzzy pass runs only when this share of the smaller side matched exactly
    FuzzySimilarity      = 0.85
    FuzzyPrefixMinLength = 4
    FuzzyWeight          = 0.5
    # Bonuses (sum is capped by BonusCap so they cannot lift a weak pair into High)
    BonusTrackNumber     = 0.05
    BonusYear            = 0.03
    BonusArtist          = 0.05
    BonusAlbumName       = 0.01
    BonusCap             = 0.15
    ArtistBonusMin       = 0.7     # artist similarity needed for the bonus
    ArtistDiffers        = 0.8     # below this: 'artist name differs'
    AlbumNameDiffers     = 0.8     # below this: 'album name differs'
    # Tiers
    HighScore            = 0.85
    HighMinMatched       = 3
    ReviewScore          = 0.55
    ReviewNameSimilarity = 0.9     # same album name and artist at this similarity is at least Review (track lists differ: deluxe, tags)
    ReviewMinMatched     = 2
    MaxNameCandidates    = 10      # same-name albums are scored regardless of votes (skipped when the name is this common)
    CloseScoreGap        = 0.05
}
function Get-ArtistSimilarity {
    <#
        Best similarity between a source artist folder and any destination
        ancestor folder (Genre levels and extra nesting do not matter). Names
        are compared normalised and with spaces removed ('Blink 182' vs
        'Blink-182'); one name starting with the other at a word boundary
        ('Bob Wills' vs 'Bob Wills & His Texas Playboys') counts as 0.9.
        Returns $null when the source artist is blank (album at depth 1).
    #>
    [CmdletBinding()]
    param(
        [string]$Artist,
        [string[]]$Ancestor,
        [Parameter(Mandatory)][hashtable]$Cache
    )
    $a = Get-NormalizedName -Name $Artist
    if ($a -eq '') { return $null }
    $best = 0.0
    foreach ($anc in $Ancestor) {
        $ck = "$a|$anc"
        if (-not $Cache.ContainsKey($ck)) {
            $b = Get-NormalizedName -Name $anc
            $s = 0.0
            if ($b -ne '') {
                $ac = $a -replace ' ', ''
                $bc = $b -replace ' ', ''
                if ($a -eq $b -or $ac -eq $bc) { $s = 1.0 }
                else {
                    if ($b.StartsWith($a + ' ') -or $a.StartsWith($b + ' ')) { $s = 0.9 }
                    $s = [Math]::Max($s, (Get-StringSimilarity -A $a -B $b))
                    $s = [Math]::Max($s, (Get-StringSimilarity -A $ac -B $bc))
                }
            }
            $Cache[$ck] = $s
        }
        if ($Cache[$ck] -gt $best) { $best = $Cache[$ck] }
    }
    return [double]$best
}
function Get-SourceArtistSimilarity {
    # Artist = the folder above the album; also the top folder when the album is nested
    # deeper (Artist\Bootlegs\Album), so 'Bootlegs' is not mistaken for the artist.
    param($Source, $Match, [hashtable]$Cache)
    $artist = Get-ArtistSimilarity -Artist $Source.Artist -Ancestor $Match.AncestorNames -Cache $Cache
    if ($Source.AncestorNames.Count -gt 1) {
        $top = Get-ArtistSimilarity -Artist $Source.AncestorNames[0] -Ancestor $Match.AncestorNames -Cache $Cache
        if ($null -eq $artist -or $top -gt $artist) { $artist = $top }
    }
    return $artist
}
function Get-AlbumNameSimilarity {
    # Album names compared without a leading year ('2007 Alone' vs 'Alone').
    param([string]$A, [string]$B)
    $re = '^(19|20)\d{2}\s*[-._]?\s*'
    return Get-NameSimilarity -A ($A -replace $re, '') -B ($B -replace $re, '')
}
function Get-AlbumPairScore {
    <#
        Scores one source album against one candidate album. Exact title keys
        match first (each candidate track used once, preferring the same
        disc/track number); when most of the smaller side matched, leftover
        titles of the CANDIDATE only may match by prefix (shorter side >= 4
        characters) or Levenshtein similarity, at a reduced weight. Returns
        Base, Bonus, Score (capped at 1), Matched, Fuzzy, SamePosition.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Source,
        [Parameter(Mandatory)]$Match,
        [Parameter(Mandatory)][hashtable]$Context,
        [bool]$NameHint = $false
    )
    $s = $script:AlbumMatchSettings
    $weight = $Context.Index.Weight
    $sk = $Source.Tracks.Key
    $mk = $Match.Tracks.Key
    $nS = $sk.Count
    $nM = $mk.Count
    $mMap = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[int]]]::new([System.StringComparer]::Ordinal)
    for ($j = 0; $j -lt $nM; $j++) {
        if ($mk[$j] -eq '') { continue }
        $l = $null
        if (-not $mMap.TryGetValue($mk[$j], [ref]$l)) {
            $l = [System.Collections.Generic.List[int]]::new()
            $mMap[$mk[$j]] = $l
        }
        $l.Add($j)
    }
    $usedM = [bool[]]::new($nM)
    $pairM = [int[]]::new($nS)
    $totalS = 0.0
    $matchedW = 0.0
    $exact = 0
    $samePos = 0
    for ($i = 0; $i -lt $nS; $i++) {
        $pairM[$i] = -1
        $k = $sk[$i]
        $w = 1.0
        if ($k -ne '' -and -not $weight.TryGetValue($k, [ref]$w)) { $w = 1.0 }
        $totalS += $w
        $cands = $null
        if ($k -ne '' -and $mMap.TryGetValue($k, [ref]$cands)) {
            $pick = -1
            $srcPos = $Source.Tracks.Disc[$i] * 1000 + $Source.Tracks.Track[$i]
            foreach ($j in $cands) {
                if ($usedM[$j]) { continue }
                if ($pick -lt 0) { $pick = $j }
                if (($Match.Tracks.Disc[$j] * 1000 + $Match.Tracks.Track[$j]) -eq $srcPos) { $pick = $j; break }
            }
            if ($pick -ge 0) {
                $usedM[$pick] = $true
                $pairM[$i] = $pick
                $exact++
                $matchedW += $w
                if (($Match.Tracks.Disc[$pick] * 1000 + $Match.Tracks.Track[$pick]) -eq $srcPos) { $samePos++ }
            }
        }
    }
    $totalM = 0.0
    for ($j = 0; $j -lt $nM; $j++) {
        $w = 1.0
        if ($mk[$j] -ne '' -and -not $weight.TryGetValue($mk[$j], [ref]$w)) { $w = 1.0 }
        $totalM += $w
    }
    $fuzzy = 0
    $smaller = [Math]::Min($nS, $nM)
    if ($exact -lt $smaller -and $smaller -gt 0 -and ($NameHint -or ($exact / $smaller) -ge $s.FuzzyMinExactShare)) {
        for ($i = 0; $i -lt $nS; $i++) {
            if ($pairM[$i] -ge 0 -or $sk[$i] -eq '') { continue }
            $a = $sk[$i]
            for ($j = 0; $j -lt $nM; $j++) {
                if ($usedM[$j] -or $mk[$j] -eq '') { continue }
                $b = $mk[$j]
                $short = [Math]::Min($a.Length, $b.Length)
                $long = [Math]::Max($a.Length, $b.Length)
                $hit = $false
                if ($short -ge $s.FuzzyPrefixMinLength -and
                    ($a.StartsWith($b, [System.StringComparison]::Ordinal) -or $b.StartsWith($a, [System.StringComparison]::Ordinal))) {
                    $hit = $true
                }
                elseif (($short / $long) -ge $s.FuzzySimilarity -and
                    (Get-StringSimilarity -A $a -B $b) -ge $s.FuzzySimilarity) {
                    $hit = $true
                }
                if ($hit) {
                    $usedM[$j] = $true
                    $pairM[$i] = $j
                    $fuzzy++
                    $matchedW += $s.FuzzyWeight
                    break
                }
            }
        }
    }
    $denominator = [Math]::Max($totalS, $totalM)
    $base = if ($denominator -gt 0) { $matchedW / $denominator } else { 0.0 }
    $bonus = 0.0
    if ($exact -gt 0) { $bonus += $s.BonusTrackNumber * ($samePos / $exact) }
    if ($null -ne $Source.LeadingYear -and $null -ne $Match.LeadingYear -and
        [Math]::Abs($Source.LeadingYear - $Match.LeadingYear) -le 1) {
        $bonus += $s.BonusYear
    }
    $artist = Get-SourceArtistSimilarity -Source $Source -Match $Match -Cache $Context.ArtistCache
    if ($null -ne $artist -and $artist -ge $s.ArtistBonusMin) { $bonus += $s.BonusArtist * $artist }
    $nameSim = Get-AlbumNameSimilarity -A $Source.Name -B $Match.Name
    $bonus += $s.BonusAlbumName * $nameSim
    $bonus = [Math]::Min($bonus, $s.BonusCap)
    [pscustomobject][ordered]@{
        Raw        = $base + $bonus
        Score      = [Math]::Min(1.0, $base + $bonus)
        Base       = $base
        Matched    = $exact + $fuzzy
        Fuzzy      = $fuzzy
        Artist     = $artist
        NameSim    = $nameSim
    }
}
function Get-AlbumMatchReason {
    <#
        The fixed reasons catalogue, in catalogue order, for one source/match
        pair. 'several candidates ...' and 'match is also the best candidate of
        another source album' are added later by Get-AlbumCandidate and
        Find-AlbumMatch, which see more than one pair.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]$Source,
        [Parameter(Mandatory)]$Match,
        [Parameter(Mandatory)]$Pair
    )
    $s = $script:AlbumMatchSettings
    $r = [System.Collections.Generic.List[string]]::new()
    $sy = $Source.LeadingYear
    $my = $Match.LeadingYear
    if ($null -ne $sy -and $null -eq $my) { $r.Add('leading year on source only') }
    elseif ($null -eq $sy -and $null -ne $my) { $r.Add('leading year on match only') }
    elseif ($null -ne $sy -and $sy -ne $my) { $r.Add("year differs (src $sy, match $my)") }
    if ($Source.Count -ne $Match.Count) { $r.Add("different file counts (src $($Source.Count), match $($Match.Count))") }
    if ($Source.Prefixed -and -not $Match.Prefixed) { $r.Add('disc-prefixed numbering on source only (e.g. 101 vs 01)') }
    elseif ($Match.Prefixed -and -not $Source.Prefixed) { $r.Add('disc-prefixed numbering on match only (e.g. 01 vs 101)') }
    if ($Match.DiscSplit -and -not $Source.DiscSplit) { $r.Add('match is split into disc/Volume subfolders') }
    if ($Source.DiscSplit -and -not $Match.DiscSplit) { $r.Add('source is split into disc/Volume subfolders') }
    if ($Source.DiscSplit -ne $Match.DiscSplit) { $r.Add('sync across disc subfolders is not supported') }
    if ($null -ne $Pair.Artist -and $Pair.Artist -lt $s.ArtistDiffers) { $r.Add('artist name differs') }
    if ($Pair.NameSim -lt $s.AlbumNameDiffers) { $r.Add('album name differs') }
    if ($Pair.Fuzzy -gt 0) { $r.Add("some titles differ ($($Pair.Fuzzy))") }
    if ($Pair.Matched -lt [Math]::Max($Source.Count, $Match.Count)) {
        $how = if ($Pair.Matched -ge $Source.Count) { 'source is a subset' }
        elseif ($Pair.Matched -ge $Match.Count) { 'match is a subset' }
        else { 'partial overlap' }
        $r.Add("only some tracks match ($how)")
    }
    return [string[]]$r.ToArray()
}
function Get-AlbumMatchTier {
    <#
        Confidence tier for one candidate row: High = Score >= HighScore with
        at least min(HighMinMatched, both counts) matched tracks and no close
        competitor; Review = Score >= ReviewScore, a high score with a close
        competitor, or -SameAlbum (same album name and artist, track lists
        differ); Low = anything else above MinScore.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [double]$Score,
        [int]$Matched,
        [int]$SourceCount,
        [int]$MatchCount,
        [bool]$Close,
        [bool]$SameAlbum = $false
    )
    $s = $script:AlbumMatchSettings
    $needed = [Math]::Min($s.HighMinMatched, [Math]::Min($SourceCount, $MatchCount))
    if ($Score -ge $s.HighScore -and $Matched -ge $needed -and -not $Close) { return 'High' }
    if ($Score -ge $s.ReviewScore -or $Score -ge $s.HighScore -or $SameAlbum) { return 'Review' }
    return 'Low'
}
function Get-AlbumCandidate {
    <#
        Candidates for one source album: every destination title key votes for
        the albums that hold it (weighted by how rare the title is, titles in
        more than MaxVoteDf albums do not vote), the top TopVoted albums are
        scored, and up to -Top with Score >= -MinScore are returned best first
        as Album, Score, Matched, Reasons (List[string]), Close.
        Ties are ordered by the uncapped score, then album-name similarity.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Source,
        [Parameter(Mandatory)][object[]]$Albums,
        [Parameter(Mandatory)][hashtable]$Context,
        [int]$Top = 3,
        [double]$MinScore = 0.3
    )
    $s = $script:AlbumMatchSettings
    $titles = $Context.Index.Titles
    $weight = $Context.Index.Weight
    $votes = [System.Collections.Generic.Dictionary[int, double]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($k in $Source.Tracks.Key) {
        if ($k -eq '' -or -not $seen.Add($k)) { continue }
        $list = $null
        if (-not $titles.TryGetValue($k, [ref]$list)) { continue }
        if ($list.Count -gt $s.MaxVoteDf) { continue }
        $w = $weight[$k]
        foreach ($id in $list) {
            $cur = 0.0
            if ($votes.TryGetValue($id, [ref]$cur)) { $votes[$id] = $cur + $w } else { $votes[$id] = $w }
        }
    }
    $voted = @($votes.GetEnumerator() | Sort-Object -Property Value -Descending | Select-Object -First $s.TopVoted)
    # Albums with the same name and artist are scored too even with few shared
    # titles, and may then use the fuzzy title rule on every leftover title.
    $nameIds = [System.Collections.Generic.HashSet[int]]::new()
    $nk = Get-AlbumNameKey -Name $Source.Name
    $nl = $null
    if ($nk.Length -ge 3 -and $Context.Index.Names.TryGetValue($nk, [ref]$nl) -and $nl.Count -le $s.MaxNameCandidates) {
        foreach ($id in $nl) {
            $art = Get-SourceArtistSimilarity -Source $Source -Match $Albums[$id] -Cache $Context.ArtistCache
            if ($null -ne $art -and $art -ge $s.ReviewNameSimilarity) { [void]$nameIds.Add($id) }
        }
    }
    $ids = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($kv in $voted) { [void]$ids.Add($kv.Key) }
    foreach ($id in $nameIds) { [void]$ids.Add($id) }
    if ($ids.Count -eq 0) { return [object[]]@() }
    if ($ids.Count -eq 0) { return [object[]]@() }
    $scored = foreach ($id in $ids) {
        $m = $Albums[$id]
        $pair = Get-AlbumPairScore -Source $Source -Match $m -Context $Context -NameHint $nameIds.Contains($id)
        if ($pair.Score -ge $MinScore) {
            [pscustomobject]@{ Album = $m; Pair = $pair }
        }
    }
    $scored = @($scored | Sort-Object -Property @{ Expression = { $_.Pair.Raw }; Descending = $true },
        @{ Expression = { $_.Pair.NameSim }; Descending = $true })
    if ($scored.Count -eq 0) { return [object[]]@() }
    $bestScore = $scored[0].Pair.Score
    $closeCount = @($scored | Where-Object { $_.Pair.Score -ge $bestScore - $s.CloseScoreGap }).Count
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($c in ($scored | Select-Object -First $Top)) {
        $reasons = [System.Collections.Generic.List[string]]::new()
        $reasons.AddRange([string[]]@(Get-AlbumMatchReason -Source $Source -Match $c.Album -Pair $c.Pair))
        $close = ($closeCount -ge 2 -and $c.Pair.Score -ge $bestScore - $s.CloseScoreGap)
        if ($close) { $reasons.Add('several candidates with close scores') }
        $out.Add([pscustomobject][ordered]@{
                Album   = $c.Album
                Score   = $c.Pair.Score
                Matched = $c.Pair.Matched
                Reasons = $reasons
                Close   = $close
                SameAlbum = ($c.Pair.NameSim -ge $s.ReviewNameSimilarity -and $c.Pair.Matched -ge $s.ReviewMinMatched -and
                    ($null -eq $c.Pair.Artist -or $c.Pair.Artist -ge $s.ReviewNameSimilarity))
            })
    }
    return [object[]]$out.ToArray()
}
