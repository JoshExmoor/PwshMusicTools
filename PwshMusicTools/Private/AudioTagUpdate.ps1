# Private helpers for Update-AudioTag: year clean-up (and rating removal via
# Private/AudioRating.ps1), built on TagLibSharp (Import-TagLibSharp must have
# run first, except for the pure ConvertTo-TagYear).

# The rules below match update_audio_tag.py's clean_year exactly; change both together.

# A date somewhere in a string. Which part is the year depends on the form.
$script:TagDatePattern = @"
(?<!\d)(?:
      (?<y1>\d{4})-(?<m1>\d{1,2})-(?<d1>\d{1,2})(?:T\d{2}(?::\d{2}){0,2}|\ \d{2}:\d{2}(?::\d{2})?)?
    | (?<y2>\d{4})[/.](?<m2>\d{1,2})[/.](?<d2>\d{1,2})
    | (?<a3>\d{1,2})[-/.](?<b3>\d{1,2})[-/.](?<y3>\d{4})
    | (?<y4>\d{4})(?<m4>\d{2})(?<d4>\d{2})
    | (?<m5>\d{1,2})[-/.](?<y5>\d{4})
    | (?<y6>\d{4})-(?<m6>\d{1,2})
)(?!\d)
"@
$script:TagDateRegex     = [regex]::new($script:TagDatePattern, 'IgnorePatternWhitespace')
$script:TagDateFullRegex = [regex]::new('\A(?:' + $script:TagDatePattern + ')\z', 'IgnorePatternWhitespace')
# Between entries; ignored inside a valid date, so '1991-05-12' stays one entry.
$script:TagYearSeparator = [regex]::new('[/\\;,\-]+')
$script:FourDigitRegex   = [regex]::new('(?<!\d)\d{4}(?!\d)')

function Test-TagYearValid {
    param([int] $Year)
    return $Year -ge 1000 -and $Year -le ((Get-Date).Year + 1)
}

function Get-TagDateYear {
    <# The year of a date match, or $null when it is not a real date. #>
    param([Parameter(Mandatory)][System.Text.RegularExpressions.Match] $Match)
    $g = $Match.Groups
    if ($g['y3'].Success) {   # day and month in either order
        $a = [int]$g['a3'].Value; $b = [int]$g['b3'].Value; $y = [int]$g['y3'].Value
        $ok = $a -ge 1 -and $a -le 31 -and $b -ge 1 -and $b -le 31 -and [math]::Min($a, $b) -le 12
    }
    else {
        $n = foreach ($i in 1, 2, 4, 5, 6) { if ($g["y$i"].Success) { $i; break } }
        $y = [int]$g["y$n"].Value; $month = [int]$g["m$n"].Value
        $day = if ($g["d$n"].Success) { [int]$g["d$n"].Value } else { 1 }
        $ok = $month -ge 1 -and $month -le 12 -and $day -ge 1 -and $day -le 31
    }
    if ($ok -and (Test-TagYearValid $y)) { return $y }
    return $null
}

