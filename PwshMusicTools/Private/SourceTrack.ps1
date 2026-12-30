# Private helpers for Find-SourceTrack: pairing one track with a track of a
# candidate album, by track number first, with the title as a guard.

$script:SourceTrackSettings = @{
    HighTitleSimilarity = 0.85   # title similarity needed for a High row
    TitleOnlySimilarity = 0.85   # minimum for a match by title alone (track numbers differ)
}

function Get-RawTrackTitle {
    <# The file's base name with a leading track number ('09 - ', '1-09 ', '109.') removed, trimmed. #>
    param([Parameter(Mandatory)][string]$Name)
    $base = [System.IO.Path]::GetFileNameWithoutExtension($Name)
    return ($base -replace '^\s*(?:\d[-.]\d{2}|\d{1,3})(?!\d)[\s._)\]-]*', '').Trim()
}

function Get-TrackTitleSimilarity {
    <#
        Similarity of two track titles: 1.0 only when the raw titles are
        identical; otherwise the better of the raw (case-insensitive) and the
        normalised (Get-TrackInfo's Title: accents, tags, punctuation removed)
        comparison, capped at 0.99. $null when either title is empty, so there is
        nothing to compare.
    #>
    param([string]$RawA, [string]$RawB, [string]$TitleA, [string]$TitleB)
    if ([string]::IsNullOrWhiteSpace($TitleA) -or [string]::IsNullOrWhiteSpace($TitleB)) { return $null }
    if ($RawA -ceq $RawB) { return 1.0 }
    $s = [Math]::Max((Get-StringSimilarity -A $RawA.ToLowerInvariant() -B $RawB.ToLowerInvariant()),
                     (Get-StringSimilarity -A $TitleA -B $TitleB))
    return [Math]::Min($s, 0.99)
}

function Find-TrackInAlbum {
    <#
        Pairs one track with a track of -Album (an album from New-AlbumTable).
        1. Same disc and track number, with title similarity >= -MinTitleSimilarity
           (or no title to compare): How = 'track number'.
        2. Otherwise the most similar title in the album, if it reaches
           TitleOnlySimilarity: How = 'title'.
        Returns Index (-1 when nothing matched), How, TitleSimilarity and Note
        (why a same-number track was rejected, or $null).
    #>
    param(
        [Parameter(Mandatory)][int]$Disc,
        [Parameter(Mandatory)][int]$Track,
        [AllowEmptyString()][string]$Title,
        [AllowEmptyString()][string]$RawTitle,
        [Parameter(Mandatory)]$Album,
        [double]$MinTitleSimilarity = 0.6
    )
    $t = $Album.Tracks
    $note = $null
    if ($Track -gt 0) {
        $best = -1; $bestSim = -1.0; $noTitle = $false
        for ($j = 0; $j -lt $t.Track.Count; $j++) {
            if ($t.Disc[$j] -ne $Disc -or $t.Track[$j] -ne $Track) { continue }
            $sim = Get-TrackTitleSimilarity -RawA $RawTitle -RawB (Get-RawTrackTitle -Name $t.File[$j]) -TitleA $Title -TitleB $t.Title[$j]
            if ($null -eq $sim) { if ($best -lt 0) { $best = $j; $noTitle = $true }; continue }
            if ($sim -gt $bestSim) { $best = $j; $bestSim = $sim; $noTitle = $false }
        }
        if ($best -ge 0) {
            if ($noTitle) {
                return [pscustomobject]@{ Index = $best; How = 'track number'; TitleSimilarity = $null; Note = 'no title to compare' }
            }
            if ($bestSim -ge $MinTitleSimilarity) {
                return [pscustomobject]@{ Index = $best; How = 'track number'; TitleSimilarity = $bestSim; Note = $null }
            }
            $note = "track {0} there is '{1}' (title similarity {2:0.00})" -f $Track, [System.IO.Path]::GetFileName($t.File[$best]), $bestSim
        }
    }
    $best = -1; $bestSim = -1.0
    for ($j = 0; $j -lt $t.Track.Count; $j++) {
        $sim = Get-TrackTitleSimilarity -RawA $RawTitle -RawB (Get-RawTrackTitle -Name $t.File[$j]) -TitleA $Title -TitleB $t.Title[$j]
        if ($null -ne $sim -and $sim -gt $bestSim) { $best = $j; $bestSim = $sim }
    }
    $need = [Math]::Max($MinTitleSimilarity, $script:SourceTrackSettings.TitleOnlySimilarity)
    if ($best -ge 0 -and $bestSim -ge $need) {
        return [pscustomobject]@{ Index = $best; How = 'title'; TitleSimilarity = $bestSim; Note = $note }
    }
    return [pscustomobject]@{ Index = -1; How = $null; TitleSimilarity = $null; Note = $note }
}
