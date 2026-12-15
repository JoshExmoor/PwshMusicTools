# Private helpers for album/track matching that go further than TrackMatching.ps1:
# accent- and tag-insensitive title keys, a single track-number + title parse, and
# disc-folder numbers. Kept separate because Sync-LyricFiles, Sync-SongTags and
# Sync-SongFiles share TrackMatching.ps1 and must not change.

function ConvertTo-TitleKey {
    <#
        Normalises text for comparison: lower-case, accents removed (FormD, then
        \p{Mn} stripped), bracketed / parenthesised tags dropped (unless
        -KeepTags), and every non letter/digit character removed.
        Returns an object with Spaced (words separated by single spaces) and
        Compact (no spaces) forms.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][Parameter(Mandatory)][string]$Text,
        [switch]$KeepTags
    )

    $t = $Text
    if (-not $KeepTags) {
        $t = $t -replace '\([^)]*\)', ' ' -replace '\[[^\]]*\]', ' '
    }
    $t = $t.Normalize([System.Text.NormalizationForm]::FormD) -replace '\p{Mn}', ''
    $t = $t.ToLowerInvariant()
    $spaced = ($t -replace '[^\p{L}\p{N}]+', ' ').Trim()

    [pscustomobject][ordered]@{
        Spaced  = $spaced
        Compact = ($spaced -replace ' ', '')
    }
}

function Get-TrackInfo {
    <#
        Parses an audio file name into its track number and title.
        Value: [int] track number or $null ('1-01' -> 101, '101' stays 101).
        Title: normalised spaced title with bracket tags removed.
        Key:   compact form of Title (no spaces).
        Tags:  [string[]] contents of any (...) / [...] groups, lower-case.
        A leading number is read by a fast regex; only names without one fall back
        to Get-NameTrackNumber (and then the title is the whole base name). If
        removing tags leaves an empty title, the title is rebuilt with tags kept.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    $base = [System.IO.Path]::GetFileNameWithoutExtension($Name)
    $value = $null
    $rest = $base

    $m = [regex]::Match($base, '^\s*(?:(?<d>\d)[-.](?<t>\d{2})|(?<n>\d{1,3}))(?!\d)[\s._)\]-]*')
    if ($m.Success) {
        $value = if ($m.Groups['d'].Success) {
            [int]$m.Groups['d'].Value * 100 + [int]$m.Groups['t'].Value
        }
        else {
            [int]$m.Groups['n'].Value
        }
        $rest = $base.Substring($m.Length)
    }
    else {
        $value = Get-NameTrackNumber -Name $Name
    }

    $tags = [System.Collections.Generic.List[string]]::new()
    foreach ($tm in [regex]::Matches($rest, '\(([^)]*)\)|\[([^\]]*)\]')) {
        $g = if ($tm.Groups[1].Success) { $tm.Groups[1].Value } else { $tm.Groups[2].Value }
        $g = $g.Trim().ToLowerInvariant()
        if ($g) { $tags.Add($g) }
    }

    # A trailing "feat. X" / "ft. X" outside brackets is not part of the title
    # ("Chuuch feat. J Prince" and "Chuuch (feat. J. Prince)" are the same song).
    $bare = [regex]::Replace($rest, '\s+(?:feat\.?|ft\.?|featuring)\s.*$', '', 'IgnoreCase')
    if ($bare.Trim() -eq '') { $bare = $rest }
    $key = ConvertTo-TitleKey -Text $bare
    if ($key.Compact -eq '') { $key = ConvertTo-TitleKey -Text $bare -KeepTags }

    [pscustomobject][ordered]@{
        Value = $value
        Title = $key.Spaced
        Key   = $key.Compact
        Tags  = [string[]]$tags.ToArray()
    }
}

function Get-DiscFolderNumber {
    <#
        Disc number of a disc sub-folder name: whatever Test-DiscFolderName
        accepts (CD1, Disc 2, Disk_3 ...) plus 'Volume N', 'Vol N' and 'Vol. N'.
        Returns [int] or $null.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    if (Test-DiscFolderName -Name $Name) {
        if ($Name -match '^(?:cd|disc|disk)[ ._-]?(\d+)') { return [int]$Matches[1] }
    }
    if ($Name -match '^(?:volume|vol)\.?[ _-]?(\d+)(?:\D.*)?$') { return [int]$Matches[1] }
    return $null
}
