# Private: name-only parsing and scoring of album directories, used by
# Find-SimilarDirectory. Builds on Get-StringSimilarity (normalised Levenshtein)
# in TrackMatching.ps1. Nothing here touches the file system except
# Resolve-DirectoryInput when a depth is requested.

$script:DirBracketRegex = [regex]::new('\[[^\]]*\]|\([^)]*\)|\{[^}]*\}')
$script:DirYearRegex = [regex]::new('^\s*((?:19|20)\d{2})\s*$')
$script:DirMarkerBracketRegex = [regex]::new('^\s*(?:disc|disk|cd|vol|volume|part|pt|book|no)\.?\s*(?:\d{1,3}|[ivx]{1,5})\s*$', 'IgnoreCase')
$script:DirNoiseWordRegex = [regex]::new('^(?:flac|mp3|aac|ogg|opus|alac|ape|wav|wv|wavpack|m4a|\d{2,3}kbps|\d{3,4}|v[0-2]|web|cd|cdda|cdr|dvd|vinyl|lp|vbr|cbr|(?:16|24|32)-?bit|\d+(?:\.\d+)?khz|lossless|deluxe|remaster(?:ed)?|bonus|track|tracks|expanded|anniversary|reissue|edition|limited|special|digipak|scene|rip|hdcd|sacd|version)$', 'IgnoreCase')
$script:DirLeadingYearRegex = [regex]::new('^((?:19|20)\d{2})(?!\d)(?!\s*[-–]\s*(?:19|20)\d{2}(?!\d))[\s\-–._]*(?=\S)(.+)$')
$script:DirTrailingYearRegex = [regex]::new('^(.*\S)\s+((?:19|20)\d{2})$')
$script:DirFormatWordRegex = [regex]::new('(?<![\p{L}\p{N}])(?:flac|mp3)(?![\p{L}\p{N}])', 'IgnoreCase')
$script:DirYearRangeRegex = [regex]::new('(?<!\d)(?:19|20)\d{2}\s*[-–]\s*(?:\d{2}|(?:19|20)\d{2})(?!\d)')
$script:DirRoman = @{ ii = 2; iii = 3; iv = 4; vi = 6; vii = 7; viii = 8; ix = 9; xi = 11; xii = 12 }
$script:DirStopTokens = @('the', 'a', 'an', 'of', 'and', 'in', 'on', 'to', 'for', 'at', 'by', 'with', 'vol', 'volume', 'part', 'pt', 'disc', 'cd', 'no', 'from', 'is', 'it')

