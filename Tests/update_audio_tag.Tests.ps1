# update_audio_tag.py --fix-ogg on real files. Tests\Fixtures\TagRename holds
# 60-second samples: dBpoweramp's output and the same file after a tag edit in
# Tag&Rename (damaged), and opusenc's output before and after the same kind of
# edit (fine). Needs Python 3 with mutagen; -Skip is evaluated at discovery.
BeforeDiscovery {
    $pyOk = $false
    try {
        $null = & python -c 'import mutagen' 2>&1
        $pyOk = $LASTEXITCODE -eq 0
    } catch { $pyOk = $false }
}

BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    $script:repo = Split-Path $PSScriptRoot -Parent
    $script:script = Join-Path $repo 'update_audio_tag.py'
    $script:checkOgg = Join-Path $repo 'check_ogg.py'
    $script:fixtures = Join-Path $PSScriptRoot 'Fixtures\TagRename'
    $script:damagedName = 'sample-60s-DBPowerAmpConversion-TagRename.opus'
    $script:originalName = 'sample-60s-DBPowerAmpConversion.opus'

    function Invoke-Script {
        param([string] $File, [string[]] $Arguments)
        $out = & python $File @Arguments 2>&1 | Out-String
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $out }
    }
    function Invoke-Python {
        # Runs a small Python snippet with arguments and returns its output.
        param([string] $Code, [string[]] $Arguments)
        $py = Join-Path ([IO.Path]::GetTempPath()) ('pmt-' + [guid]::NewGuid().ToString('N') + '.py')
        Set-Content -LiteralPath $py -Value $Code -Encoding utf8
        try { (& python $py @Arguments 2>&1 | Out-String).Trim() } finally { Remove-Item -LiteralPath $py }
    }
    function New-Work {
        $d = New-TestDir
        Copy-Item (Join-Path $script:fixtures '*.opus') $d
        $d
    }
    function Get-Hashes {
        param([string] $Dir)
        $h = @{}
        Get-ChildItem -LiteralPath $Dir -Filter *.opus | ForEach-Object { $h[$_.Name] = (Get-FileHash -LiteralPath $_.FullName).Hash }
        $h
    }
}

