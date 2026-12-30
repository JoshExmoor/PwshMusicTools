# Private: repair for a TagLib# Ogg writing bug.
#
# When TagLib# (2.3.0, and its current source) writes an Ogg page whose last
# packet is an exact multiple of 255 bytes, it leaves out the closing
# zero-length segment (lacing value 0). The page then claims the packet
# continues on the next page, which it does not, and TagLib# can no longer
# read the file ("Value cannot be null. (Parameter 'data')"). An Opus tag
# packet sits alone on its page, so about one Opus save in 255 is affected.
#
# Repair-OggPageLacing finds such pages among the stream headers (the only
# pages TagLib# rewrites) and adds the missing segment. Every TagLib# save in
# this module calls it afterwards; it returns at once for non-Ogg files.

function Initialize-OggCrcTable {
    # Ogg CRC-32: polynomial 0x04C11DB7, not reflected, initial value 0.
    # Kept in $script:OggCrcTable (built once) rather than returned, so it stays a [uint32[]].
    if ($script:OggCrcTable) { return }
    $table = [uint32[]]::new(256)
    for ($i = 0; $i -lt 256; $i++) {
        [uint32] $r = [uint32]$i -shl 24
        for ($j = 0; $j -lt 8; $j++) {
            if ($r -band 0x80000000) { $r = (($r -shl 1) -band 0xFFFFFFFF) -bxor 0x04C11DB7 }
            else { $r = ($r -shl 1) -band 0xFFFFFFFF }
        }
        $table[$i] = $r
    }
    $script:OggCrcTable = $table
}

function Get-OggPageCrc {
    <# CRC of a whole Ogg page (header + body) with its checksum field zeroed. #>
    param([Parameter(Mandatory)][byte[]] $Page)
    Initialize-OggCrcTable
    $table = $script:OggCrcTable
    [uint32] $crc = 0
    foreach ($b in $Page) {
        $crc = (($crc -shl 8) -band 0xFFFFFFFF) -bxor $table[(($crc -shr 24) -bxor $b) -band 0xFF]
    }
    return $crc
}

function Find-OggBrokenPage {
    <#
        Scans an Ogg file's header pages and returns one object per page whose
        last segment is 255 (packet continues) while that stream's next page is
        not marked as continuing a packet: { Offset; HeaderLength; BodyLength;
        Segments }. Returns nothing for files that are not Ogg. Scanning stops at
        the first page holding audio (granule position other than 0 or -1).
    #>
    [OutputType([object[]])]
    param([Parameter(Mandatory)][string] $LiteralPath)

    $found = [System.Collections.Generic.List[object]]::new()
    $fs = [System.IO.File]::Open($LiteralPath, 'Open', 'Read', 'Read')
    try {
        $last = @{}   # serial -> previous page of that stream
        $hdr = [byte[]]::new(27)
        [long] $pos = 0
        while ($pos + 27 -le $fs.Length) {
            $fs.Position = $pos
            if ($fs.Read($hdr, 0, 27) -ne 27) { break }
            if ($hdr[0] -ne 0x4F -or $hdr[1] -ne 0x67 -or $hdr[2] -ne 0x67 -or $hdr[3] -ne 0x53) { break }  # 'OggS'
            $flags   = $hdr[5]
            $granule = [BitConverter]::ToInt64($hdr, 6)
            $serial  = [BitConverter]::ToUInt32($hdr, 14)
            $nseg    = $hdr[26]
            $lacing  = [byte[]]::new($nseg)
            if ($nseg -gt 0 -and $fs.Read($lacing, 0, $nseg) -ne $nseg) { break }
            $body = 0; foreach ($l in $lacing) { $body += $l }

            $prev = $last[$serial]
            if ($prev -and $prev.LastLacing -eq 255 -and -not ($flags -band 0x01)) {
                $found.Add([PSCustomObject]@{
                    Offset = $prev.Offset; HeaderLength = $prev.HeaderLength
                    BodyLength = $prev.BodyLength; Segments = $prev.Segments
                })
            }
            $last[$serial] = [PSCustomObject]@{
                Offset = $pos; HeaderLength = 27 + $nseg; BodyLength = $body; Segments = $nseg
                LastLacing = $(if ($nseg -gt 0) { $lacing[$nseg - 1] } else { -1 })
            }
            $pos += 27 + $nseg + $body
            if ($granule -ne 0 -and $granule -ne -1) { break }
        }
    }
    finally { $fs.Dispose() }
    return [object[]]$found.ToArray()
}

function Repair-OggPageLacing {
    <#
        Adds the missing closing segment to every page Find-OggBrokenPage
        reports, recomputing each page's CRC, and rewrites the file through a
        temporary file in the same folder. Returns the number of pages fixed
        (0 for non-Ogg or healthy files). A page that already has the maximum
        255 segments cannot take another and is reported with a warning.
    #>
    [OutputType([int])]
    param([Parameter(Mandatory)][string] $LiteralPath)

    $broken = @(Find-OggBrokenPage -LiteralPath $LiteralPath)
    if ($broken.Count -eq 0) { return 0 }

    $data = [System.IO.File]::ReadAllBytes($LiteralPath)
    $out = [System.IO.MemoryStream]::new($data.Length + $broken.Count)
    [long] $copied = 0
    $fixed = 0
    foreach ($b in ($broken | Sort-Object Offset)) {
        if ($b.Segments -ge 255) {
            Write-Warning "Ogg repair: page at byte $($b.Offset) of '$LiteralPath' has 255 segments and cannot be repaired in place."
            continue
        }
        $out.Write($data, [int]$copied, [int]($b.Offset - $copied))

        $page = [byte[]]::new($b.HeaderLength + 1 + $b.BodyLength)
        [Array]::Copy($data, $b.Offset, $page, 0, $b.HeaderLength)                     # header + lacing
        $page[$b.HeaderLength] = 0                                                    # the missing segment
        [Array]::Copy($data, $b.Offset + $b.HeaderLength, $page, $b.HeaderLength + 1, $b.BodyLength)
        $page[26] = [byte]($b.Segments + 1)
        for ($i = 22; $i -lt 26; $i++) { $page[$i] = 0 }
        $crc = Get-OggPageCrc -Page $page
        [Array]::Copy([BitConverter]::GetBytes([uint32]$crc), 0, $page, 22, 4)        # little-endian
        $out.Write($page, 0, $page.Length)

        $copied = $b.Offset + $b.HeaderLength + $b.BodyLength
        $fixed++
    }
    if ($fixed -eq 0) { return 0 }
    $out.Write($data, [int]$copied, [int]($data.Length - $copied))

    $tmp = "$LiteralPath.oggfix.tmp"
    try {
        [System.IO.File]::WriteAllBytes($tmp, $out.ToArray())
        # Replace (not Move with overwrite) also exists on Windows PowerShell 5.1.
        [System.IO.File]::Replace($tmp, $LiteralPath, [NullString]::Value)
    }
    finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
    Write-Verbose "Ogg repair: added $fixed missing end-of-packet segment(s) to '$LiteralPath'."
    return $fixed
}
