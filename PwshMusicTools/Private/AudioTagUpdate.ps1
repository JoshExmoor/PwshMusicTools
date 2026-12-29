# Private helpers for Update-AudioTag: year clean-up (and rating removal via
# Private/AudioRating.ps1), built on TagLibSharp (Import-TagLibSharp must have
# run first, except for the pure ConvertTo-TagYear).

function ConvertTo-TagYear {
    <#
        Decides how a year/date tag's values should be rewritten as a plain
        four-digit year. Pure (no TagLib), so it is unit-tested directly.

        All values are joined and every four-digit year in them is collected
        (an eight-digit run such as 19910512 counts as its first four digits).
        Only years from 1000 to next year are valid.
          * one value that is already exactly a valid YYYY -> no change
          * otherwise, the oldest valid year found          -> that year
            ('1991/1991', '01-1991', '1991\\1991', '1979; 2006', '1991-05-12')
          * no valid year at all ('0000', '91', 'unknown')  -> clear the tag
        Blank values are ignored; a tag with only blank values is left alone.

        Returns { Changed; Year } where Year is the new value, or $null to clear.
    #>
    param([AllowNull()][AllowEmptyCollection()][string[]] $Value)

    $values = @($Value | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($values.Count -eq 0) { return [PSCustomObject]@{ Changed = $false; Year = $null } }

    $maxYear = (Get-Date).Year + 1
    $isValid = { param([int] $y) $y -ge 1000 -and $y -le $maxYear }

    if ($values.Count -eq 1 -and $values[0] -match '^\d{4}$' -and (& $isValid ([int]$values[0]))) {
        return [PSCustomObject]@{ Changed = $false; Year = $values[0] }
    }

    $years = @([regex]::Matches(($values -join '/'), '(?<!\d)(\d{4})(?:\d{4})?(?!\d)') |
               ForEach-Object { [int]$_.Groups[1].Value } |
               Where-Object { & $isValid $_ })

    $year = if ($years.Count -gt 0) { [string]($years | Measure-Object -Minimum).Minimum } else { $null }
    return [PSCustomObject]@{ Changed = $true; Year = $year }
}

function Invoke-AudioYearEdit {
    <#
        Finds year/date tags in an open TagLib file that are not a plain valid
        YYYY, and rewrites them when -Apply is given (see ConvertTo-TagYear).
        Returns one description per tag, e.g. "Xiph DATE: '1991/1991' -> '1991'"
        or "ID3v2 TDRC: '0000' -> (removed)". Does not save the file.

        Tags checked (year and original year):
          ID3v2 : TDRC, TYER, TDOR, TORY
          Xiph  : DATE, YEAR, ORIGINALDATE, ORIGINALYEAR
          APEv2 : Year, Original Year
          ASF   : WM/Year, WM/OriginalReleaseYear
          MP4   : the (c)day atom
    #>
    param(
        [Parameter(Mandatory)] $File,
        [switch] $Apply
    )

    $changes = [System.Collections.Generic.List[string]]::new()
    $describe = {
        param([string] $Label, [string[]] $Old, $New)
        $shown = if ($null -eq $New) { '(removed)' } else { "'$New'" }
        "{0}: '{1}' -> {2}" -f $Label, ($Old -join '/'), $shown
    }

    foreach ($tag in @(Get-LeafAudioTag $File.Tag)) {
        if ($tag -is [TagLib.Id3v2.Tag]) {
            $frames = @(foreach ($fr in $tag) { $fr }) | Where-Object { $_ -is [TagLib.Id3v2.TextInformationFrame] }
            foreach ($fr in $frames) {
                $id = $fr.FrameId.ToString([TagLib.StringType]::Latin1)
                if ($id -notin 'TDRC', 'TYER', 'TDOR', 'TORY') { continue }
                $old = [string[]]$fr.Text
                $fix = ConvertTo-TagYear -Value $old
                if (-not $fix.Changed) { continue }
                $changes.Add((& $describe "ID3v2 $id" $old $fix.Year))
                if ($Apply) {
                    if ($null -eq $fix.Year) { $tag.RemoveFrame($fr) } else { $fr.Text = [string[]]@($fix.Year) }
                }
            }
        }
        elseif ($tag -is [TagLib.Ogg.XiphComment]) {
            $keys = @(foreach ($k in $tag) { $k }) | Where-Object { $_ -in 'DATE', 'YEAR', 'ORIGINALDATE', 'ORIGINALYEAR' }
            foreach ($k in $keys) {
                $old = [string[]]$tag.GetField($k)
                $fix = ConvertTo-TagYear -Value $old
                if (-not $fix.Changed) { continue }
                $changes.Add((& $describe "Xiph $k" $old $fix.Year))
                if ($Apply) {
                    if ($null -eq $fix.Year) { $tag.RemoveField($k) } else { $tag.SetField($k, [string[]]@($fix.Year)) }
                }
            }
        }
        elseif ($tag -is [TagLib.Ape.Tag]) {
            $keys = @(foreach ($k in $tag) { $k }) | Where-Object { $_ -in 'Year', 'Original Year' }
            foreach ($k in $keys) {
                $old = [string[]]$tag.GetItem($k).ToStringArray()
                $fix = ConvertTo-TagYear -Value $old
                if (-not $fix.Changed) { continue }
                $changes.Add((& $describe "APE $k" $old $fix.Year))
                if ($Apply) { $tag.SetValue($k, [string]$fix.Year) }   # null/empty removes the item
            }
        }
        elseif ($tag -is [TagLib.Asf.Tag]) {
            foreach ($n in 'WM/Year', 'WM/OriginalReleaseYear') {
                $s = $tag.GetDescriptorString($n)
                if ($null -eq $s) { continue }
                $old = [string[]]@($s)
                $fix = ConvertTo-TagYear -Value $old
                if (-not $fix.Changed) { continue }
                $changes.Add((& $describe "ASF $n" $old $fix.Year))
                if ($Apply) {
                    if ($null -eq $fix.Year) { $tag.RemoveDescriptors($n) } else { $tag.SetDescriptorString($fix.Year, $n) }
                }
            }
        }
        elseif ($tag -is [TagLib.Mpeg4.AppleTag]) {
            # 'day' is expanded to the (c)day atom by TagLib.
            $day = [TagLib.ByteVector]::FromString('day', [TagLib.StringType]::Latin1)
            $old = [string[]]$tag.GetText($day)
            $fix = ConvertTo-TagYear -Value $old
            if ($fix.Changed) {
                $changes.Add((& $describe 'MP4 (c)day' $old $fix.Year))
                if ($Apply) {
                    if ($null -eq $fix.Year) { $tag.ClearData($day) } else { $tag.SetText($day, $fix.Year) }
                }
            }
        }
    }

    return [object[]]$changes.ToArray()
}

function Get-AudioTagUpdate {
    <#
        Lists the changes Update-AudioTag would make to one file (year fixes,
        plus rating removal with -RemoveRating). Read-only. Open errors
        propagate. A separate function so tests can mock it without TagLib.
    #>
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string] $LiteralPath,
        [switch] $RemoveRating
    )

    $f = [TagLib.File]::Create($LiteralPath, [TagLib.ReadStyle]::None)
    try {
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($y in (Invoke-AudioYearEdit -File $f)) { $list.Add($y) }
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
        [switch] $RemoveRating
    )

    $f = [TagLib.File]::Create($LiteralPath, [TagLib.ReadStyle]::None)
    try {
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($y in (Invoke-AudioYearEdit -File $f -Apply)) { $list.Add($y) }
        if ($RemoveRating) {
            foreach ($r in (Invoke-AudioRatingEdit -File $f -Remove)) { $list.Add("Rating removed: $r") }
        }
        if ($list.Count -gt 0) { $f.Save() }
        return [object[]]$list.ToArray()
    }
    finally { $f.Dispose() }
}
