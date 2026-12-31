# Real tag work runs through the module's Python helper, so these tests need
# Python 3 with mutagen; the encoder, the ffmpeg decode check and the Recycle
# Bin are mocked. -Skip is evaluated at discovery, so check here.
BeforeDiscovery {
    $pyOk = $false
    try {
        $null = & python -c 'import mutagen' 2>&1
        $pyOk = $LASTEXITCODE -eq 0
    } catch { $pyOk = $false }
}

BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools

    # Builds the fixture files with mutagen: python fixtures.py DIR
    $script:fixtureScript = @'
import base64, os, struct, sys
from mutagen.ogg import OggPage
from mutagen.flac import FLAC, Picture
d = sys.argv[1]; os.makedirs(d, exist_ok=True)
PNG = b'\x89PNG\r\n\x1a\n' + b'\0' * 40
JPG = b'\xff\xd8\xff\xe0' + b'\0' * 40
def pic(data, mime):
    p = Picture(); p.type = 3; p.mime = mime; p.data = data
    return p
def comments(pairs, vendor=b'libopus 1.3'):
    b = b'OpusTags' + struct.pack('<I', len(vendor)) + vendor + struct.pack('<I', len(pairs))
    for c in pairs:
        b += struct.pack('<I', len(c)) + c
    return b
def opus(path, tagpacket, seconds=1.0, packet_bytes=400):
    head = b'OpusHead' + bytes([1, 2]) + struct.pack('<HIhB', 312, 48000, 0, 0)
    def page(seq, pkts, gp, **kw):
        p = OggPage(); p.serial = 9; p.sequence = seq; p.position = gp; p.packets = pkts
        for k, v in kw.items(): setattr(p, k, v)
        return p.write()
    pages = [page(0, [head], 0, first=True), page(1, [tagpacket], 0)]
    n = int(seconds * 50); gp = 312; seq = 2
    audio = [bytes([0xFC]) + b'\x11' * (packet_bytes - 1)] * n
    for i in range(0, n, 50):
        grp = audio[i:i + 50]; gp += 960 * len(grp)
        pages.append(page(seq, grp, gp, last=i + 50 >= n)); seq += 1
    open(path, 'wb').write(b''.join(pages))
def b64pic(data, mime):
    return b'METADATA_BLOCK_PICTURE=' + base64.b64encode(pic(data, mime).write())

# Source FLAC: 1 second at 44.1 kHz, older tags and a PNG cover.
p = os.path.join(d, 'source.flac')
si = bytearray(34); si[0] = 0x10; si[2] = 0x10
si[10:18] = ((44100 << 44) | (1 << 41) | (15 << 36) | 44100).to_bytes(8, 'big')
open(p, 'wb').write(b'fLaC' + bytes([0x80, 0, 0, 34]) + bytes(si))
f = FLAC(p); f['TITLE'] = 'Old Title'; f['ARTIST'] = 'Band'; f['DATE'] = '1991/1991'; f.add_picture(pic(PNG, 'image/png')); f.save()

good = [b'TITLE=New Title', b'ARTIST=Band', b'DATE=1991', b'GENRE=Bluegrass', b'ENCODER=dBpoweramp old',
        b'ENCODER_OPTIONS=--old-options', b64pic(JPG, 'image/jpeg')]
opus(os.path.join(d, 'damaged.opus'), comments(good))                  # 400 bytes x 50 / s = 160 kbps
opus(os.path.join(d, 'bad-utf8.opus'), comments([b'TITLE=\xff\xfe broken', b'ARTIST=Band']))
opus(os.path.join(d, 'bad-picture.opus'), comments([b'TITLE=New Title', b'METADATA_BLOCK_PICTURE=' + base64.b64encode(b'not a picture block')]))
opus(os.path.join(d, 'encoded.opus'), comments([b'ENCODER=opusenc from opus-tools 0.2', b'ENCODER_OPTIONS=--bitrate 160'], b'libopus 1.5'))
opus(os.path.join(d, 'encoded-short.opus'), comments([b'ENCODER=opusenc from opus-tools 0.2'], b'libopus 1.5'), seconds=0.5)
'@
    $script:dumpScript = @'