function Split-TagYearEntry {
    <# Entries of one tag value, split at / \ ; , - outside of any date, trimmed. #>
    [OutputType([object[]])]
    param([AllowEmptyString()][string] $Value)
    $spans = @(foreach ($m in $script:TagDateRegex.Matches($Value)) {
        if ($null -ne (Get-TagDateYear $m)) { [PSCustomObject]@{ Start = $m.Index; End = $m.Index + $m.Length } }
    })
    $entries = [System.Collections.Generic.List[string]]::new()
    $start = 0
    foreach ($s in $script:TagYearSeparator.Matches($Value)) {
        $inDate = $false
        foreach ($sp in $spans) { if ($s.Index -ge $sp.Start -and $s.Index -lt $sp.End) { $inDate = $true; break } }
        if ($inDate) { continue }
        $entries.Add($Value.Substring($start, $s.Index - $start))
        $start = $s.Index + $s.Length
    }
    $entries.Add($Value.Substring($start))
    return [object[]]@($entries | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Get-TagEntryYear {
    <# The year an entry stands for: a plain year, a date's year, or the oldest
       valid four-digit year inside other text. $null when it has no valid year. #>
    param([string] $Entry)
    $m = $script:TagDateFullRegex.Match($Entry)
    if ($m.Success) {
        $y = Get-TagDateYear $m
        if ($null -ne $y) { return $y }
    }
    $years = @($script:FourDigitRegex.Matches($Entry) | ForEach-Object { [int]$_.Value } | Where-Object { Test-TagYearValid $_ })
    if ($years.Count) { return ($years | Measure-Object -Minimum).Minimum }
    return $null
}

function ConvertTo-TagYear {
    <#
        Decides how a year/date tag's values should be rewritten. Pure (no
        TagLib), so it is unit-tested directly. Valid years run from 1000 to
        next year.

        -StripDates: every valid date is replaced by its year ('1991-05-12',
        '19910512', '01-1991', '12.05.1991' ... -> '1991'); nothing else changes.

        -FixYears (after -StripDates when both are given): the values are split
        into entries at / \ ; , - (not inside a valid date), each is trimmed,
        and the oldest entry is kept exactly as written ('1991/1991',
        '1979; 2006', ' 1991 ', '0000/1991'). Dates count as entries and are
        never rewritten. With no valid year at all ('0000', '91') the tag is
        removed. A tag with only blank values is left alone.

        Returns { Changed; Values } where Values is the new [string[]], or
        $null to remove the tag.
    #>
    param(
        [AllowNull()][AllowEmptyCollection()][string[]] $Value,
        [switch] $FixYears,
        [switch] $StripDates
    )

    $old = [string[]]@($Value | ForEach-Object { [string]$_ })
    $new = $old
    if ($StripDates) {
        $evaluator = [System.Text.RegularExpressions.MatchEvaluator] {
            param($m)
            $y = Get-TagDateYear $m
            if ($null -ne $y) { [string]$y } else { $m.Value }
        }
        $new = [string[]]@(foreach ($v in $new) { $script:TagDateRegex.Replace($v, $evaluator) })
    }
    if ($FixYears) {
        $entries = @(foreach ($v in $new) { Split-TagYearEntry $v })
        if ($entries.Count -eq 0) { return [PSCustomObject]@{ Changed = $false; Values = $old } }
        $dated = @(for ($i = 0; $i -lt $entries.Count; $i++) {
            $y = Get-TagEntryYear $entries[$i]
            if ($null -ne $y) { [PSCustomObject]@{ Year = $y; Index = $i; Entry = $entries[$i] } }
        })
        if ($dated.Count -eq 0) { return [PSCustomObject]@{ Changed = $true; Values = $null } }
        # Oldest; on a tie the first one; kept as written.
        $new = [string[]]@(($dated | Sort-Object Year, Index | Select-Object -First 1).Entry)
    }

    $same = $new.Count -eq $old.Count
    for ($i = 0; $same -and $i -lt $new.Count; $i++) { if ($new[$i] -cne $old[$i]) { $same = $false } }
    if ($same) { return [PSCustomObject]@{ Changed = $false; Values = $old } }
    return [PSCustomObject]@{ Changed = $true; Values = $new }
}
function Invoke-AudioYearEdit {
    <#
        Finds year/date tags in an open TagLib file that -FixYears and/or
        -StripDates would change (see ConvertTo-TagYear), and rewrites them when
        -Apply is given. Returns one description per tag, e.g.
        "Xiph DATE: '1991/1991' -> '1991'" or "ID3v2 TDRC: '0000' -> (removed)".
        Returns nothing when neither switch is given. Does not save the file.

        Tags checked (year and original year):
          ID3v2 : TDRC, TYER, TDOR, TORY
          Xiph  : DATE, YEAR, ORIGINALDATE, ORIGINALYEAR
          APEv2 : Year, Original Year
          ASF   : WM/Year, WM/OriginalReleaseYear
          MP4   : the (c)day atom
    #>
    param(
        [Parameter(Mandatory)] $File,
        [switch] $FixYears,
        [switch] $StripDates,
        [switch] $Apply
    )

    $changes = [System.Collections.Generic.List[string]]::new()
    if (-not ($FixYears -or $StripDates)) { return [object[]]$changes.ToArray() }

    $convert = { param([string[]] $Old) ConvertTo-TagYear -Value $Old -FixYears:$FixYears -StripDates:$StripDates }
    $describe = {
        param([string] $Label, [string[]] $Old, $New)
        $shown = if ($null -eq $New) { '(removed)' } else { "'" + ($New -join '/') + "'" }
        "{0}: '{1}' -> {2}" -f $Label, ($Old -join '/'), $shown
    }

    foreach ($tag in @(Get-LeafAudioTag $File.Tag)) {
        if ($tag -is [TagLib.Id3v2.Tag]) {
            $frames = @(foreach ($fr in $tag) { $fr }) | Where-Object { $_ -is [TagLib.Id3v2.TextInformationFrame] }
            foreach ($fr in $frames) {
                $id = $fr.FrameId.ToString([TagLib.StringType]::Latin1)
                if ($id -notin 'TDRC', 'TYER', 'TDOR', 'TORY') { continue }
                $old = [string[]]$fr.Text
                $fix = & $convert $old
                if (-not $fix.Changed) { continue }
                $changes.Add((& $describe "ID3v2 $id" $old $fix.Values))
                if ($Apply) {
                    if ($null -eq $fix.Values) { $tag.RemoveFrame($fr) } else { $fr.Text = [string[]]$fix.Values }
                }
            }
        }
        elseif ($tag -is [TagLib.Ogg.XiphComment]) {
            $keys = @(foreach ($k in $tag) { $k }) | Where-Object { $_ -in 'DATE', 'YEAR', 'ORIGINALDATE', 'ORIGINALYEAR' }
            foreach ($k in $keys) {
                $old = [string[]]$tag.GetField($k)
                $fix = & $convert $old
                if (-not $fix.Changed) { continue }
                $changes.Add((& $describe "Xiph $k" $old $fix.Values))
                if ($Apply) {
                    if ($null -eq $fix.Values) { $tag.RemoveField($k) } else { $tag.SetField($k, [string[]]$fix.Values) }
                }
            }
        }
        elseif ($tag -is [TagLib.Ape.Tag]) {
            $keys = @(foreach ($k in $tag) { $k }) | Where-Object { $_ -in 'Year', 'Original Year' }
            foreach ($k in $keys) {
                $old = [string[]]$tag.GetItem($k).ToStringArray()
                $fix = & $convert $old
                if (-not $fix.Changed) { continue }
                $changes.Add((& $describe "APE $k" $old $fix.Values))
                if ($Apply) {
                    if ($null -eq $fix.Values) { $tag.RemoveItem($k) } else { $tag.SetValue($k, [string[]]$fix.Values) }
                }
            }
        }
        elseif ($tag -is [TagLib.Asf.Tag]) {
            foreach ($n in 'WM/Year', 'WM/OriginalReleaseYear') {
                $s = $tag.GetDescriptorString($n)
                if ($null -eq $s) { continue }
                $old = [string[]]@($s)
                $fix = & $convert $old
                if (-not $fix.Changed) { continue }
                $changes.Add((& $describe "ASF $n" $old $fix.Values))
                if ($Apply) {
                    if ($null -eq $fix.Values) { $tag.RemoveDescriptors($n) }
                    else { $tag.SetDescriptorString(($fix.Values -join '; '), $n) }
                }
            }
        }
        elseif ($tag -is [TagLib.Mpeg4.AppleTag]) {
            # 'day' is expanded to the (c)day atom by TagLib.
            $day = [TagLib.ByteVector]::FromString('day', [TagLib.StringType]::Latin1)
            $old = [string[]]$tag.GetText($day)
            $fix = & $convert $old
            if ($fix.Changed) {
                $changes.Add((& $describe 'MP4 (c)day' $old $fix.Values))
                if ($Apply) {
                    if ($null -eq $fix.Values) { $tag.ClearData($day) } else { $tag.SetText($day, ($fix.Values -join '; ')) }
                }
            }
        }
    }

    return [object[]]$changes.ToArray()
}

function Get-AudioTagUpdate {
    <#
        Lists the changes Update-AudioTag would make to one file (-FixYears,
        -StripDates, -RemoveRating). Read-only. Open errors propagate. A
        separate function so tests can mock it without TagLib.
    #>
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string] $LiteralPath,
        [switch] $FixYears,
        [switch] $StripDates,
        [switch] $RemoveRating
    )

    $f = [TagLib.File]::Create($LiteralPath, [TagLib.ReadStyle]::None)
    try {
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($y in (Invoke-AudioYearEdit -File $f -FixYears:$FixYears -StripDates:$StripDates)) { $list.Add($y) }
        if ($RemoveRating) {
            foreach ($r in (Invoke-AudioRatingEdit -File $f)) { $list.Add("Rating removed: $r") }
        }
        return [object[]]$list.ToArray()
    }
    finally { $f.Dispose() }
}

function Invoke-AudioTagUpdate {
    <#
        Applies the changes described by Get-AudioTagUpdate to one file and
        saves it (only when something changed). Returns the changes made. Open
        and save errors propagate. A separate function so tests can mock it.
    #>
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string] $LiteralPath,
        [switch] $FixYears,
        [switch] $StripDates,
        [switch] $RemoveRating
    )

    $f = [TagLib.File]::Create($LiteralPath, [TagLib.ReadStyle]::None)
    try {
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($y in (Invoke-AudioYearEdit -File $f -FixYears:$FixYears -StripDates:$StripDates -Apply)) { $list.Add($y) }
        if ($RemoveRating) {
            foreach ($r in (Invoke-AudioRatingEdit -File $f -Remove)) { $list.Add("Rating removed: $r") }
        }
        if ($list.Count -gt 0) { $f.Save() }
    }
    finally { $f.Dispose() }
    # Undo TagLib#'s Ogg page bug (see Private/OggLacing.ps1) once the file is closed.
    if ($list.Count -gt 0) { Repair-OggPageLacing -LiteralPath $LiteralPath | Out-Null }
    return [object[]]$list.ToArray()
}
