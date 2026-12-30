# The end-to-end tests need TagLibSharp already cached (the suite never
# downloads it). -Skip is evaluated at discovery, so check here.
BeforeDiscovery {
    $tagLibCached = Test-Path (Join-Path $env:LOCALAPPDATA 'TagLibSharp\TagLibSharp.dll')
}

BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools

    # The private CRC function, bound to the module so it can be called directly.
    $script:OggCrc = & (Get-Module PwshMusicTools) { ${function:Get-OggPageCrc} }

    # One Ogg page. -OmitLastTerminator reproduces TagLib#'s bug: a last packet
    # whose size is a multiple of 255 gets no closing 0 segment.
    function New-OggPage {
        param([uint32] $Serial = 0x3fa0, [uint32] $Sequence, [byte] $Flags = 0, [long] $Granule = 0,
              [object[]] $Packets, [switch] $OmitLastTerminator)
        $lacing = [System.Collections.Generic.List[byte]]::new()
        for ($i = 0; $i -lt $Packets.Count; $i++) {
            $len = ([byte[]]$Packets[$i]).Length
            for ($j = 0; $j -lt [math]::Floor($len / 255); $j++) { $lacing.Add(255) }
            if (-not ($OmitLastTerminator -and $i -eq $Packets.Count - 1 -and $len % 255 -eq 0)) { $lacing.Add([byte]($len % 255)) }
        }
        $page = [System.Collections.Generic.List[byte]]::new()
        $page.AddRange([Text.Encoding]::ASCII.GetBytes('OggS'))
        $page.Add(0); $page.Add($Flags)
        $page.AddRange([BitConverter]::GetBytes([long]$Granule))
        $page.AddRange([BitConverter]::GetBytes([uint32]$Serial))
        $page.AddRange([BitConverter]::GetBytes([uint32]$Sequence))
        $page.AddRange([byte[]](0, 0, 0, 0))
        $page.Add([byte]$lacing.Count); $page.AddRange($lacing)
        foreach ($p in $Packets) { $page.AddRange([byte[]]$p) }
        $bytes = $page.ToArray()
        $crc = & $script:OggCrc -Page $bytes
        [Array]::Copy([BitConverter]::GetBytes([uint32]$crc), 0, $bytes, 22, 4)
        return [byte[]]$bytes
    }

    function New-OpusTagsPacket {
        param([string[]] $Comment = @(), [int] $Length = 0)
        $vendor = [Text.Encoding]::ASCII.GetBytes('libopus 1.3')
        $b = [System.Collections.Generic.List[byte]]::new()
        $b.AddRange([Text.Encoding]::ASCII.GetBytes('OpusTags'))
        $b.AddRange([BitConverter]::GetBytes([uint32]$vendor.Length)); $b.AddRange($vendor)
        if ($Length) {
            # One TITLE comment padded so the whole packet is exactly $Length bytes.
            $fixed = $b.Count + 4 + 4 + 'TITLE='.Length
            $Comment = @('TITLE=' + ('x' * ($Length - $fixed)))
        }
        $b.AddRange([BitConverter]::GetBytes([uint32]$Comment.Count))
        foreach ($c in $Comment) {
            $cb = [Text.Encoding]::UTF8.GetBytes($c)
            $b.AddRange([BitConverter]::GetBytes([uint32]$cb.Length)); $b.AddRange($cb)
        }
        return [byte[]]$b.ToArray()
    }

    # A small Opus file: OpusHead page, OpusTags page, one audio page.
    function New-OpusFile {
        param([string] $Path, [byte[]] $Tags, [switch] $Broken)
        $head = [Text.Encoding]::ASCII.GetBytes('OpusHead') + [byte[]](1, 2, 0x38, 1, 0x80, 0xBB, 0, 0, 0, 0, 0)
        # Built without the pipeline, which would flatten the byte arrays into one list.
        $pkt = [byte[]](@(0xFC) + @(0) * 100)
        $audio = @($pkt, $pkt, $pkt, $pkt, $pkt)
        $all = (New-OggPage -Sequence 0 -Flags 2 -Packets @(, $head)) +
               (New-OggPage -Sequence 1 -Packets @(, $Tags) -OmitLastTerminator:$Broken) +
               (New-OggPage -Sequence 2 -Flags 4 -Granule 4800 -Packets $audio)
        [IO.File]::WriteAllBytes($Path, [byte[]]$all)
    }

    # Segment count and last lacing value of the page with a given index.
    function Get-PageLacing {
        param([string] $Path, [int] $Index)
        $d = [IO.File]::ReadAllBytes($Path); $pos = 0
        for ($i = 0; $i -le $Index; $i++) {
            $n = $d[$pos + 26]; $body = 0; for ($j = 0; $j -lt $n; $j++) { $body += $d[$pos + 27 + $j] }
            if ($i -eq $Index) { return [PSCustomObject]@{ Segments = $n; Last = $d[$pos + 26 + $n]; Offset = $pos; Size = 27 + $n + $body } }
            $pos += 27 + $n + $body
        }
    }
}

