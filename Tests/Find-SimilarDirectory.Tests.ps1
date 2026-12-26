BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools

    # Stand-in for a DirectoryInfo from Get-ChildItem: only the name is used.
    function New-Fake {
        param([string]$Path, [bool]$Container = $true)
        [pscustomobject]@{ FullName = $Path; PSIsContainer = $Container }
    }
    function Find-One {
        param([string]$Source, [string[]]$Candidates, [hashtable]$Extra = @{})
        $r = @(Find-SimilarDirectory -FirstDir (New-Fake $Source) -SecondDir ($Candidates | ForEach-Object { New-Fake $_ }) @Extra)
        $r
    }
}

Describe 'Find-SimilarDirectory' {

    Context 'module surface' {
        It 'is exported by the module' {
            (Get-Command Find-SimilarDirectory -Module PwshMusicTools).Name | Should -Be 'Find-SimilarDirectory'
            (Get-Module PwshMusicTools).ExportedFunctions.Keys | Should -Contain 'Find-SimilarDirectory'
        }
        It 'does not export the private helpers' {
            (Get-Module PwshMusicTools).ExportedFunctions.Keys | Should -Not -Contain 'ConvertFrom-DirectoryName'
        }
    }

    Context 'the example shapes' {
        It 'matches "Artist - Album (stuff) [2026] [FLAC]" to "Artist\2026 Album" with a high score' {
            $r = Find-One 'C:\In\Some Band - Great Album (some other stuff) [2026] [FLAC]' @('D:\Lib\Some Band\2026 Great Album', 'D:\Lib\Other Band\2026 Different')
            $r[0].MatchPath | Should -Be 'D:\Lib\Some Band\2026 Great Album'
            $r[0].Score | Should -BeGreaterThan 0.9
            $r[0].YearMatch | Should -Be 'Same'
        }
        It 'works with the shapes swapped between the lists' {
            $r = Find-One 'C:\In\Some Band\2026 Great Album' @('D:\Lib\Some Band - Great Album [2026] [FLAC]')
            $r[0].Score | Should -BeGreaterThan 0.9
        }
        It 'takes the artist from the parent folder when the name has no Artist prefix' {
            $r = Find-One 'C:\In\Some Band\2026 Great Album' @('D:\Lib\Some Band\Great Album')
            $r[0].SourceArtist | Should -Be 'Some Band'
            $r[0].MatchArtist | Should -Be 'Some Band'
            $r[0].ArtistScore | Should -Be 1
        }
        It 'matches Album (Year) and Artist - Year - Album shapes' {
            $r = Find-One 'C:\In\Some Band - 2026 - Great Album' @('Great Album (2026)')
            $r[0].Score | Should -BeGreaterThan 0.85
            $r[0].SourceYear | Should -Be 2026
            $r[0].MatchYear | Should -Be 2026
        }
    }

    Context 'tags' {
        It 'strips format and edition tags without lowering the album score' {
            $r = Find-One 'C:\In\Band - Album [FLAC] [24bit 96kHz] (Deluxe Edition) [LP67]' @('D:\Lib\Band\Album')
            $r[0].AlbumScore | Should -Be 1
            $r[0].Reasons | Should -Match 'source has extra tags'
        }
        It 'keeps a meaningful parenthetical as optional text' {
            $title = 'Ride With Bob (A Tribute To Bob Wills And The Texas Playboys)'
            $with = Find-One "C:\In\Merle Haggard\1998 $title" @("D:\Lib\Merle Haggard\$title")
            $without = Find-One "C:\In\Merle Haggard\1998 $title" @('D:\Lib\Merle Haggard\Ride With Bob')
            $with[0].AlbumScore | Should -Be 1
            $without[0].AlbumScore | Should -Be 1
            $without[0].Score | Should -BeGreaterThan 0.9
        }
        It 'treats a year in brackets as the year, not a title word' {
            $r = Find-One 'C:\In\Band - Album [2026]' @('D:\Lib\Band\2026 Album')
            $r[0].YearMatch | Should -Be 'Same'
            $r[0].AlbumScore | Should -Be 1
        }
        It 'ignores the year inside a remaster tag' {
            $r = Find-One 'C:\In\Band\1999 Album [2011 Remaster]' @('D:\Lib\Band\1999 Album')
            $r[0].SourceYear | Should -Be 1999
            $r[0].YearMatch | Should -Be 'Same'
        }
    }

    Context 'year' {
        It 'reports a year off by one with a small bonus' {
            $r = Find-One 'C:\In\Band\2005 Album' @('D:\Lib\Band\2006 Album')
            $r[0].YearMatch | Should -Be 'OffByOne'
            $r[0].Reasons | Should -Match 'year off by one'
            $r[0].Score | Should -BeGreaterThan 0.95
        }
        It 'penalises a different year but still suggests the folder' {
            $r = Find-One 'C:\In\Band\2005 Album' @('D:\Lib\Band\2010 Album')
            $r[0].YearMatch | Should -Be 'Differs'
            $r[0].Score | Should -BeLessThan 0.9
            $r[0].Score | Should -BeGreaterThan 0.6
            $r[0].Reasons | Should -Match 'year differs'
        }
        It 'is neutral when a year is missing' {
            $r = Find-One 'C:\In\Band\Album' @('D:\Lib\Band\2005 Album')
            $r[0].YearMatch | Should -Be 'Unknown'
            $r[0].Score | Should -BeGreaterThan 0.95
        }
    }

    Context 'sequels and volumes' {
        BeforeAll {
            $script:alone = @(
                'E:\MP3\Weezer\2007 The Home Recordings Of Rivers Cuomo'
                'E:\MP3\Weezer\2008 Alone II The Home Recordings of Rivers Cuomo'
                'E:\MP3\Weezer\Alone III The Pinkerton Years'
            )
        }
        It 'never cross-pairs Alone, Alone II and Alone III' {
            $all = @('Alone The Home Recordings Of Rivers Cuomo', 'Alone II The Home Recordings of Rivers Cuomo', 'Alone III The Pinkerton Years') |
                ForEach-Object { New-Fake "C:\In\Weezer\$_" }
            $mp3 = @('Alone The Home Recordings Of Rivers Cuomo', 'Alone II The Home Recordings of Rivers Cuomo', 'Alone III The Pinkerton Years') |
                ForEach-Object { New-Fake "E:\MP3\Weezer\$_" }
            $r = @(Find-SimilarDirectory -FirstDir $all -SecondDir $mp3 -Top 3)
            foreach ($row in $r) {
                $sNum = if ($row.SourcePath -match 'Alone III') { 3 } elseif ($row.SourcePath -match 'Alone II') { 2 } else { 1 }
                $mNum = if ($row.MatchPath -match 'Alone III') { 3 } elseif ($row.MatchPath -match 'Alone II') { 2 } else { 1 }
                $sNum | Should -Be $mNum
            }
            $r.Count | Should -Be 3
        }
        It 'prefers the same-year album without the sequel marker (2007 Alone vs 2007 The Home Recordings)' {
            $r = Find-One 'C:\In\Weezer\2007 Alone The Home Recordings Of Rivers Cuomo' $script:alone -Extra @{ Threshold = 0.3 }
            $r[0].MatchPath | Should -Be 'E:\MP3\Weezer\2007 The Home Recordings Of Rivers Cuomo'
            $r[0].Reasons | Should -Match 'album name differs'
            $r[0].Score | Should -BeGreaterThan 0.6
        }
        It 'does not suggest the 2008 Alone II at the default threshold' {
            $r = Find-One 'C:\In\Weezer\2007 Alone The Home Recordings Of Rivers Cuomo' $script:alone
            ($r.MatchPath -contains 'E:\MP3\Weezer\2008 Alone II The Home Recordings of Rivers Cuomo') | Should -BeFalse
        }
        It 'caps a sequel-marker mismatch below the default threshold and says why' {
            $r = Find-One 'C:\In\Band\2005 Album III' @('D:\Lib\Band\2005 Album II') -Extra @{ Threshold = 0.1 }
            $r[0].Score | Should -BeLessThan 0.6
            $r[0].Reasons | Should -Match 'sequel marker differs'
        }
        It 'caps when only one side has a marker' {
            $r = Find-One 'C:\In\Band\Album II' @('D:\Lib\Band\Album') -Extra @{ Threshold = 0.1 }
            $r[0].Score | Should -BeLessThan 0.6
        }
        It 'treats "Vol. 2", "Volume 2", "Part 2" and a roman II alike' {
            foreach ($other in 'Album Volume 2', 'Album Part 2', 'Album II', 'Album 2') {
                $r = Find-One 'C:\In\Band\Album Vol. 2' @("D:\Lib\Band\$other") -Extra @{ Threshold = 0.1 }
                $r[0].Reasons | Should -Not -Match 'sequel marker'
            }
        }
        It 'caps Vol. 1 versus Vol. 2 and Disc 1 versus Disc 2' {
            (Find-One 'C:\In\Band\Hits Vol. 1' @('D:\Lib\Band\Hits Vol. 2') -Extra @{ Threshold = 0.1 })[0].Score | Should -BeLessThan 0.6
            (Find-One 'C:\In\Band\Album (Disc 1)' @('D:\Lib\Band\Album (Disc 2)') -Extra @{ Threshold = 0.1 })[0].Score | Should -BeLessThan 0.6
            (Find-One 'C:\In\Band\Album CD1' @('D:\Lib\Band\Album CD2') -Extra @{ Threshold = 0.1 })[0].Score | Should -BeLessThan 0.6
        }
        It 'does not read a year range as a sequel marker' {
            $r = Find-One 'C:\In\Johnny Cash\The Man In Black, 1963-1969, Plus' @('D:\Lib\Johnny Cash\Man In Black 1963-69 [Bear Family]')
            $r[0].Reasons | Should -Not -Match 'sequel marker'
            $r[0].Score | Should -BeGreaterThan 0.6
        }
        It 'sees a volume number inside a parenthetical (4-Track Era Volume 1 vs Volume 2)' {
            $c = @('D:\Lib\DJ Shadow\2007 The 4-Track Era (Volume 1 Best Of The Kmel Mixes (1991))', 'D:\Lib\DJ Shadow\2008 The 4-Track Era (Volume 2 Best Of The Remixes And Megamixes (1990-1992))')
            $r = Find-One 'C:\In\DJ Shadow\The 4-Track Era (Volume 2 - Best Of The Remixes And Megamixes (1990-1992))' $c
            $r.Count | Should -Be 1
            $r[0].MatchPath | Should -Be $c[1]
        }
        It 'ranks an exact name above one with extra unexplained words' {
            $r = Find-One 'C:\In\Nirvana\1993 In Utero (20th Anniversary Super Deluxe)' @('D:\Lib\Nirvana\1993 In Utero (Albini Mix)', 'D:\Lib\Nirvana\1993 In Utero [2013 Deluxe Edition]')
            $r[0].MatchPath | Should -Be 'D:\Lib\Nirvana\1993 In Utero [2013 Deluxe Edition]'
            $r[0].Ambiguous | Should -BeTrue
        }
        It 'matches equal volume markers' {
            $r = Find-One 'C:\In\Dylan\Bootleg Series, Vol. 11 The Basement Tapes Complete' @('D:\Lib\Bob Dylan\Bootleg Series Vol 11 The Basement Tapes Complete')
            $r[0].Score | Should -BeGreaterThan 0.8
        }
    }

    Context 'normalisation' {
        It 'ignores "&" versus "and", a leading "The", accents and punctuation' {
            $r = Find-One 'C:\In\The Beyoncé Band - Rock & Roll, Part One' @('D:\Lib\Beyonce Band\Rock and Roll Part One')
            $r[0].Score | Should -Be 1
        }
        It 'matches AC/DC, ACDC and Blink-182 with Blink 182' {
            (Find-One 'C:\In\ACDC\1980 Back In Black' @('D:\Lib\AC-DC\1980 Back In Black'))[0].ArtistScore | Should -Be 1
            (Find-One 'C:\In\Blink-182\1999 Enema Of The State' @('D:\Lib\Blink 182\1999 Enema Of The State'))[0].ArtistScore | Should -Be 1
        }
        It 'scores a shortened artist name well' {
            $r = Find-One 'C:\In\Bob Wills\1960 Album Title' @('D:\Lib\Bob Wills & His Texas Playboys\1960 Album Title')
            $r[0].Score | Should -BeGreaterThan 0.8
        }
        It 'is order tolerant for album words' {
            $r = Find-One 'C:\In\Band\Black Castle - A Day In Black And White' @('D:\Lib\Band\A Day In Black And White - Black Castle')
            $r[0].AlbumScore | Should -BeGreaterThan 0.9
        }
        It 'does not pair clearly different albums' {
            $r = Find-One 'C:\In\Band\2001 Secret South' @('D:\Lib\Band\2002 Folklore')
            $r.Count | Should -Be 0
        }
    }

    Context 'input handling' {
        It 'drops files with a verbose message instead of an error' {
            $files = @((New-Fake 'C:\In\Band\Album.flac' $false), (New-Fake 'C:\In\Band\2020 Album'))
            $r = @(Find-SimilarDirectory -FirstDir $files -SecondDir (New-Fake 'D:\Lib\Band\2020 Album') -Verbose 4>&1)
            ($r | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] } | ForEach-Object Message) -join "`n" | Should -Match 'ignored 1 file'
            @($r | Where-Object { $_ -isnot [System.Management.Automation.VerboseRecord] }).Count | Should -Be 1
        }
        It 'removes duplicate paths case-insensitively' {
            $a = @((New-Fake 'C:\In\Band\2020 Album'), (New-Fake 'c:\in\band\2020 album\'), 'C:\In\Band\2020 Album')
            $r = @(Find-SimilarDirectory -FirstDir $a -SecondDir @((New-Fake 'D:\Lib\Band\2020 Album'), (New-Fake 'd:\lib\band\2020 album')))
            $r.Count | Should -Be 1
        }
        It 'accepts strings as directory paths' {
            $r = @(Find-SimilarDirectory -FirstDir 'C:\In\Band\2020 Album' -SecondDir 'D:\Lib\Band\2020 Album')
            $r.Count | Should -Be 1
            $r[0].Score | Should -BeGreaterThan 0.95
        }
        It 'adds several lists together' {
            $d1 = @(New-Fake 'C:\In\Band A\2020 First')
            $d1 += @(New-Fake 'E:\More\Band B\2021 Second')
            $d2 = @(New-Fake 'D:\Lib\Band A\2020 First')
            $d2 += @(New-Fake 'D:\Lib\Band B\2021 Second')
            $r = @(Find-SimilarDirectory -FirstDir $d1 -SecondDir $d2)
            $r.Count | Should -Be 2
        }
        It 'accepts -FirstDir from the pipeline' {
            $r = @(@((New-Fake 'C:\In\Band A\2020 First'), (New-Fake 'C:\In\Band B\2021 Second')) |
                    Find-SimilarDirectory -SecondDir @((New-Fake 'D:\Lib\Band A\2020 First'), (New-Fake 'D:\Lib\Band B\2021 Second')))
            $r.Count | Should -Be 2
            $r[0].SourcePath | Should -Be 'C:\In\Band A\2020 First'
        }
        It 'works with real DirectoryInfo objects from Get-ChildItem (files are dropped)' {
            $root = New-TestDir
            try {
                New-Item -ItemType Directory -Path (Join-Path $root 'in\Band - Album [2020] [FLAC]') -Force | Out-Null
                New-EmptyFile -Dir (Join-Path $root 'in') -Name 'readme.txt' | Out-Null
                New-Item -ItemType Directory -Path (Join-Path $root 'lib\Band\2020 Album') -Force | Out-Null
                $r = @(Find-SimilarDirectory -FirstDir (Get-ChildItem (Join-Path $root 'in')) -SecondDir (Get-ChildItem (Join-Path $root 'lib') -Directory) -SecondDepth 1)
                $r.Count | Should -Be 1
                $r[0].MatchPath | Should -Be (Join-Path $root 'lib\Band\2020 Album')
            }
            finally { Remove-TestDir $root }
        }
    }

    Context 'options' {
        BeforeAll {
            $script:cands = @('D:\Lib\Band\2020 Album', 'D:\Lib\Band\2020 Album Live', 'D:\Lib\Band\2020 Albums', 'D:\Lib\Band\2020 The Album')
        }
        It '-Top limits the suggestions per source and ranks them from 1' {
            $r = Find-One 'C:\In\Band\2020 Album' $script:cands -Extra @{ Top = 2; Threshold = 0.3 }
            $r.Count | Should -Be 2
            (($r | ForEach-Object Rank) -join ',') | Should -Be '1,2'
            $r[0].Score | Should -BeGreaterOrEqual $r[1].Score
        }
        It 'returns 3 suggestions by default' {
            (Find-One 'C:\In\Band\2020 Album' $script:cands -Extra @{ Threshold = 0.3 }).Count | Should -Be 3
        }
        It '-Threshold filters low scores' {
            (Find-One 'C:\In\Band\2020 Album' $script:cands -Extra @{ Threshold = 0.99; Top = 10 }).Count | Should -Be 2
        }
        It '-IncludeUnmatched adds a blank row for a source without candidates' {
            $r = Find-One 'C:\In\Nobody\2001 Nothing Alike' @('D:\Lib\Band\2020 Album') -Extra @{ IncludeUnmatched = $true }
            $r.Count | Should -Be 1
            $r[0].MatchPath | Should -Be ''
            $r[0].Score | Should -Be 0
            $r[0].Rank | Should -Be 0
            $r[0].SourcePath | Should -Be 'C:\In\Nobody\2001 Nothing Alike'
        }
        It 'omits unmatched sources by default' {
            (Find-One 'C:\In\Nobody\2001 Nothing Alike' @('D:\Lib\Band\2020 Album')).Count | Should -Be 0
        }
        It '-SecondDepth looks inside the passed folders' {
            $root = New-TestDir
            try {
                New-Item -ItemType Directory -Path (Join-Path $root 'Lib\Band\2020 Album') -Force | Out-Null
                New-Item -ItemType Directory -Path (Join-Path $root 'Lib\Band\2020 Album\CD1') -Force | Out-Null
                $second = Get-ChildItem (Join-Path $root 'Lib') -Directory
                $none = @(Find-SimilarDirectory -FirstDir (New-Fake 'C:\In\Band - Album [2020]') -SecondDir $second)
                $one = @(Find-SimilarDirectory -FirstDir (New-Fake 'C:\In\Band - Album [2020]') -SecondDir $second -SecondDepth 1)
                $none.Count | Should -Be 0
                $one.Count | Should -Be 1
                $one[0].MatchPath | Should -Be (Join-Path $root 'Lib\Band\2020 Album')
            }
            finally { Remove-TestDir $root }
        }
        It '-FirstDepth looks inside the passed source folders' {
            $root = New-TestDir
            try {
                New-Item -ItemType Directory -Path (Join-Path $root 'In\Band\2020 Album') -Force | Out-Null
                $r = @(Find-SimilarDirectory -FirstDir (Get-ChildItem $root -Directory) -SecondDir (New-Fake 'D:\Lib\Band - Album [2020]') -FirstDepth 2)
                $r.SourcePath | Should -Contain (Join-Path $root 'In\Band\2020 Album')
            }
            finally { Remove-TestDir $root }
        }
        It 'rejects a depth above 3 and a threshold above 1' {
            { Find-SimilarDirectory -FirstDir 'a' -SecondDir 'b' -SecondDepth 4 } | Should -Throw
            { Find-SimilarDirectory -FirstDir 'a' -SecondDir 'b' -Threshold 1.5 } | Should -Throw
        }
    }

    Context 'ambiguity' {
        It 'sets Ambiguous when the top two candidates tie' {
            $r = Find-One 'C:\In\Band\2020 Album' @('D:\Lib\Band\2020 Album', 'E:\Other\Band\2020 Album')
            $r.Count | Should -Be 2
            $r.Ambiguous | Should -Not -Contain $false
        }
        It 'leaves Ambiguous false when one candidate clearly leads' {
            $r = Find-One 'C:\In\Band\2020 Album' @('D:\Lib\Band\2020 Album', 'D:\Lib\Band\2020 Album Of Doom')
            $r[0].Ambiguous | Should -BeFalse
        }
    }

    Context 'output shape' {
        It 'returns an object[] for zero, one and many results' {
            $zero = Find-SimilarDirectory -FirstDir (New-Fake 'C:\In\X\2000 Q') -SecondDir (New-Fake 'D:\L\Y\2001 Z')
            $one = Find-SimilarDirectory -FirstDir (New-Fake 'C:\In\Band\2020 Album') -SecondDir (New-Fake 'D:\Lib\Band\2020 Album')
            $many = Find-SimilarDirectory -FirstDir (New-Fake 'C:\In\Band\2020 Album') -SecondDir @((New-Fake 'D:\Lib\Band\2020 Album'), (New-Fake 'D:\Lib2\Band\2020 Album'))
            @($zero).Count | Should -Be 0
            @($one).Count | Should -Be 1
            @($many).Count | Should -Be 2
            (Get-Command Find-SimilarDirectory).OutputType.Type | Should -Contain ([object[]])
        }
        It 'returns the properties in the documented order, rounded to 3 places' {
            $r = @(Find-One 'C:\In\Band\2020 Album' @('D:\Lib\Band\2020 Album'))
            ($r[0].PSObject.Properties.Name) -join ',' | Should -Be 'SourcePath,MatchPath,Score,Rank,SourceArtist,SourceAlbum,SourceYear,MatchArtist,MatchAlbum,MatchYear,ArtistScore,AlbumScore,YearMatch,Reasons,Ambiguous'
            ([string]$r[0].Score).Length | Should -BeLessOrEqual 5
        }
        It 'sorts by SourcePath, then Rank' {
            $src = @((New-Fake 'C:\In\Band B\2021 Second'), (New-Fake 'C:\In\Band A\2020 First'))
            $dst = @((New-Fake 'D:\Lib\Band A\2020 First'), (New-Fake 'D:\Lib\Band A\2020 First (Live)'), (New-Fake 'D:\Lib\Band B\2021 Second'))
            $r = @(Find-SimilarDirectory -FirstDir $src -SecondDir $dst -Threshold 0.3)
            $r[0].SourcePath | Should -Be 'C:\In\Band A\2020 First'
            $r[-1].SourcePath | Should -Be 'C:\In\Band B\2021 Second'
            (($r | Where-Object SourcePath -eq 'C:\In\Band A\2020 First' | ForEach-Object Rank) -join ',') | Should -Be '1,2'
        }
        It 'accepts empty lists' {
            @(Find-SimilarDirectory -FirstDir @() -SecondDir @()).Count | Should -Be 0
        }
    }
}