Describe 'update_audio_tag.py --fix-ogg: Tag&Rename tag page overrun' -Skip:(-not $pyOk) {

    BeforeEach { $script:work = New-Work }
    AfterEach { Remove-TestDir -Path $script:work }

    It 'finds the damaged sample only, and a preview writes nothing' {
        $before = Get-Hashes $work
        $r = Invoke-Script $script @($work, '--fix-ogg')

        $r.Output | Should -Match ([regex]::Escape($damagedName))
        $r.Output | Should -Match 'tag page at byte 47 has 1 bogus segment value\(s\) and overwrote the start of the next page \(Tag&Rename bug\)'
        $r.Output | Should -Match 'Would update: 1\.'
        (Get-Hashes $work).GetEnumerator() | ForEach-Object { $_.Value | Should -Be $before[$_.Key] }
    }

    It 'repairs it so the audio pages are identical to dBpoweramp''s file, keeping the new tags' {
        $r = Invoke-Script $script @($work, '--fix-ogg', '--apply')
        $r.Output | Should -Match 'Updated: 1\.'

        $cmp = Invoke-Python -Arguments (Join-Path $work $damagedName), (Join-Path $work $originalName) -Code @'
import sys
from mutagen.oggopus import OggOpus
fixed, orig = open(sys.argv[1], 'rb').read(), open(sys.argv[2], 'rb').read()
print('same-audio=%s lacing=%s title=%s length=%.2f' % (fixed[412:] == orig[355:], list(fixed[74:74 + fixed[73]]),
      OggOpus(sys.argv[1])['TITLE'][0], OggOpus(sys.argv[1]).info.length))
'@
        $cmp | Should -Be 'same-audio=True lacing=[255, 81] title=And another title! length=60.00'
    }

    It 'leaves a file that passes check_ogg.py, and a second run finds nothing' {
        Invoke-Script $script @($work, '--fix-ogg', '--apply') | Out-Null
        $c = Invoke-Script $checkOgg @($work)
        $c.ExitCode | Should -Be 0
        $c.Output   | Should -Match '4 OK, 0 with problems'
        (Invoke-Script $script @($work, '--fix-ogg')).Output | Should -Match 'Would update: 0\.'
    }

    It 'does not touch the files that are fine' {
        $before = Get-Hashes $work
        Invoke-Script $script @($work, '--fix-ogg', '--apply') | Out-Null
        $after = Get-Hashes $work
        foreach ($n in 'sample-60s-DBPowerAmpConversion.opus', 'sample-60s-OpusEnc.opus', 'sample-60s-OpusEnc-TagRename.opus') {
            $after[$n] | Should -Be $before[$n]
        }
        $after[$damagedName] | Should -Not -Be $before[$damagedName]
    }

    It 'refuses the repair when the next page''s checksum does not confirm it, and says to re-encode' {
        $f = Join-Path $work $damagedName
        $b = [IO.File]::ReadAllBytes($f); $b[5000] = $b[5000] -bxor 0xFF; [IO.File]::WriteAllBytes($f, $b)
        $before = (Get-FileHash $f).Hash

        $r = Invoke-Script $script @($f, '--fix-ogg', '--apply')
        $r.ExitCode | Should -Be 1
        $r.Output   | Should -Match "cannot be repaired: the next page's checksum does not match after restoring its first 1 byte\(s\)\. Re-encode this file\."
        (Get-FileHash $f).Hash | Should -Be $before
    }

    It 'refuses the repair when more of the next page was overwritten than can be restored' {
        $f = Join-Path $work $damagedName
        # Six bogus segment values instead of one: the tag page header grows by five bytes.
        $b = [IO.File]::ReadAllBytes($f)
        $new = [byte[]]($b[0..72] + [byte]8 + $b[74..76] + [byte[]](255, 255, 255, 255, 255) + $b[77..($b.Length - 1)])
        [IO.File]::WriteAllBytes($f, $new)
        $r = Invoke-Script $script @($f, '--fix-ogg', '--apply')
        $r.ExitCode | Should -Be 1
        $r.Output   | Should -Match '6 bogus segment values, more of the next page header was overwritten than can be restored'
    }
}

Describe 'update_audio_tag.py --fix-ogg: the same damage on the last of several tag pages' -Skip:(-not $pyOk) {

    BeforeEach { $script:work = New-TestDir }
    AfterEach { Remove-TestDir -Path $script:work }

    It 'restores the original file exactly, reading past the first 1 MB when the tags are that large' {
        $orig = Join-Path $work 'original.opus'
        $bad = Join-Path $work 'damaged.opus'
        # A valid file with a 1.2 MB picture (tags spanning many pages), then Tag&Rename's
        # two mistakes on its last tag page: one bogus 255 segment value, and the page
        # written one byte longer, over the 'O' of the next page.
        Invoke-Python -Arguments $orig, $bad -Code @'
import base64, os, struct, sys
from mutagen.ogg import OggPage
from mutagen.oggopus import OggOpus
from mutagen.flac import Picture
def page(seq, pkts, gp, **kw):
    p = OggPage(); p.serial = 5; p.sequence = seq; p.position = gp; p.packets = pkts
    for k, v in kw.items(): setattr(p, k, v)
    return p.write()
head = b'OpusHead' + bytes([1, 2]) + struct.pack('<HIhB', 312, 48000, 0, 0)
tags = b'OpusTags' + struct.pack('<I', 1) + b'x' + struct.pack('<I', 0)
audio = [b'\xfc' + b'\x01' * 200] * 100
open(sys.argv[1], 'wb').write(page(0, [head], 0, first=True) + page(1, [tags], 0) +
                              page(2, audio[:50], 312 + 48000) + page(3, audio[50:], 312 + 96000, last=True))
f = OggOpus(sys.argv[1]); pic = Picture(); pic.type = 3; pic.mime = 'image/jpeg'
pic.data = b'\xff\xd8\xff' + os.urandom(1200 * 1024)
f['TITLE'] = 'Song'; f['METADATA_BLOCK_PICTURE'] = [base64.b64encode(pic.write()).decode('ascii')]; f.save()
d = open(sys.argv[1], 'rb').read()
pos = 27 + d[26] + sum(d[27:27 + d[26]])
while True:
    n = d[pos + 26]; lac = d[pos + 27:pos + 27 + n]
    if any(L < 255 for L in lac): break
    pos += 27 + n + sum(lac)
end = pos + 27 + n + sum(lac)
bad = d[:pos + 26] + bytes([n + 1]) + lac + b'\xff' + d[pos + 27 + n:end] + d[end + 1:]
open(sys.argv[2], 'wb').write(bad)
print(pos)
'@ | Out-Null
        (Get-Item $orig).Length | Should -BeGreaterThan (1.2MB)
        (Invoke-Script $checkOgg @($bad)).ExitCode | Should -Be 1

        $r = Invoke-Script $script @($bad, '--fix-ogg', '--apply')
        $r.Output | Should -Match 'Updated: 1\.'
        (Get-FileHash $bad).Hash | Should -Be (Get-FileHash $orig).Hash
    }
}

