BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools

    $script:titlesA = 'Hit Parade of Love', 'Sophronie', 'Ocean of Diamonds', 'Before the Sun Goes Down', 'Rock Hearts',
                      'Night', 'Widow Maker', 'Tennessee', 'You''ll Be a Lost Ball', 'Hold Whatcha Got'
    $script:titlesB = 'Alpha Song', 'Bravo Tune', 'Charlie Waltz', 'Delta Blues', 'Echo Valley', 'Foxtrot Reel'

    # A check_ogg.py style report: one row per problem.
    function Write-Report {
        param([string] $Path, [string[]] $File)
        $rows = foreach ($f in $File) {
            [pscustomobject]@{ Path = $f; MadeBy = 'libopus 1.3'; Problem = 'orphaned-data'; Detail = 'x' }
            [pscustomobject]@{ Path = $f; MadeBy = 'libopus 1.3'; Problem = 'missing-audio'; Detail = 'y' }
        }
        $rows | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
    }
}

Describe 'Find-SourceTrack' {

    BeforeEach {
        $script:root = New-TestDir
        $script:bad = Join-Path $root 'Unsorted MP3\00 Genres\Bluegrass\Jimmy Martin\Jimmy Martin and the Sunny Mountain Boys'
        $script:src = Join-Path $root 'IncomingLossless'
        # Damaged tree: flat, disc-prefixed numbering (1xx = disc 1, 2xx = disc 2).
        for ($i = 0; $i -lt 5; $i++) { New-EmptyFile -Dir $bad -Name ('1{0:00} - {1}.opus' -f ($i + 1), $titlesA[$i]) | Out-Null }
        for ($i = 5; $i -lt 10; $i++) { New-EmptyFile -Dir $bad -Name ('2{0:00} - {1}.opus' -f ($i - 4), $titlesA[$i]) | Out-Null }
        # Source tree: artist\year album\CD1, CD2; slightly different names and spacing.
        $srcAlbum = Join-Path $src 'Jimmy Martin\1999 Jimmy Martin & The Sunny Mountain Boys'
        for ($i = 0; $i -lt 5; $i++) { New-EmptyFile -Dir (Join-Path $srcAlbum 'CD1') -Name ('{0:00} {1}.flac' -f ($i + 1), $titlesA[$i]) | Out-Null }
        for ($i = 5; $i -lt 10; $i++) {
            $t = if ($i -eq 8) { 'You''ll Be A Lost Ball (Remastered)' } else { $titlesA[$i] }
            New-EmptyFile -Dir (Join-Path $srcAlbum 'CD2') -Name ('{0:00} {1}.flac' -f ($i - 4), $t) | Out-Null
        }
        # Lossy copies next to the FLACs must be ignored.
        New-EmptyFile -Dir (Join-Path $srcAlbum 'CD1') -Name '01 Hit Parade of Love.mp3' | Out-Null
        $script:srcAlbum = $srcAlbum
        $script:damaged1 = Join-Path $bad '204 - You''ll Be a Lost Ball.opus'
        $script:damaged2 = Join-Path $bad '104 - Before the Sun Goes Down.opus'
    }

    AfterEach { Remove-TestDir -Path $script:root }

    Context 'matching' {

        It 'finds the FLAC by disc and track number across different layouts and names' {
            $r = @(Find-SourceTrack -Path $damaged1, $damaged2 -SourceDirectory $src 6>$null)

            $r.Count | Should -Be 2
            $r[0].SourceFile | Should -Be (Join-Path $srcAlbum 'CD2\04 You''ll Be A Lost Ball (Remastered).flac')
            $r[1].SourceFile | Should -Be (Join-Path $srcAlbum 'CD1\04 Before the Sun Goes Down.flac')
            $r | ForEach-Object { $_.MatchedBy | Should -Be 'track number' }
            $r | ForEach-Object { $_.Confidence | Should -Be 'High' }
            $r | ForEach-Object { $_.Reencode | Should -Be 'TRUE' }
            $r[0].SourceAlbum | Should -Be $srcAlbum
        }

        It 'scores an identical title 1, and one equal only after normalising 0.99' {
            $r = @(Find-SourceTrack -Path $damaged1, $damaged2 -SourceDirectory $src 6>$null)
            $r[1].TitleSimilarity | Should -Be 1
            $r[0].TitleSimilarity | Should -Be 0.99
        }

        It 'falls back to the title when the track numbers do not line up, and asks for a review' {
            # A source edition with a bonus track inserted at the start: every number shifts by one.
            $shift = Join-Path $root 'Shifted\Some Artist\Album B'
            New-EmptyFile -Dir $shift -Name '01 Bonus Intro.flac' | Out-Null
            for ($i = 0; $i -lt $titlesB.Count; $i++) { New-EmptyFile -Dir $shift -Name ('{0:00} {1}.flac' -f ($i + 2), $titlesB[$i]) | Out-Null }
            $badB = Join-Path $root 'Bad\Some Artist\Album B'
            for ($i = 0; $i -lt $titlesB.Count; $i++) { New-EmptyFile -Dir $badB -Name ('{0:00} - {1}.opus' -f ($i + 1), $titlesB[$i]) | Out-Null }

            $r = @(Find-SourceTrack -Path (Join-Path $badB '03 - Charlie Waltz.opus') -SourceDirectory (Join-Path $root 'Shifted') 6>$null)

            $r[0].SourceFile | Should -Be (Join-Path $shift '04 Charlie Waltz.flac')
            $r[0].MatchedBy  | Should -Be 'title'
            $r[0].Confidence | Should -Be 'Review'
            $r[0].Reencode   | Should -Be 'FALSE'
            $r[0].Reasons    | Should -Match 'track number differs \(3 vs 4\)'
            $r[0].Reasons    | Should -Match "track 3 there is '03 Bravo Tune.flac'"
        }

        It 'reports no match when the album is not in the source tree' {
            $other = Join-Path $root 'Bad\Nobody\Unknown Album'
            New-EmptyFile -Dir $other -Name '01 - Nothing Like This.opus' | Out-Null
            $r = @(Find-SourceTrack -Path (Join-Path $other '01 - Nothing Like This.opus') -SourceDirectory $src 6>$null)

            $r[0].SourceFile | Should -Be ''
            $r[0].Confidence | Should -Be 'None'
            $r[0].Reasons    | Should -Match 'no matching album found'
        }

        It 'asks for a review when the same album exists twice in the source trees' {
            $copy = Join-Path $root 'Lossless2\Jimmy Martin\Jimmy Martin and the Sunny Mountain Boys'
            for ($i = 0; $i -lt 10; $i++) { New-EmptyFile -Dir $copy -Name ('{0}{1:00} {2}.flac' -f $(if ($i -lt 5) { 1 } else { 2 }), (($i % 5) + 1), $titlesA[$i]) | Out-Null }

            $r = @(Find-SourceTrack -Path $damaged2 -SourceDirectory $src, (Join-Path $root 'Lossless2') 6>$null)
            $r[0].Confidence | Should -Be 'Review'
            $r[0].Reasons    | Should -Match 'several candidates with close scores'
        }

        It 'flags two damaged files that matched the same source file' {
            New-EmptyFile -Dir $bad -Name '104 - Before the Sun Goes Down (copy).opus' | Out-Null
            $r = @(Find-SourceTrack -Path $damaged2, (Join-Path $bad '104 - Before the Sun Goes Down (copy).opus') -SourceDirectory $src 6>$null)

            $r | ForEach-Object { $_.Confidence | Should -Be 'Review' }
            $r[0].Reasons | Should -Match 'source file also matched to: 104 - Before the Sun Goes Down \(copy\)\.opus'
        }

        It 'still matches a damaged file that is no longer on disk, and says so' {
            Remove-Item -LiteralPath $damaged1
            $r = @(Find-SourceTrack -Path $damaged1 -SourceDirectory $src 6>$null)
            $r[0].SourceFile | Should -Be (Join-Path $srcAlbum 'CD2\04 You''ll Be A Lost Ball (Remastered).flac')
            $r[0].Reasons    | Should -Match 'damaged file not found on disk'
        }

        It 'ignores other formats next to the FLACs by default' {
            $r = @(Find-SourceTrack -Path (Join-Path $bad '101 - Hit Parade of Love.opus') -SourceDirectory $src 6>$null)
            $r[0].SourceFile | Should -Be (Join-Path $srcAlbum 'CD1\01 Hit Parade of Love.flac')
        }

        It 'matches other extensions with -Extension' {
            $mp3 = Join-Path $root 'MP3\Jimmy Martin\Jimmy Martin and the Sunny Mountain Boys'
            for ($i = 0; $i -lt 10; $i++) { New-EmptyFile -Dir $mp3 -Name ('{0}{1:00} {2}.mp3' -f $(if ($i -lt 5) { 1 } else { 2 }), (($i % 5) + 1), $titlesA[$i]) | Out-Null }
            $r = @(Find-SourceTrack -Path $damaged2 -SourceDirectory (Join-Path $root 'MP3') -Extension '.mp3' 6>$null)
            $r[0].SourceFile | Should -Be (Join-Path $mp3 '104 Before the Sun Goes Down.mp3')
        }
    }

    Context 'input and output' {

        It 'reads a check_ogg.py report, matching each file once and collecting its problems' {
            $csv = Join-Path $root 'ogg-report.csv'
            Write-Report -Path $csv -File $damaged1, $damaged2

            $r = @(Find-SourceTrack -InputCsv $csv -SourceDirectory $src 6>$null)
            $r.Count       | Should -Be 2
            $r[0].Problems | Should -Be 'orphaned-data; missing-audio'
        }

        It 'accepts files from the pipeline' {
            $r = @(Get-Item -LiteralPath $damaged1, $damaged2 | Find-SourceTrack -SourceDirectory $src 6>$null)
            $r.Count | Should -Be 2
        }

        It 'works from an offline listing of the source tree' {
            $listing = Join-Path $root 'listing.csv'
            Get-ChildItem -LiteralPath $src -Recurse | Select-Object Name, FullName, Directory, Length |
                Export-Csv -LiteralPath $listing -NoTypeInformation -Encoding UTF8
            $r = @(Find-SourceTrack -Path $damaged2 -SourceListing $listing 6>$null)
            $r[0].SourceFile | Should -Be (Join-Path $srcAlbum 'CD1\04 Before the Sun Goes Down.flac')
        }

        It 'writes the review CSV as UTF-8 with a BOM, with TitleSimilarity last' {
            $out = Join-Path $root 'sources.csv'
            Find-SourceTrack -Path $damaged1 -SourceDirectory $src -OutputCsv $out 6>$null | Out-Null

            [IO.File]::ReadAllBytes($out)[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
            $rows = @(Import-Csv -LiteralPath $out)
            $rows[0].SourceFile | Should -Be (Join-Path $srcAlbum 'CD2\04 You''ll Be A Lost Ball (Remastered).flac')
            @($rows[0].PSObject.Properties.Name)[-1] | Should -Be 'TitleSimilarity'
        }

        It 'writes nothing under -WhatIf but still returns the rows' {
            $out = Join-Path $root 'sources.csv'
            $r = @(Find-SourceTrack -Path $damaged1 -SourceDirectory $src -OutputCsv $out -WhatIf 6>$null)
            $r.Count | Should -Be 1
            Test-Path $out | Should -BeFalse
        }

        It 'needs exactly one of -SourceDirectory and -SourceListing' {
            { Find-SourceTrack -Path $damaged1 } | Should -Throw '*either -SourceDirectory or -SourceListing*'
            { Find-SourceTrack -Path $damaged1 -SourceDirectory $src -SourceListing 'x.csv' } | Should -Throw '*either*'
        }

        It 'rejects a report without a Path or FullName column' {
            $csv = Join-Path $root 'bad.csv'
            [pscustomobject]@{ File = $damaged1 } | Export-Csv -LiteralPath $csv -NoTypeInformation
            { Find-SourceTrack -InputCsv $csv -SourceDirectory $src } | Should -Throw '*Path or FullName column*'
        }

        It 'warns when no damaged files are given' {
            $w = Find-SourceTrack -SourceDirectory $src 3>&1 6>$null | Out-String
            $w | Should -Match 'no damaged files given'
        }
    }
}

Describe 'Find-TrackInAlbum' {

    It 'accepts any same-numbered track with -MinTitleSimilarity 0' {
        $album = [pscustomobject]@{ Tracks = [pscustomobject]@{
            Disc = [int[]](1, 1); Track = [int[]](1, 2); Title = [string[]]('intro', 'other song'); Key = [string[]]('intro', 'othersong')
            File = [string[]]('C:\x\01 Intro.flac', 'C:\x\02 Other Song.flac') } }
        $m = InModuleScope PwshMusicTools -Parameters @{ A = $album } {
            param($A) Find-TrackInAlbum -Disc 1 -Track 2 -Title 'completely different' -RawTitle 'Completely Different' -Album $A -MinTitleSimilarity 0
        }
        $m.Index | Should -Be 1
        $m.How   | Should -Be 'track number'
    }

    It 'rejects a same-numbered track with a different title by default' {
        $album = [pscustomobject]@{ Tracks = [pscustomobject]@{
            Disc = [int[]](1); Track = [int[]](2); Title = [string[]]('other song'); Key = [string[]]('othersong')
            File = [string[]]('C:\x\02 Other Song.flac') } }
        $m = InModuleScope PwshMusicTools -Parameters @{ A = $album } {
            param($A) Find-TrackInAlbum -Disc 1 -Track 2 -Title 'completely different' -RawTitle 'Completely Different' -Album $A
        }
        $m.Index | Should -Be -1
        $m.Note  | Should -Match "track 2 there is '02 Other Song.flac'"
    }
}