import json, sys
from mutagen.oggopus import OggOpus
t = OggOpus(sys.argv[1]).tags
out = {}
for k, v in t: out.setdefault(k.upper(), []).append(v if not k.upper() == 'METADATA_BLOCK_PICTURE' else 'picture')
print(json.dumps(out))
'@
    function New-Fixtures {
        param([string] $Dir)
        $py = Join-Path $Dir 'fixtures.py'
        Set-Content -LiteralPath $py -Value $script:fixtureScript -Encoding utf8
        & python $py $Dir
        Remove-Item -LiteralPath $py
    }
    function Get-OpusTags {
        param([string] $Path)
        $py = Join-Path ([IO.Path]::GetTempPath()) 'pmt-dump-tags.py'
        Set-Content -LiteralPath $py -Value $script:dumpScript -Encoding utf8
        (& python $py $Path) | ConvertFrom-Json
    }
}

Describe 'Get-ReencodeTarget' {

    It 'replaces the damaged file in place' {
        InModuleScope PwshMusicTools { Get-ReencodeTarget -Mode Replace -DamagedFile 'E:\mp3\a\b.opus' } | Should -Be 'E:\mp3\a\b.opus'
    }

    It 'puts the file next to the source, named like the damaged file' {
        InModuleScope PwshMusicTools { Get-ReencodeTarget -Mode NextToSource -DamagedFile 'E:\mp3\a\01 - Song.opus' -SourceFile 'H:\flac\A\01 Song.flac' } |
            Should -Be 'H:\flac\A\01 - Song.opus'
    }

    It 'mirrors the damaged path under the output root, without the drive' {
        InModuleScope PwshMusicTools { Get-ReencodeTarget -Mode OutputRoot -DamagedFile 'e:\mp3\artist\album\song.opus' -OutputRoot 'e:\fixed' } |
            Should -Be 'e:\fixed\mp3\artist\album\song.opus'
    }

    It 'drops the server and share of a network path' {
        InModuleScope PwshMusicTools { Get-ReencodeTarget -Mode OutputRoot -DamagedFile '\\nas\music\artist\song.opus' -OutputRoot 'D:\fixed' } |
            Should -Be 'D:\fixed\artist\song.opus'
    }
}

Describe 'reencode_helper.py' -Skip:(-not $pyOk) {

    BeforeAll {
        $script:fx = New-TestDir
        New-Fixtures -Dir $fx
        $script:python = InModuleScope PwshMusicTools { Find-ReencodePython }
        $script:checkOgg = Join-Path (Split-Path $PSScriptRoot -Parent) 'check_ogg.py'
        function Invoke-Helper {
            param([string] $Mode, [object[]] $Item)
            InModuleScope PwshMusicTools -Parameters @{ P = $script:python; M = $Mode; I = $Item; C = $script:checkOgg } {
                param($P, $M, $I, $C) Invoke-ReencodeHelper -Python $P -Mode $M -Item $I -CheckOgg $C
            }
        }
    }
    AfterAll { Remove-TestDir -Path $script:fx }

    It 'accepts good tags, lists how they differ from the source and measures the bitrate' {
        $r = @(Invoke-Helper read @(@{ damaged = (Join-Path $fx 'damaged.opus'); source = (Join-Path $fx 'source.flac') }))[0]
        $r.ok         | Should -BeTrue
        $r.tagsValid  | Should -BeTrue
        $r.bitrate    | Should -Be 160
        ($r.differences -join '|') | Should -Match 'TITLE: Old Title -> New Title'
        ($r.differences -join '|') | Should -Match 'DATE: 1991/1991 -> 1991'
        ($r.differences -join '|') | Should -Match 'GENRE added'
        ($r.differences -join '|') | Should -Not -Match 'ENCODER'
    }

    It 'rejects tags that are not valid UTF-8' {
        $r = @(Invoke-Helper read @(@{ damaged = (Join-Path $fx 'bad-utf8.opus'); source = (Join-Path $fx 'source.flac') }))[0]
        $r.tagsValid | Should -BeFalse
        ($r.tagProblems -join '|') | Should -Match 'TITLE is not valid UTF-8'
    }

    It 'rejects a picture that cannot be read' {
        $r = @(Invoke-Helper read @(@{ damaged = (Join-Path $fx 'bad-picture.opus'); source = (Join-Path $fx 'source.flac') }))[0]
        $r.tagsValid | Should -BeFalse
        ($r.tagProblems -join '|') | Should -Match 'picture 1 cannot be read'
    }

    It 'reports a missing damaged file as unusable tags, not a failure' {
        $r = @(Invoke-Helper read @(@{ damaged = (Join-Path $fx 'gone.opus'); source = (Join-Path $fx 'source.flac') }))[0]
        $r.ok        | Should -BeTrue
        $r.tagsValid | Should -BeFalse
    }

    It 'writes the damaged file''s tags, keeping only the new encoder''s ENCODER fields' {
        $out = Join-Path $fx 'w1.opus'; Copy-Item (Join-Path $fx 'encoded.opus') $out
        $r = @(Invoke-Helper write @(@{ output = $out; origin = 'damaged'; damaged = (Join-Path $fx 'damaged.opus'); source = (Join-Path $fx 'source.flac') }))[0]
        $r.ok | Should -BeTrue
        $t = Get-OpusTags $out
        $t.TITLE                  | Should -Be 'New Title'
        $t.GENRE                  | Should -Be 'Bluegrass'
        $t.ENCODER                | Should -Be 'opusenc from opus-tools 0.2'
        $t.ENCODER_OPTIONS        | Should -Be '--bitrate 160'
        $t.METADATA_BLOCK_PICTURE | Should -Be 'picture'
    }

    It 'writes the source''s tags and cover when asked to' {
        $out = Join-Path $fx 'w2.opus'; Copy-Item (Join-Path $fx 'encoded.opus') $out
        $r = @(Invoke-Helper write @(@{ output = $out; origin = 'source'; damaged = (Join-Path $fx 'damaged.opus'); source = (Join-Path $fx 'source.flac') }))[0]
        $r.ok | Should -BeTrue
        $t = Get-OpusTags $out
        $t.TITLE                  | Should -Be 'Old Title'
        $t.METADATA_BLOCK_PICTURE | Should -Be 'picture'
        $t.PSObject.Properties.Name | Should -Not -Contain 'GENRE'
    }

    It 'fails a new file whose length differs from the source' {
        $out = Join-Path $fx 'w3.opus'; Copy-Item (Join-Path $fx 'encoded-short.opus') $out
        $r = @(Invoke-Helper write @(@{ output = $out; origin = 'damaged'; damaged = (Join-Path $fx 'damaged.opus'); source = (Join-Path $fx 'source.flac') }))[0]
        $r.ok | Should -BeFalse
        ($r.problems -join '|') | Should -Match 'duration 0.50 s differs from the source \(1.00 s\)'
    }
}