function ConvertTo-NameKey {
    <#
        Matching key for one name part: diacritics removed, lower case, '&' as
        'and', apostrophes dropped, every other non-alphanumeric run becomes one
        space, and a leading 'the' is removed.
    #>
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $d = $Text.Normalize([System.Text.NormalizationForm]::FormD)
    $sb = [System.Text.StringBuilder]::new($d.Length)
    foreach ($ch in $d.ToCharArray()) {
        if ([System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [System.Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$sb.Append($ch)
        }
    }
    $t = $sb.ToString().ToLowerInvariant().Replace('&', ' and ')
    $t = $t -replace '[''\u2019\u2018`]', ''
    $t = ($t -replace '[^\p{L}\p{N}]+', ' ').Trim()
    return ($t -replace '^the(?: |$)', '').Trim()
}

function Get-BracketKind {
    <# Classifies the content of one [..] or (..) group: Year, Marker, Noise or Optional. #>
    param([string]$Content)

    if ($script:DirYearRegex.IsMatch($Content)) { return 'Year' }
    if ($script:DirMarkerBracketRegex.IsMatch($Content)) { return 'Marker' }
    $words = @($Content -split '[\s,._/+&-]+' | Where-Object { $_ })
    if ($words.Count -eq 0) { return 'Noise' }
    $allNoise = $true
    foreach ($w in $words) {
        if (-not $script:DirNoiseWordRegex.IsMatch($w)) { $allNoise = $false; break }
    }
    if ($allNoise) { return 'Noise' }
    # Catalogue / release-group style codes such as LP67.
    if ($Content.Trim() -match '^[A-Za-z]{1,4}\d{1,4}$') { return 'Noise' }
    return 'Optional'
}

function Get-SequelMarker {
    <#
        Sequel / volume / disc markers in an album key (output of ConvertTo-NameKey):
        roman numerals II..XII, 'vol|volume|part|pt|no|book|chapter N', 'disc|cd N',
        and a leading or trailing 1-3 digit number. Returns a sorted string[] such
        as 'n2' or 'd1'. Four-digit numbers are years, not markers.
    #>
    param([string]$Key)

    $found = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrEmpty($Key)) { return @() }
    $t = $Key.Split(' ')
    $used = @{}
    for ($i = 0; $i -lt $t.Count; $i++) {
        $tok = $t[$i]
        if ($tok -in 'vol', 'volume', 'part', 'pt', 'no', 'number', 'book', 'chapter', 'disc', 'disk', 'cd') {
            if ($i + 1 -lt $t.Count) {
                $nx = $t[$i + 1]
                $val = $null
                if ($nx -match '^\d{1,3}$') { $val = [int]$nx }
                elseif ($script:DirRoman.ContainsKey($nx)) { $val = $script:DirRoman[$nx] }
                elseif ($nx -eq 'i') { $val = 1 }
                if ($null -ne $val) {
                    $kind = 'n'
                    if ($tok -in 'disc', 'disk', 'cd') { $kind = 'd' }
                    $found.Add("$kind$val"); $used[$i + 1] = $true
                }
            }
        }
        elseif ($tok -match '^(?:cd|disc|disk)(\d{1,2})$') { $found.Add('d' + [int]$Matches[1]); $used[$i] = $true }
    }
    for ($i = 0; $i -lt $t.Count; $i++) {
        if ($used.ContainsKey($i)) { continue }
        $tok = $t[$i]
        if ($i -gt 0 -and $script:DirRoman.ContainsKey($tok)) { $found.Add('n' + $script:DirRoman[$tok]); $used[$i] = $true }
    }
    if ($t.Count -gt 1) {
        $last = $t.Count - 1
        if (-not $used.ContainsKey($last) -and $t[$last] -match '^\d{1,3}$') { $found.Add('n' + [int]$t[$last]); $used[$last] = $true }
        if (-not $used.ContainsKey(0) -and $t[0] -match '^\d{1,3}$') { $found.Add('n' + [int]$t[0]) }
    }
    return @($found | Sort-Object -Unique)
}

function New-DirectoryInterpretation {
    param([string]$Artist, [string]$Album, [string]$Optional, [string]$MarkerText)

    $baseKey = ConvertTo-NameKey ($Album + ' ' + $MarkerText)
    $forms = [System.Collections.Generic.List[string]]::new()
    $forms.Add($baseKey)
    if ($Optional) {
        $full = ConvertTo-NameKey ($Album + ' ' + $MarkerText + ' ' + $Optional)
        if ($full -ne $baseKey) { $forms.Add($full) }
    }
    [pscustomobject]@{
        Artist    = $Artist
        ArtistKey = ConvertTo-NameKey $Artist
        Album     = $Album
        Forms     = $forms.ToArray()
        Markers   = @(Get-SequelMarker (ConvertTo-NameKey ($script:DirYearRangeRegex.Replace(($Album + ' ' + $MarkerText + ' ' + $Optional), ' '))))
    }
}

function ConvertFrom-DirectoryName {
    <#
        Parses a directory path into artist / album / year using the leaf name and,
        when the leaf carries no 'Artist - ' prefix, the parent folder name as the
        artist. Returns Path, Year, TagCount and Interpretations (1 or 2 candidate
        artist/album readings; the first is the preferred one).
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Path)

    $segs = @($Path.TrimEnd('\', '/') -split '[\\/]')
    $leaf = $segs[$segs.Count - 1]
    $parent = ''
    if ($segs.Count -ge 2) {
        $p = $segs[$segs.Count - 2]
        if ($p -and $p -notmatch ':$') { $parent = ($script:DirBracketRegex.Replace($p, ' ') -replace '\s+', ' ').Trim() }
    }

    $year = $null
    $tagCount = 0
    $markerText = ''
    $optional = [System.Collections.Generic.List[string]]::new()
    foreach ($m in $script:DirBracketRegex.Matches($leaf)) {
        $content = $m.Value.Substring(1, $m.Value.Length - 2)
        switch (Get-BracketKind $content) {
            'Year' { if ($null -eq $year) { $year = [int]$content.Trim() } }
            'Marker' { $markerText = ($markerText + ' ' + $content).Trim() }
            'Noise' { $tagCount++ }
            default { $tagCount++; $optional.Add($content.Trim()) }
        }
    }
    $text = $script:DirBracketRegex.Replace($leaf, ' ')
    $text = $script:DirFormatWordRegex.Replace($text, ' ')
    $text = ($text -replace '\s+', ' ').Trim(' ', '-', '–', '—', '_')

    $leadingYear = $false
    $lm = $script:DirLeadingYearRegex.Match($text)
    if ($lm.Success) {
        $year = [int]$lm.Groups[1].Value
        $text = $lm.Groups[2].Value.Trim()
        $leadingYear = $true
    }
    elseif ($null -eq $year) {
        $tm = $script:DirTrailingYearRegex.Match($text)
        if ($tm.Success) { $year = [int]$tm.Groups[2].Value; $text = $tm.Groups[1].Value.Trim(' ', '-', '–', '—') }
    }

    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($part in [regex]::Split($text, '\s[-–—]\s')) {
        $part = $part.Trim()
        if (-not $part) { continue }
        if ($script:DirYearRegex.IsMatch($part)) { if ($null -eq $year) { $year = [int]$part }; continue }
        $parts.Add($part)
    }
    $optText = $optional -join ' '
    $whole = $parts -join ' - '

    $interps = [System.Collections.Generic.List[object]]::new()
    if ($parts.Count -ge 2) {
        $split = New-DirectoryInterpretation -Artist $parts[0] -Album (($parts | Select-Object -Skip 1) -join ' - ') -Optional $optText -MarkerText $markerText
        if ($parent) {
            $whole1 = New-DirectoryInterpretation -Artist $parent -Album $whole -Optional $optText -MarkerText $markerText
            if ($leadingYear) { $interps.Add($whole1); $interps.Add($split) } else { $interps.Add($split); $interps.Add($whole1) }
        }
        else { $interps.Add($split) }
    }
    else {
        $interps.Add((New-DirectoryInterpretation -Artist $parent -Album $whole -Optional $optText -MarkerText $markerText))
    }

    [pscustomobject]@{
        Path            = $Path
        Year            = $year
        TagCount        = $tagCount
        Interpretations = $interps.ToArray()
    }
}

function Get-KeySimilarity {
    <#
        Similarity in [0,1] between two name keys: the larger of a character-level
        score (Get-StringSimilarity, skipped for clearly unrelated strings to keep
        large runs fast) and a token-set score that ignores word order. With
        -Loose (artists) token containment counts too, so 'bob wills' scores well
        against 'bob wills and his texas playboys'. Results are cached.
    #>
    param([string]$A, [string]$B, [hashtable]$Cache, [switch]$Loose)

    if ($A -ceq $B) { if ($A) { return 1.0 } else { return 0.0 } }
    if (-not $A -or -not $B) { return 0.0 }
    if ([string]::CompareOrdinal($A, $B) -lt 0) { $lo = $A; $hi = $B } else { $lo = $B; $hi = $A }
    $ck = "$([int][bool]$Loose)|$lo|$hi"
    if ($Cache -and $Cache.ContainsKey($ck)) { return $Cache[$ck] }

    $sa = [System.Collections.Generic.HashSet[string]]::new([string[]]$A.Split(' '))
    $sb = [System.Collections.Generic.HashSet[string]]::new([string[]]$B.Split(' '))
    $inter = 0
    foreach ($t in $sb) { if ($sa.Contains($t)) { $inter++ } }
    $dice = 2.0 * $inter / ($sa.Count + $sb.Count)
    $contain = $inter / [double][Math]::Min($sa.Count, $sb.Count)

    $score = $dice
    if ($Loose) { $score = 0.5 * $dice + 0.5 * $contain }
    $ac = $A.Replace(' ', ''); $bc = $B.Replace(' ', '')
    if ($ac -ceq $bc) { $score = 1.0 }
    else {
        $maxLen = [Math]::Max($A.Length, $B.Length)
        $bound = 1.0 - [Math]::Abs($A.Length - $B.Length) / [double]$maxLen
        if ($dice -ge 0.25 -or ($bound -ge 0.85 -and $maxLen -le 24)) {
            $lev = Get-StringSimilarity -A $A -B $B
            if ($lev -gt $score) { $score = $lev }
        }
    }
    if ($Cache) { $Cache[$ck] = $score }
    return $score
}

function Get-DirectoryPairScore {
    <#
        Scores a parsed source against a parsed match (both from
        ConvertFrom-DirectoryName). Score = album similarity x (0.5 + 0.5 x artist
        similarity), plus a year adjustment, capped below the default threshold when
        sequel markers disagree. Optional bracket text is tried with and without.
    #>
    param($Source, $Match, [hashtable]$Cache)

    $best = $null
    foreach ($si in $Source.Interpretations) {
        foreach ($mi in $Match.Interpretations) {
            $artist = $null
            if ($si.ArtistKey -and $mi.ArtistKey) { $artist = Get-KeySimilarity $si.ArtistKey $mi.ArtistKey $Cache -Loose }
            $album = 0.0
            $sIdx = 0; $mIdx = 0
            for ($a = 0; $a -lt $si.Forms.Count; $a++) {
                for ($b = 0; $b -lt $mi.Forms.Count; $b++) {
                    $v = Get-KeySimilarity $si.Forms[$a] $mi.Forms[$b] $Cache
                    if ($v -gt $album) { $album = $v; $sIdx = $a; $mIdx = $b }
                }
            }
            # Optional text that was ignored to reach the score costs 0.01 per side,
            # so an exact name outranks one with unexplained extra words.
            $ignored = 0
            if ($sIdx -eq 0 -and $si.Forms.Count -gt 1) { $ignored++ }
            if ($mIdx -eq 0 -and $mi.Forms.Count -gt 1) { $ignored++ }
            $factor = 0.9
            if ($null -ne $artist) { $factor = 0.5 + 0.5 * $artist }
            $raw = $album * $factor - 0.01 * $ignored
            if ($null -eq $best -or $raw -gt $best.Raw) {
                $best = [pscustomobject]@{ Raw = $raw; Penalty = 0.01 * $ignored; Artist = $artist; Album = $album; Source = $si; Match = $mi }
            }
        }
    }

    $reasons = [System.Collections.Generic.List[string]]::new()
    $yearMatch = 'Unknown'
    $adjust = 0.0
    if ($null -ne $Source.Year -and $null -ne $Match.Year) {
        $diff = [Math]::Abs($Source.Year - $Match.Year)
        if ($diff -eq 0) { $yearMatch = 'Same'; $adjust = 0.05 }
        elseif ($diff -eq 1) { $yearMatch = 'OffByOne'; $adjust = 0.02; $reasons.Add('year off by one') }
        else { $yearMatch = 'Differs'; $adjust = -0.15; $reasons.Add('year differs') }
    }
    elseif ($null -ne $Source.Year -or $null -ne $Match.Year) { $reasons.Add('year missing on one side') }

    # The ignored-text penalty is applied after the year bonus so it still separates
    # candidates that would both reach 1.0.
    $score = [Math]::Min(1.0, [Math]::Max(0.0, $best.Raw + $best.Penalty + $adjust)) - $best.Penalty
    if ($best.Album -lt 0.95) { $reasons.Add('album name differs') }
    if ($null -eq $best.Artist) { $reasons.Add('artist unknown on one side') }
    elseif ($best.Artist -lt 0.9) { $reasons.Add('artist name differs') }

    $sm = @($best.Source.Markers) -join ','
    $mm = @($best.Match.Markers) -join ','
    if ($sm -ne $mm) {
        $reasons.Add('sequel marker differs')
        if ($score -gt 0.55) { $score = 0.55 }
    }
    if ($Source.TagCount -gt 0 -and $Match.TagCount -eq 0) { $reasons.Add('source has extra tags') }
    elseif ($Match.TagCount -gt 0 -and $Source.TagCount -eq 0) { $reasons.Add('match has extra tags') }

    [pscustomobject]@{
        Score       = $score
        ArtistScore = $best.Artist
        AlbumScore  = $best.Album
        YearMatch   = $yearMatch
        Reasons     = $reasons.ToArray()
        SourceInterp = $best.Source
        MatchInterp  = $best.Match
    }
}

function Resolve-DirectoryInput {
    <#
        Turns a mixed list (DirectoryInfo, FileInfo, strings, objects with FullName)
        into distinct directory path strings. Files (PSIsContainer = false) are
        counted in Skipped. Duplicates are removed case-insensitively. With -Depth
        1..3 the existing sub-directories down that many levels are added too.
    #>
    param([object[]]$InputObject, [int]$Depth = 0)

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $paths = [System.Collections.Generic.List[string]]::new()
    $skipped = 0
    $add = {
        param([string]$p)
        $p = $p.Trim().TrimEnd('\', '/')
        if ($p -and $seen.Add($p)) { $paths.Add($p) }
    }
    foreach ($item in $InputObject) {
        if ($null -eq $item) { continue }
        $path = $null
        if ($item -is [string]) { $path = $item }
        else {
            $isContainer = $item.PSObject.Properties['PSIsContainer']
            if ($isContainer -and -not $isContainer.Value) { $skipped++; continue }
            $fn = $item.PSObject.Properties['FullName']
            if ($fn) { $path = [string]$fn.Value } else { $path = [string]$item }
        }
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        & $add $path
        if ($Depth -gt 0 -and (Test-Path -LiteralPath $path -PathType Container)) {
            foreach ($sub in Get-ChildItem -LiteralPath $path -Directory -Recurse -Depth ($Depth - 1) -ErrorAction SilentlyContinue) {
                & $add $sub.FullName
            }
        }
    }
    [pscustomobject]@{ Paths = $paths.ToArray(); Skipped = $skipped }
}
