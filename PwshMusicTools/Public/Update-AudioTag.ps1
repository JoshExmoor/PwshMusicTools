function Update-AudioTag {
<#
.SYNOPSIS
    Clean up common problems in audio file tags: malformed years, dates in year
    tags, and song ratings. Each fix is opt-in.

.DESCRIPTION
    Update-AudioTag reads the tags of the given audio files (or of the audio
    files in the given folders) and applies the fixes you choose. With no fix
    switch it warns and changes nothing. The year rules are the same as
    update_audio_tag.py's.

    Years (-FixYears)
        Year and original-year tags holding several years, extra spaces, or no
        valid year are cleaned up. The tag is split into entries at / \ ; , -
        (not inside a valid date), each entry is trimmed, and the oldest entry is
        kept exactly as written: '1991/1991', '1991\1991', '1991\\1991' and
        '1991-1991' become '1991', '1979; 2006' becomes '1979', ' 1991 ' becomes
        '1991'. A tag with no valid year at all ('0000', '91', 'unknown') is
        removed. Dates are never rewritten by this switch: '1991-05-12' is left as
        it is, and '1991-05-12/1993' keeps '1991-05-12'. Valid years run from 1000
        to next year.

    Dates (-StripDates)
        Every valid date in a year tag is replaced by its year: '1991-05-12',
        '1991-05-12T10:30', '19910512', '1991-05', '01-1991', '05/1991',
        '12.05.1991' and '1991/05/12' all become '1991'. Nothing else is changed.
        With -FixYears too, dates are stripped first, so '1991-05-12/1993'
        becomes '1991'.

    Tags checked by -FixYears and -StripDates:
          ID3v2 (MP3, and ID3v2 in FLAC/WAV) : TDRC, TYER, TDOR, TORY
          Xiph (FLAC, Ogg, Opus)             : DATE, YEAR, ORIGINALDATE, ORIGINALYEAR
          APEv2 (APE, WavPack)               : Year, Original Year
          WMA                                : WM/Year, WM/OriginalReleaseYear
          M4A                                : the (c)day atom
    Ratings (-RemoveRating)
        Song ratings are stripped so the songs become unrated, the same as
        Invoke-IncomingMusic does by default: ID3v2 POPM and TXXX rating frames
        (a POPM frame that also holds a play count is kept with rating 0),
        Xiph/APE RATING and FMPS_RATING fields, WMA WM/SharedUserRating, and the
        M4A rate atom and ----:com.apple.iTunes:RATING.

    Every file is checked first; then the changes are confirmed once for the
    whole batch and only files that need a fix are rewritten. Use -WhatIf to see
    what would change.

    Requires the TagLibSharp library (downloaded and cached on first use, like
    Get-AudioTags).

.PARAMETER Path
    Audio files and/or folders. Folders are searched for audio files (only the
    folder itself unless -Recurse is given). Accepts pipeline input, e.g. from
    Get-ChildItem.

.PARAMETER Recurse
    Also search the sub-folders of any folder given in -Path.

.PARAMETER FixYears
    Fix year tags holding several years, extra spaces or no valid year. Dates
    are left alone.

.PARAMETER StripDates
    Replace dates in year tags with their year ('1991-05-12' -> '1991').

.PARAMETER RemoveRating
    Strip song ratings.

.OUTPUTS
    One PSCustomObject per file that needs a fix: Path, Changes (a description
    of each fix, e.g. "Xiph DATE: '1991/1991' -> '1991'") and Updated ($true once
    the file was saved; $false under -WhatIf, when declined, or on error).

.EXAMPLE
    Update-AudioTag -Path 'D:\Music' -Recurse -FixYears -WhatIf

    Lists every year tag under D:\Music that -FixYears would change, without
    changing anything.

.EXAMPLE
    Update-AudioTag -Path 'D:\Incoming\Album' -FixYears -StripDates -RemoveRating

    Reduces the album's year tags to a single plain year and strips its song
    ratings.

.EXAMPLE
    Get-ChildItem 'D:\Music' -Recurse -Filter *.flac | Update-AudioTag -StripDates
#>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName')]
        [string[]] $Path,

        [switch] $Recurse,

        [switch] $FixYears,

        [switch] $StripDates,

        [switch] $RemoveRating
    )

    begin {
        $audioExt = [System.Collections.Generic.HashSet[string]]::new([string[]](Get-AudioExtension), [StringComparer]::OrdinalIgnoreCase)
        $files = [System.Collections.Generic.List[string]]::new()
        $seen  = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    }

    process {
        foreach ($p in $Path) {
            $item = Get-Item -LiteralPath $p -ErrorAction SilentlyContinue
            if (-not $item) {
                Write-Error "Path not found: $p"
                continue
            }
            $candidates = if ($item.PSIsContainer) {
                Get-ChildItem -LiteralPath $item.FullName -File -Recurse:$Recurse -ErrorAction SilentlyContinue |
                    Where-Object { $audioExt.Contains($_.Extension) }
            }
            else { $item }
            foreach ($c in $candidates) {
                if ($seen.Add($c.FullName)) { $files.Add($c.FullName) }
            }
        }
    }

    end {
        if (-not ($FixYears -or $StripDates -or $RemoveRating)) {
            Write-Warning 'Update-AudioTag: no fix was requested. Use -FixYears, -StripDates and/or -RemoveRating.'
            return
        }
        if ($files.Count -eq 0) {
            Write-Verbose 'Update-AudioTag: no audio files to check.'
            return
        }

        Import-TagLibSharp

        # Check every file first (read-only) so the batch is confirmed once.
        $needed = [System.Collections.Generic.List[object]]::new()
        foreach ($f in $files) {
            try { $changes = @(Get-AudioTagUpdate -LiteralPath $f -FixYears:$FixYears -StripDates:$StripDates -RemoveRating:$RemoveRating) }
            catch {
                Write-Warning "Update-AudioTag: could not read tags of '$f': $($_.Exception.Message)"
                continue
            }
            if ($changes.Count -gt 0) {
                $needed.Add([PSCustomObject][ordered]@{
                    Path    = $f
                    Changes = [object[]]$changes
                    Updated = $false
                })
            }
        }

        if ($needed.Count -gt 0) {
            $what = (@(
                if ($FixYears)     { 'fix year tags' }
                if ($StripDates)   { 'strip dates to years' }
                if ($RemoveRating) { 'remove song ratings' }
            ) -join ', ')
            $what = $what.Substring(0, 1).ToUpper() + $what.Substring(1)
            $target = '{0} of {1} audio file(s)' -f $needed.Count, $files.Count
            if (Confirm-ShouldProcess -Cmdlet $PSCmdlet -Target $target -Action $what) {
                foreach ($n in $needed) {
                    try {
                        Invoke-AudioTagUpdate -LiteralPath $n.Path -FixYears:$FixYears -StripDates:$StripDates -RemoveRating:$RemoveRating | Out-Null
                        $n.Updated = $true
                    }
                    catch { Write-Warning "Update-AudioTag: could not update '$($n.Path)': $($_.Exception.Message)" }
                }
            }
        }

        $needed

        $updated = @($needed | Where-Object { $_.Updated }).Count
        if ($needed.Count -eq 0) {
            Write-Host ("Update-AudioTag: checked {0} file(s); nothing to fix." -f $files.Count) -ForegroundColor Green
        }
        else {
            Write-Host ("Update-AudioTag: updated {0} of {1} file(s) needing fixes ({2} checked)." -f $updated, $needed.Count, $files.Count) `
                -ForegroundColor $(if ($updated -eq $needed.Count) { 'Green' } else { 'Yellow' })
        }
    }
}