Describe 'update_audio_tag.py --fix-ogg: files that must be left alone or other damage' -Skip:(-not $pyOk) {

    BeforeEach { $script:work = New-TestDir }
    AfterEach { Remove-TestDir -Path $script:work }

    It 'leaves a file whose audio legitimately shares the tag page' {
        $f = Join-Path $work 'shared.opus'
        Invoke-Python -Arguments $f -Code @'
import struct, sys
from mutagen.ogg import OggPage
def page(seq, pkts, gp, **kw):
    p = OggPage(); p.serial = 5; p.sequence = seq; p.position = gp; p.packets = pkts
    for k, v in kw.items(): setattr(p, k, v)
    return p.write()
head = b'OpusHead' + bytes([1, 2]) + struct.pack('<HIhB', 312, 48000, 0, 0)
v = b'x'; tags = b'OpusTags' + struct.pack('<I', 1) + v + struct.pack('<I', 0)
audio = [b'\xfc' + b'\x01' * 200] * 60
open(sys.argv[1], 'wb').write(page(0, [head], 0, first=True) + page(1, [tags] + audio[:5], 312 + 4800) +
                              page(2, audio[5:], 312 + 60 * 960, last=True))
'@ | Out-Null
        $before = (Get-FileHash $f).Hash
        $r = Invoke-Script $script @($f, '--fix-ogg', '--apply')
        $r.Output | Should -Match 'Updated: 0\.'
        (Get-FileHash $f).Hash | Should -Be $before
    }

    It 'still repairs a tag page TagLib# wrote without its end-of-packet segment' {
        $f = Join-Path $work 'taglib.opus'
        Invoke-Python -Arguments $f -Code @'
import struct, sys
from mutagen.ogg import OggPage
def page(seq, pkts, gp, **kw):
    p = OggPage(); p.serial = 5; p.sequence = seq; p.position = gp; p.packets = pkts
    for k, v in kw.items(): setattr(p, k, v)
    return p.write()
head = b'OpusHead' + bytes([1, 2]) + struct.pack('<HIhB', 312, 48000, 0, 0)
v = b'x'; base = b'OpusTags' + struct.pack('<I', 1) + v + struct.pack('<I', 1)
c = b'TITLE=' + b'y' * (255 - len(base) - 4 - 6)
tags = base + struct.pack('<I', len(c)) + c          # exactly 255 bytes
audio = [b'\xfc' + b'\x01' * 200] * 50
open(sys.argv[1], 'wb').write(page(0, [head], 0, first=True) + page(1, [tags], 0, complete=False) +
                              page(2, audio, 312 + 48000, last=True))
'@ | Out-Null
        $r = Invoke-Script $script @($f, '--fix-ogg', '--apply')
        $r.Output | Should -Match 'missing its end-of-packet segment'
        (Invoke-Script $checkOgg @($f)).ExitCode | Should -Be 0
    }
}
