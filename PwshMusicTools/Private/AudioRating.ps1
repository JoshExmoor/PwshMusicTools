# Private helpers that find and clear song ratings stored in audio file tags,
# built on TagLibSharp (Import-TagLibSharp must have run first). Used by
# Invoke-IncomingMusic, which strips ratings by default.
#
# TagLib's generic Tag has no rating property, so each tag format is handled on
# its own:
#   ID3v2 (MP3, and ID3v2 inside FLAC/WAV/AIFF):
#       POPM (Popularimeter) frames: removed, or set to rating 0 (unrated) when
#       the frame also carries a play count, so the play count is kept.
#       TXXX frames whose description is a rating name (e.g. RATING, FMPS_Rating).
#   Xiph comments (FLAC, Ogg Vorbis, Opus): rating fields (RATING, FMPS_RATING...).
#   APEv2 (APE, WavPack, some MP3s): rating items.
#   ASF (WMA): WM/SharedUserRating and other rating descriptors.
#   MP4 (M4A/AAC): the 'rate' atom and '----:com.apple.iTunes:RATING' boxes.

# Names treated as rating fields: RATING, "RATING WMP", "RATING:user", RATING_x,
# FMPS_RATING*, WM/SharedUserRating. Case-insensitive.
$script:RatingFieldPattern = '^(?:rating(?:[ :_\-].*)?|fmps_rating.*|wm/shareduserrating)$'

function Get-LeafAudioTag {
    <#
        Expands a TagLib tag into the format-specific tags it contains:
        CombinedTag (e.g. FLAC metadata, MP3 tag collection) and Ogg
        GroupedComment are containers; everything else is returned as is.
    #>
    param($Tag)

    if ($null -eq $Tag) { return }
    if ($Tag -is [TagLib.CombinedTag]) {
        foreach ($t in $Tag.Tags) { Get-LeafAudioTag $t }
    }
    elseif ($Tag -is [TagLib.Ogg.GroupedComment]) {
        foreach ($t in $Tag.Comments) { Get-LeafAudioTag $t }
    }
    else {
        # ID3v2, Xiph, APE and ASF tags are enumerable (frames / field names);
        # keep the pipeline from unrolling them.
        Write-Output -NoEnumerate $Tag
    }
}

function Invoke-AudioRatingEdit {
    <#
        Lists the rating entries in an open TagLib file's tags, removing them
        when -Remove is given. Returns one description string per entry, e.g.
        'ID3v2 POPM (Windows Media Player 9 Series) = 196' or 'Xiph RATING = 80'.
        Does not save the file.
    #>
    param(
        [Parameter(Mandatory)] $File,
        [switch] $Remove
    )

    $found = [System.Collections.Generic.List[string]]::new()

    foreach ($tag in @(Get-LeafAudioTag $File.Tag)) {
        if ($tag -is [TagLib.Id3v2.Tag]) {
            $frames = @(foreach ($fr in $tag) { $fr })
            foreach ($fr in $frames) {
                if ($fr -is [TagLib.Id3v2.PopularimeterFrame]) {
                    if ($fr.Rating -eq 0) { continue }   # already unrated
                    $found.Add(('ID3v2 POPM ({0}) = {1}' -f $fr.User, $fr.Rating))
                    if ($Remove) {
                        if ($fr.PlayCount -gt 0) { $fr.Rating = 0 } else { $tag.RemoveFrame($fr) }
                    }
                }
                elseif ($fr -is [TagLib.Id3v2.UserTextInformationFrame] -and
                        $fr.Description -match $script:RatingFieldPattern) {
                    $found.Add(('ID3v2 TXXX:{0} = {1}' -f $fr.Description, ($fr.Text -join '; ')))
                    if ($Remove) { $tag.RemoveFrame($fr) }
                }
            }
        }
        elseif ($tag -is [TagLib.Ogg.XiphComment]) {
            $keys = @(foreach ($k in $tag) { $k }) | Where-Object { $_ -match $script:RatingFieldPattern }
            foreach ($k in $keys) {
                $found.Add(('Xiph {0} = {1}' -f $k, ($tag.GetField($k) -join '; ')))
                if ($Remove) { $tag.RemoveField($k) }
            }
        }
        elseif ($tag -is [TagLib.Ape.Tag]) {
            $keys = @(foreach ($k in $tag) { $k }) | Where-Object { $_ -match $script:RatingFieldPattern }
            foreach ($k in $keys) {
                $found.Add(('APE {0} = {1}' -f $k, $tag.GetItem($k)))
                if ($Remove) { $tag.RemoveItem($k) }
            }
        }
        elseif ($tag -is [TagLib.Asf.Tag]) {
            # Enumerating an ASF tag yields its extended content descriptors.
            $names = @(foreach ($d in $tag) { $d.Name }) |
                     Where-Object { $_ -match $script:RatingFieldPattern } | Sort-Object -Unique
            foreach ($n in $names) {
                $found.Add(('ASF {0}' -f $n))
                if ($Remove) { $tag.RemoveDescriptors($n) }
            }
        }
        elseif ($tag -is [TagLib.Mpeg4.AppleTag]) {
            $rate = [TagLib.ByteVector]::FromString('rate', [TagLib.StringType]::Latin1)
            if (@($tag.DataBoxes([TagLib.ByteVector[]]@($rate))).Count -gt 0) {
                $found.Add('MP4 rate')
                if ($Remove) { $tag.ClearData($rate) }
            }
            foreach ($name in 'RATING', 'Rating', 'rating') {
                $value = $tag.GetDashBox('com.apple.iTunes', $name)
                if ($null -ne $value) {
                    $found.Add(('MP4 ----:com.apple.iTunes:{0} = {1}' -f $name, $value))
                    if ($Remove) { $tag.SetDashBox('com.apple.iTunes', $name, $null) }
                }
            }
        }
    }

    return [object[]]$found.ToArray()
}

function Get-AudioFileRating {
    <#
        Lists the rating entries stored in an audio file's tags (see
        Invoke-AudioRatingEdit for the format). Read-only. Open errors propagate.
        A separate function so tests can mock it without TagLib.
    #>
    [OutputType([object[]])]
    param([Parameter(Mandatory)][string] $LiteralPath)

    $f = [TagLib.File]::Create($LiteralPath, [TagLib.ReadStyle]::None)
    try { return [object[]](Invoke-AudioRatingEdit -File $f) }
    finally { $f.Dispose() }
}

function Clear-AudioFileRating {
    <#
        Removes every rating entry from an audio file's tags and saves the file
        (only when something was removed). Returns the entries removed. Open and
        save errors propagate. A separate function so tests can mock it.
    #>
    [OutputType([object[]])]
    param([Parameter(Mandatory)][string] $LiteralPath)

    # Audio properties are not needed to rewrite tags.
    $f = [TagLib.File]::Create($LiteralPath, [TagLib.ReadStyle]::None)
    try {
        $removed = [object[]](Invoke-AudioRatingEdit -File $f -Remove)
        if ($removed.Count -gt 0) { $f.Save() }
    }
    finally { $f.Dispose() }
    # Undo TagLib#'s Ogg page bug (see Private/OggLacing.ps1) once the file is closed.
    if ($removed.Count -gt 0) { Repair-OggPageLacing -LiteralPath $LiteralPath | Out-Null }
    return $removed
}