Describe 'Get-OggPageCrc' {
    It 'matches the Ogg CRC-32 check value for "123456789"' {
        $crc = InModuleScope PwshMusicTools { Get-OggPageCrc -Page ([Text.Encoding]::ASCII.GetBytes('123456789')) }
        '{0:X8}' -f $crc | Should -Be '89A1897F'
    }
}

Describe 'Find-OggBrokenPage and Repair-OggPageLacing' {

    BeforeEach { $script:root = New-TestDir }
    AfterEach  { Remove-TestDir -Path $script:root }

    It 'finds a tag page that is missing its end-of-packet segment' {
        $p = Join-Path $root 'broken.opus'
        New-OpusFile -Path $p -Tags (New-OpusTagsPacket -Length 1275) -Broken

        $found = @(InModuleScope PwshMusicTools -Parameters @{ P = $p } { param($P) Find-OggBrokenPage -LiteralPath $P })
        $found.Count     | Should -Be 1
        $found[0].Offset | Should -Be (Get-PageLacing -Path $p -Index 1).Offset
    }

    It 'adds the missing segment, fixes the CRC and leaves everything else as it was' {
        $p = Join-Path $root 'broken.opus'
        New-OpusFile -Path $p -Tags (New-OpusTagsPacket -Length 1275) -Broken
        $good = Join-Path $root 'good.opus'
        New-OpusFile -Path $good -Tags (New-OpusTagsPacket -Length 1275)

        $n = InModuleScope PwshMusicTools -Parameters @{ P = $p } { param($P) Repair-OggPageLacing -LiteralPath $P }

        $n | Should -Be 1
        # Byte-identical to the same file written correctly (CRC included).
        [IO.File]::ReadAllBytes($p) | Should -Be ([IO.File]::ReadAllBytes($good))
        (Get-PageLacing -Path $p -Index 1).Segments | Should -Be 6
        (Get-PageLacing -Path $p -Index 1).Last     | Should -Be 0
        Test-Path "$p.oggfix.tmp" | Should -BeFalse
    }

    It 'leaves healthy Ogg files untouched, including a 1275-byte tag packet written correctly' {
        $p = Join-Path $root 'good.opus'
        New-OpusFile -Path $p -Tags (New-OpusTagsPacket -Length 1275)
        $before = [IO.File]::ReadAllBytes($p)

        InModuleScope PwshMusicTools -Parameters @{ P = $p } { param($P) Repair-OggPageLacing -LiteralPath $P } | Should -Be 0
        [IO.File]::ReadAllBytes($p) | Should -Be $before
    }

    It 'does not flag a packet that really continues on the next page' {
        $p = Join-Path $root 'continued.opus'
        $tags = New-OpusTagsPacket -Length 600
        $head = [Text.Encoding]::ASCII.GetBytes('OpusHead') + [byte[]](1, 2, 0x38, 1, 0x80, 0xBB, 0, 0, 0, 0, 0)
        # First 510 bytes on page 1 (two 255 segments, no terminator), the rest on page 2 marked continued.
        $part1 = [byte[]]$tags[0..509]; $part2 = [byte[]]$tags[510..($tags.Length - 1)]
        $all = (New-OggPage -Sequence 0 -Flags 2 -Packets @(, $head)) +
               (New-OggPage -Sequence 1 -Granule -1 -Packets @(, $part1) -OmitLastTerminator) +
               (New-OggPage -Sequence 2 -Flags 1 -Packets @(, $part2)) +
               (New-OggPage -Sequence 3 -Flags 4 -Granule 4800 -Packets @(, [byte[]](@(0xFC) + @(0) * 100)))
        [IO.File]::WriteAllBytes($p, [byte[]]$all)

        @(InModuleScope PwshMusicTools -Parameters @{ P = $p } { param($P) Find-OggBrokenPage -LiteralPath $P }).Count | Should -Be 0
    }

    It 'returns 0 at once for files that are not Ogg' {
        $p = Join-Path $root 'a.flac'
        [IO.File]::WriteAllBytes($p, [Text.Encoding]::ASCII.GetBytes('fLaC') + [byte[]]::new(100))
        InModuleScope PwshMusicTools -Parameters @{ P = $p } { param($P) Repair-OggPageLacing -LiteralPath $P } | Should -Be 0
    }
}