Describe 'Invoke-TrackReencode' -Skip:(-not $pyOk) {

    BeforeAll {
        $script:fx = New-TestDir
        New-Fixtures -Dir $fx
        function New-Case {
            # A damaged library file and its FLAC in separate trees, plus the review CSV.
            param([string] $Reencode = 'TRUE', [string] $DamagedFixture = 'damaged.opus')
            $root = New-TestDir
            $damaged = Join-Path $root 'mp3\Artist\Album\01 - Song.opus'
            $source = Join-Path $root 'flac\Artist\Album\01 Song.flac'
            New-Item -ItemType Directory -Path (Split-Path $damaged), (Split-Path $source) -Force | Out-Null
            Copy-Item (Join-Path $script:fx $DamagedFixture) $damaged
            Copy-Item (Join-Path $script:fx 'source.flac') $source
            $csv = Join-Path $root 'sources.csv'
            @([pscustomobject]@{ DamagedFile = $damaged; SourceFile = $source; Confidence = 'High'; Reencode = $Reencode }) |
                Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
            [pscustomobject]@{ Root = $root; Damaged = $damaged; Source = $source; Csv = $csv; Before = (Get-FileHash $damaged).Hash }
        }
    }
    AfterAll { Remove-TestDir -Path $script:fx }

    BeforeEach {
        $global:Recycled = [System.Collections.Generic.List[string]]::new()
        $global:EncodeFixture = Join-Path $script:fx 'encoded.opus'
        Mock -ModuleName PwshMusicTools Get-OpusEncoder { [pscustomobject]@{ Name = 'opusenc'; Path = 'opusenc' } }
        Mock -ModuleName PwshMusicTools Invoke-OpusEncode {
            Copy-Item -LiteralPath $global:EncodeFixture -Destination $Output
            [pscustomobject]@{ ExitCode = 0; Output = '' }
        }
        Mock -ModuleName PwshMusicTools Test-ReencodeDecode { $null }
        Mock -ModuleName PwshMusicTools Test-RecycleBinSupported { $true }
        Mock -ModuleName PwshMusicTools Remove-ToRecycleBin { $global:Recycled.Add($LiteralPath); Remove-Item -LiteralPath $LiteralPath }
    }
    AfterEach { Remove-Variable Recycled, EncodeFixture -Scope Global -ErrorAction SilentlyContinue }

    It '-Replace recycles the damaged file and puts the new encode, with the damaged tags, in its place' {
        $c = New-Case
        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -Replace -Confirm:$false 6>$null)

        $r[0].Status     | Should -Be 'Done'
        $r[0].OutputFile | Should -Be $c.Damaged
        $global:Recycled | Should -Be @($c.Damaged)
        (Get-OpusTags $c.Damaged).TITLE   | Should -Be 'New Title'
        (Get-OpusTags $c.Damaged).ENCODER | Should -Be 'opusenc from opus-tools 0.2'
        $r[0].Tags | Should -Be 'damaged file'
        @(Get-ChildItem (Split-Path $c.Damaged) -Filter '*.reencode-*').Count | Should -Be 0
        Remove-TestDir -Path $c.Root
    }

    It '-OutputRoot mirrors the damaged path and leaves the damaged file alone' {
        $c = New-Case
        $out = Join-Path $c.Root 'fixed'
        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -OutputRoot $out -Confirm:$false 6>$null)

        $expected = Join-Path $out ($c.Damaged.Substring(3))
        $r[0].OutputFile | Should -Be $expected
        Test-Path -LiteralPath $expected | Should -BeTrue
        (Get-FileHash $c.Damaged).Hash | Should -Be $c.Before
        $global:Recycled.Count | Should -Be 0
        Remove-TestDir -Path $c.Root
    }

    It '-NextToSource writes beside the FLAC with the damaged file''s name' {
        $c = New-Case
        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -NextToSource -Confirm:$false 6>$null)
        $r[0].OutputFile | Should -Be (Join-Path (Split-Path $c.Source) '01 - Song.opus')
        Test-Path -LiteralPath $r[0].OutputFile | Should -BeTrue
        Remove-TestDir -Path $c.Root
    }

    It 'only processes rows with Reencode TRUE' {
        $c = New-Case -Reencode 'FALSE'
        $w = Invoke-TrackReencode -InputCsv $c.Csv -Replace -Confirm:$false 3>&1 6>$null | Out-String
        $w | Should -Match 'no row has Reencode set to TRUE'
        Should -Invoke -ModuleName PwshMusicTools Invoke-OpusEncode -Times 0
        Remove-TestDir -Path $c.Root
    }

    It 'skips an existing output file unless -Force, which recycles it' {
        $c = New-Case
        $target = Join-Path (Split-Path $c.Source) '01 - Song.opus'
        Set-Content -LiteralPath $target -Value 'old'
        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -NextToSource -Confirm:$false 6>$null)
        $r[0].Status | Should -Be 'Skipped'
        Get-Content -LiteralPath $target | Should -Be 'old'

        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -NextToSource -Force -Confirm:$false 6>$null)
        $r[0].Status     | Should -Be 'Done'
        $global:Recycled | Should -Be @($target)
        Remove-TestDir -Path $c.Root
    }

    It 'changes nothing under -WhatIf but still checks the tags' {
        $c = New-Case
        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -Replace -WhatIf 6>$null)
        $r[0].Status  | Should -Be 'WhatIf'
        $r[0].Bitrate | Should -Be 160
        $r[0].TagDifferences | Should -Match 'TITLE: Old Title -> New Title'
        Should -Invoke -ModuleName PwshMusicTools Invoke-OpusEncode -Times 0
        (Get-FileHash $c.Damaged).Hash | Should -Be $c.Before
        Remove-TestDir -Path $c.Root
    }

    It 'confirms once for the whole batch' {
        $c = New-Case
        Mock -ModuleName PwshMusicTools Confirm-ShouldProcess { $true }
        Invoke-TrackReencode -InputCsv $c.Csv -OutputRoot (Join-Path $c.Root 'fixed') 6>$null | Out-Null
        Should -Invoke -ModuleName PwshMusicTools Confirm-ShouldProcess -Times 1 -Exactly
        Remove-TestDir -Path $c.Root
    }

    It 'leaves the damaged file alone when the encoder fails' {
        $c = New-Case
        Mock -ModuleName PwshMusicTools Invoke-OpusEncode { [pscustomobject]@{ ExitCode = 1; Output = 'bad input' } }
        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -Replace -Confirm:$false 3>$null 6>$null)
        $r[0].Status | Should -Be 'Failed'
        $r[0].Detail | Should -Match 'encoder failed \(exit 1\): bad input'
        (Get-FileHash $c.Damaged).Hash | Should -Be $c.Before
        $global:Recycled.Count | Should -Be 0
        Remove-TestDir -Path $c.Root
    }

    It 'leaves the damaged file alone when the new file is the wrong length, and removes the temporary file' {
        $c = New-Case
        $global:EncodeFixture = Join-Path $script:fx 'encoded-short.opus'
        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -Replace -Confirm:$false 3>$null 6>$null)
        $r[0].Status | Should -Be 'Failed'
        $r[0].Detail | Should -Match 'differs from the source'
        (Get-FileHash $c.Damaged).Hash | Should -Be $c.Before
        @(Get-ChildItem (Split-Path $c.Damaged) -Filter '*.reencode-*').Count | Should -Be 0
        Remove-TestDir -Path $c.Root
    }

    It 'leaves the damaged file alone when the new file does not decode' {
        $c = New-Case
        Mock -ModuleName PwshMusicTools Test-ReencodeDecode { 'Error parsing the packet header' }
        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -Replace -Confirm:$false 3>$null 6>$null)
        $r[0].Status | Should -Be 'Failed'
        (Get-FileHash $c.Damaged).Hash | Should -Be $c.Before
        Remove-TestDir -Path $c.Root
    }

    It 'uses the source''s tags when the damaged file''s are not usable' {
        $c = New-Case -DamagedFixture 'bad-utf8.opus'
        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -OutputRoot (Join-Path $c.Root 'fixed') -Confirm:$false 6>$null)
        $r[0].Status | Should -Be 'Done'
        $r[0].Tags   | Should -Match "^source \(damaged file's tags not usable: TITLE is not valid UTF-8"
        (Get-OpusTags $r[0].OutputFile).TITLE | Should -Be 'Old Title'
        Remove-TestDir -Path $c.Root
    }

    It 'refuses to replace a file where there is no Recycle Bin' {
        $c = New-Case
        Mock -ModuleName PwshMusicTools Test-RecycleBinSupported { $false }
        $r = @(Invoke-TrackReencode -InputCsv $c.Csv -Replace -Confirm:$false 6>$null)
        $r[0].Status | Should -Be 'Failed'
        $r[0].Detail | Should -Match 'Recycle Bin is not available'
        Should -Invoke -ModuleName PwshMusicTools Invoke-OpusEncode -Times 0
        Remove-TestDir -Path $c.Root
    }

    It 'matches the damaged file''s bitrate unless -Bitrate is given' {
        $c = New-Case
        Invoke-TrackReencode -InputCsv $c.Csv -OutputRoot (Join-Path $c.Root 'a') -Confirm:$false 6>$null | Out-Null
        Should -Invoke -ModuleName PwshMusicTools Invoke-OpusEncode -ParameterFilter { $Bitrate -eq 160 } -Times 1 -Exactly
        Invoke-TrackReencode -InputCsv $c.Csv -OutputRoot (Join-Path $c.Root 'b') -Bitrate 96 -Confirm:$false 6>$null | Out-Null
        Should -Invoke -ModuleName PwshMusicTools Invoke-OpusEncode -ParameterFilter { $Bitrate -eq 96 } -Times 1 -Exactly
        Remove-TestDir -Path $c.Root
    }

    It 'stops before doing anything when Python with mutagen is missing' {
        $c = New-Case
        Mock -ModuleName PwshMusicTools Find-ReencodePython { throw 'Invoke-TrackReencode: needs Python 3 with mutagen' }
        { Invoke-TrackReencode -InputCsv $c.Csv -Replace -Confirm:$false 6>$null } | Should -Throw '*needs Python 3 with mutagen*'
        Should -Invoke -ModuleName PwshMusicTools Invoke-OpusEncode -Times 0
        Remove-TestDir -Path $c.Root
    }

    It 'rejects a CSV without the Find-SourceTrack columns' {
        $c = New-Case
        [pscustomobject]@{ Path = $c.Damaged } | Export-Csv -LiteralPath $c.Csv -NoTypeInformation
        { Invoke-TrackReencode -InputCsv $c.Csv -Replace -Confirm:$false } | Should -Throw '*needs the columns DamagedFile, SourceFile and Reencode*'
        Remove-TestDir -Path $c.Root
    }

    It 'writes a log CSV of the results' {
        $c = New-Case
        $log = Join-Path $c.Root 'log.csv'
        Invoke-TrackReencode -InputCsv $c.Csv -OutputRoot (Join-Path $c.Root 'fixed') -LogCsv $log -Confirm:$false 6>$null | Out-Null
        (@(Import-Csv -LiteralPath $log))[0].Status | Should -Be 'Done'
        Remove-TestDir -Path $c.Root
    }
}