Describe 'TagLib# saves of Opus files stay readable' -Skip:(-not $tagLibCached) {
    # Each test sweeps a full 255-byte range of tag-packet sizes, so at least one
    # save hits the multiple-of-255 size that TagLib# writes without its end segment.

    BeforeAll {
        InModuleScope PwshMusicTools { Import-TagLibSharp }
        function Test-Readable {
            param([string] $Path)
            try { $f = [TagLib.File]::Create($Path); $f.Dispose(); $true } catch { $false }
        }
    }

    BeforeEach { $script:root = New-TestDir }
    AfterEach  { Remove-TestDir -Path $script:root }

    It 'TagLib# itself breaks one save in the range (the bug this guards against)' {
        $broken = 0
        foreach ($k in 100..360) {
            $p = Join-Path $root "raw$k.opus"
            New-OpusFile -Path $p -Tags (New-OpusTagsPacket -Comment @('ARTIST=Band'))
            $f = [TagLib.File]::Create($p); $f.Tag.Title = 'x' * $k; $f.Save(); $f.Dispose()
            if (-not (Test-Readable $p)) { $broken++ }
        }
        $broken | Should -BeGreaterThan 0
    }

    It 'Clear-AudioFileRating keeps every file readable' {
        $bad = foreach ($k in 100..360) {
            $p = Join-Path $root "r$k.opus"
            New-OpusFile -Path $p -Tags (New-OpusTagsPacket -Comment @(('TITLE=' + 'x' * $k), 'RATING=80'))
            InModuleScope PwshMusicTools -Parameters @{ P = $p } { param($P) Clear-AudioFileRating -LiteralPath $P } | Out-Null
            if (-not (Test-Readable $p)) { $k }
        }
        $bad | Should -BeNullOrEmpty
    }

    It 'Invoke-AudioTagUpdate keeps every file readable' {
        $bad = foreach ($k in 100..360) {
            $p = Join-Path $root "u$k.opus"
            New-OpusFile -Path $p -Tags (New-OpusTagsPacket -Comment @(('TITLE=' + 'x' * $k), 'DATE=1991/1991'))
            InModuleScope PwshMusicTools -Parameters @{ P = $p } { param($P) Invoke-AudioTagUpdate -LiteralPath $P } | Out-Null
            if (-not (Test-Readable $p)) { $k }
        }
        $bad | Should -BeNullOrEmpty
    }

    It 'Copy-AudioFileTag keeps every file readable' {
        $bad = foreach ($k in 100..360) {
            $ref = Join-Path $root "ref$k.opus"; $tgt = Join-Path $root "tgt$k.opus"
            New-OpusFile -Path $ref -Tags (New-OpusTagsPacket -Comment @(('TITLE=' + 'x' * $k), 'ARTIST=Band'))
            New-OpusFile -Path $tgt -Tags (New-OpusTagsPacket -Comment @('TITLE=old'))
            InModuleScope PwshMusicTools -Parameters @{ R = $ref; T = $tgt } { param($R, $T) Copy-AudioFileTag -ReferencePath $R -TargetPath $T }
            if (-not (Test-Readable $tgt)) { $k }
        }
        $bad | Should -BeNullOrEmpty
    }
}
