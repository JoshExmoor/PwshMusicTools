BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools

    # Writes a Name/FullName/Directory/Length listing for fake Windows paths.
    # -Files are paths relative to -Root. Directory rows come first, shallowest
    # first, so the first row is a child of the root (as in real listings).
    function New-TestListing {
        param([string]$Path, [string]$Root, [string[]]$Files)
        $dirs = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($f in $Files) {
            $parts = $f -split '\\'
            for ($i = 1; $i -lt $parts.Count; $i++) { [void]$dirs.Add(($parts[0..($i - 1)] -join '\')) }
        }
        $rows = foreach ($d in ($dirs | Sort-Object { ($_ -split '\\').Count }, { $_ })) {
            [pscustomobject]@{ Name = ($d -split '\\')[-1]; FullName = "$Root\$d"; Directory = $null; Length = $null }
        }
        $rows += foreach ($f in $Files) {
            [pscustomobject]@{
                Name = ($f -split '\\')[-1]; FullName = "$Root\$f"
                Directory = "$Root\" + (($f -split '\\')[0..(($f -split '\\').Count - 2)] -join '\'); Length = 1
            }
        }
        $rows | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
    }
    function New-Album {
        param([string]$Dir, [string[]]$Titles, [string]$Ext = 'mp3', [switch]$Prefixed, [int]$Start = 1)
        $n = $Start
        foreach ($t in $Titles) {
            $num = if ($Prefixed) { 100 + $n } else { $n.ToString('00') }
            "$Dir\$num - $t.$Ext"
            $n++
        }
    }
}

Describe 'Find-AlbumMatch' {
    BeforeAll {
        $script:td = New-TestDir
        $alone = 'Ooh', 'The World We Love So Much', 'Lover Man', 'Fall Together'
        $alone2 = 'Blast Off', 'Dude We''re Gonna Ride', 'Buddy Holly Live', 'Relax'
        $src = @()
        $src += New-Album 'Rivers Cuomo\2007 Alone The Home Recordings Of Rivers Cuomo' $alone flac
        $src += New-Album 'Rivers Cuomo\2008 Alone II - The Home Recordings Of Rivers Cuomo' $alone2 flac
        $src += New-Album 'Bob Wills\Greatest Hits' ('San Antonio Rose', 'Faded Love', 'Steel Guitar Rag', 'Maiden''s Prayer') flac
        $src += New-Album 'ACDC\Back In Black' ('Hells Bells', 'Shoot To Thrill', 'Rock And Roll Ain''t Noise Pollution', 'Givin The Dog A Bone') flac
        $src += New-Album 'ABBA\2008 The Albums' ('Ring Ring', 'Waterloo', 'SOS', 'Mamma Mia') flac -Prefixed
        $src += 'Bob Dylan\Basement Tapes\101 - Odds And Ends.flac', 'Bob Dylan\Basement Tapes\102 - Orange Juice Blues.flac', 'Bob Dylan\Basement Tapes\103 - Million Dollar Bash.flac',
            'Bob Dylan\Basement Tapes\201 - Yea Heavy And A Bottle Of Bread.flac', 'Bob Dylan\Basement Tapes\202 - Tiny Montgomery.flac', 'Bob Dylan\Basement Tapes\203 - Quinn The Eskimo.flac'
        $src += New-Album 'Eve\Truncated' ('Who You Callin'' B', 'Moonlight Drive', 'Satellite Of Love', 'Paper Planes') flac -Start 9
        $src += New-Album 'Foo Artist\2005 Foo Album' ('Alpha Song', 'Bravo Song', 'Charlie Song', 'Delta Song', 'Echo Song') flac
        $src += New-Album 'Nobody\Lonely Planet' ('Intro', 'Zebra Crossing', 'Yellow Submarine X', 'Xylophone Tales', 'Walrus Dreams') flac
        $src += New-Album 'Ghost\Unknown Record' ('Qqqq Wwww', 'Eeee Rrrr', 'Tttt Yyyy') flac
        $src += New-Album 'Beyoncé\Lemonade' ('Pray You Catch Me', 'Hold Up', 'Sorry') flac
        $src += New-Album 'Kendrick\2016 Sweet Dreams' ('Alphabet Soup', 'Bananas Foster', 'Cherry Pie') flac
        New-TestListing (Join-Path $td 'src.csv') 'C:\Src' $src

        $dst = @()
        $dst += New-Album 'Rock\Rivers Cuomo\2007 The Home Recordings Of Rivers Cuomo' $alone
        $dst += New-Album 'Rock\Rivers Cuomo\2008 Alone II The Home Recordings of Rivers Cuomo' $alone2
        $dst += New-Album 'Country\Bob Wills & His Texas Playboys\Greatest Hits' ('San Antonio Rose', 'Faded Love', 'Steel Guitar Rag', 'Maiden''s Prayer')
        $dst += New-Album 'Rock\AC_DC\Back In Black' ('Hells Bells', 'Shoot To Thrill', 'Rock And Roll Ain''t Noise Pollution', 'Givin The Dog A Bone')
        $dst += New-Album 'Pop\ABBA\The Albums' ('Ring Ring', 'Waterloo', 'SOS', 'Mamma Mia')
        $dst += New-Album 'Folk\Bob Dylan\Basement Tapes\Volume 1' ('Odds And Ends', 'Orange Juice Blues', 'Million Dollar Bash')
        $dst += New-Album 'Folk\Bob Dylan\Basement Tapes\Volume 2' ('Yea Heavy And A Bottle Of Bread', 'Tiny Montgomery', 'Quinn The Eskimo')
        $dst += New-Album 'Rock\Eve\Truncated' ('Who You Callin'' Bitch', 'Moonlight Drive', 'Satellite Of Love', 'Paper Planes') -Start 9
        $dst += New-Album 'Rock\Foo Artist\Foo Album' ('Alpha Song', 'Bravo Song', 'Charlie Song', 'Delta Song', 'Echo Song', 'Foxtrot Song')
        $dst += New-Album 'Misc\Other One\First Mix' ('Intro', 'Aaa One', 'Aab Two', 'Aac Three')
        $dst += New-Album 'Misc\Other Two\Second Mix' ('Intro', 'Baa One', 'Bab Two', 'Bac Three')
        $dst += New-Album 'Misc\Other Three\Third Mix' ('Intro', 'Caa One', 'Cab Two', 'Cac Three')
        $dst += New-Album 'Pop\Beyonce\Lemonade' ('Pray You Catch Me', 'Hold Up', 'Sorry')
        $dst += New-Album 'Pop\Kendrick\2016 Sweet Dreams' ('Alphabet Soup Live', 'Bananas Foster Live', 'Cherry Pie Live')
        New-TestListing (Join-Path $td 'dst.csv') 'C:\Dst' $dst

        $script:out = Join-Path $td 'out.csv'
        $script:rows = @(Find-AlbumMatch -SourceListing (Join-Path $td 'src.csv') -DestinationListing (Join-Path $td 'dst.csv') -OutputCsv $out)
        function script:RowsFor($leafLike) { @($script:rows | Where-Object { $_.SourceDirectory -like "*$leafLike" }) }
    }
    AfterAll { Remove-TestDir $td }

    It 'matches Alone and Alone II to their own albums at High and never to each other' {
        $a = RowsFor '2007 Alone The Home Recordings Of Rivers Cuomo'
        $b = RowsFor '2008 Alone II - The Home Recordings Of Rivers Cuomo'
        $a[0].PossibleMatch | Should -Be 'C:\Dst\Rock\Rivers Cuomo\2007 The Home Recordings Of Rivers Cuomo'
        $a[0].Confidence | Should -Be 'High'
        $b[0].PossibleMatch | Should -Be 'C:\Dst\Rock\Rivers Cuomo\2008 Alone II The Home Recordings of Rivers Cuomo'
        $b[0].Confidence | Should -Be 'High'
        ($a.PossibleMatch -join '|') | Should -Not -BeLike '*Alone II*'
        ($b.PossibleMatch -join '|') | Should -Not -BeLike '*2007 The Home*'
    }

    It 'matches artist aliases through a Genre level' {
        $bw = RowsFor 'Bob Wills\Greatest Hits'
        $bw[0].PossibleMatch | Should -Be 'C:\Dst\Country\Bob Wills & His Texas Playboys\Greatest Hits'
        $bw[0].Confidence | Should -Be 'High'
        $bw[0].Reasons | Should -Not -BeLike '*artist name differs*'
        $ac = RowsFor 'ACDC\Back In Black'
        $ac[0].PossibleMatch | Should -Be 'C:\Dst\Rock\AC_DC\Back In Black'
        $ac[0].Reasons | Should -Not -BeLike '*artist name differs*'
    }

    It 'flags disc-prefixed numbering on the source only' {
        $r = (RowsFor '2008 The Albums')[0]
        $r.PossibleMatch | Should -Be 'C:\Dst\Pop\ABBA\The Albums'
        $r.Confidence | Should -Be 'High'
        $r.Reasons | Should -BeLike '*disc-prefixed numbering on source only (e.g. 101 vs 01)*'
        $r.Reasons | Should -BeLike '*leading year on source only*'
    }

    It 'pairs a flat 1xx/2xx source with a match split into Volume folders' {
        $r = (RowsFor 'Bob Dylan\Basement Tapes')[0]
        $r.PossibleMatch | Should -BeLike 'C:\Dst\Folk\Bob Dylan\Basement Tapes'
        $r.MatchTrackCount | Should -Be 6
        $r.MatchedTracks | Should -Be 6
        $r.Reasons | Should -BeLike '*match is split into disc/Volume subfolders*'
        $r.Reasons | Should -BeLike '*sync across disc subfolders is not supported*'
    }

    It 'counts a truncated title through the candidate-only fuzzy rule' {
        $r = (RowsFor 'Eve\Truncated')[0]
        $r.MatchedTracks | Should -Be 4
        $r.Reasons | Should -BeLike '*some titles differ (1)*'
        $r.Confidence | Should -Be 'High'
    }

    It 'reports a year on one side only and different file counts' {
        $r = (RowsFor '2005 Foo Album')[0]
        $r.PossibleMatch | Should -Be 'C:\Dst\Rock\Foo Artist\Foo Album'
        $r.Reasons | Should -BeLike '*leading year on source only*'
        $r.Reasons | Should -BeLike '*different file counts (src 5, match 6)*'
        $r.Reasons | Should -BeLike '*only some tracks match (source is a subset)*'
    }

    It 'finds a same-named album by the same artist even when no title matches exactly' {
        $r = (RowsFor 'Kendrick\2016 Sweet Dreams')[0]
        $r.PossibleMatch | Should -Be 'C:\Dst\Pop\Kendrick\2016 Sweet Dreams'
        $r.MatchedTracks | Should -Be 3
        $r.Confidence | Should -Be 'Review'
        $r.Reasons | Should -BeLike '*some titles differ (3)*'
    }

    It 'never proposes a match from a common title alone' {
        $rows = RowsFor 'Lonely Planet'
        $rows.Count | Should -Be 1
        $rows[0].PossibleMatch | Should -Be ''
    }

    It 'gives a source with no candidate one blank row' {
        $r = RowsFor 'Unknown Record'
        $r.Count | Should -Be 1
        $r[0].PossibleMatch | Should -Be ''
        $r[0].Confidence | Should -Be 'None'
        $r[0].Reasons | Should -Be 'no candidate above minimum score'
        $r[0].Score | Should -Be 0
    }

    It 'sorts High before None and keeps each source together' {
        $conf = @($rows | Where-Object Rank -eq 1 | ForEach-Object Confidence)
        $conf[-1] | Should -Be 'None'
        $conf[0] | Should -Be 'High'
        $dirs = @($rows.SourceDirectory)
        $firstIdx = @{}
        for ($i = 0; $i -lt $dirs.Count; $i++) {
            if ($firstIdx.ContainsKey($dirs[$i])) { $dirs[$i - 1] | Should -Be $dirs[$i] }
            else { $firstIdx[$dirs[$i]] = $i }
        }
    }

    Context 'several source listings' {
        It 'reports the right SourceRoot per row' {
            $s2 = Join-Path $td 'src2.csv'
            New-TestListing $s2 'D:\Other' (New-Album 'Pop\Mamma\2008 The Albums' ('Ring Ring', 'Waterloo', 'SOS', 'Mamma Mia') flac)
            $r = @(Find-AlbumMatch -SourceListing (Join-Path $td 'src.csv'), $s2 -DestinationListing (Join-Path $td 'dst.csv') -OutputCsv (Join-Path $td 'multi.csv'))
            @($r | Where-Object SourceDirectory -like 'C:\Src\*' | Select-Object -ExpandProperty SourceRoot -Unique) | Should -Be 'C:\Src'
            @($r | Where-Object SourceDirectory -like 'D:\Other\*' | Select-Object -ExpandProperty SourceRoot -Unique) | Should -Be 'D:\Other'
            @($r | Where-Object SourceDirectory -like 'D:\Other\*').Count | Should -BeGreaterThan 0
        }
    }

    Context 'OutputCsv' {
        It 'is UTF-8 with a BOM, has exactly the specified columns, and FALSE actions' {
            $bytes = [System.IO.File]::ReadAllBytes($out)
            $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
            $csv = @(Import-Csv -LiteralPath $out -Encoding UTF8)
            ($csv[0].PSObject.Properties.Name -join ',') | Should -Be 'SourceRoot,SourceDirectory,PossibleMatch,Score,Confidence,Reasons,SourceTrackCount,MatchTrackCount,MatchedTracks,RenameDirectory,SyncSongs,Rank'
            $csv.Count | Should -Be $rows.Count
            @($csv | Where-Object { $_.RenameDirectory -ne 'FALSE' -or $_.SyncSongs -ne 'FALSE' }).Count | Should -Be 0
        }
        It 'round-trips accented names' {
            $csv = @(Import-Csv -LiteralPath $out -Encoding UTF8)
            @($csv | Where-Object SourceDirectory -eq 'C:\Src\Beyoncé\Lemonade').Count | Should -BeGreaterThan 0
        }
        It 'throws about OutputCsv before reading anything when its folder is missing' {
            { Find-AlbumMatch -SourceListing 'nope1.csv' -DestinationListing 'nope2.csv' -OutputCsv (Join-Path $td 'missing\o.csv') } |
                Should -Throw '*OutputCsv*'
        }
        It 'writes nothing under -WhatIf but still returns rows' {
            $p = Join-Path $td 'whatif.csv'
            $r = @(Find-AlbumMatch -SourceListing (Join-Path $td 'src.csv') -DestinationListing (Join-Path $td 'dst.csv') -OutputCsv $p -WhatIf)
            Test-Path -LiteralPath $p | Should -BeFalse
            $r.Count | Should -BeGreaterThan 0
        }
        It 'rejects a listing without FullName/Directory columns naming the problem' {
            $bad = Join-Path $td 'bad.csv'
            'A,B' | Set-Content -LiteralPath $bad
            '1,2' | Add-Content -LiteralPath $bad
            { Find-AlbumMatch -SourceListing $bad -DestinationListing (Join-Path $td 'dst.csv') -OutputCsv (Join-Path $td 'bad-out.csv') } |
                Should -Throw '*FullName*'
        }
    }

    It 'returns an [object[]] even for one row' {
        $s = Join-Path $td 'one.csv'
        New-TestListing $s 'C:\One' (New-Album 'X\Y' ('Lone Wolf', 'Other Tune') flac)
        $r = Find-AlbumMatch -SourceListing $s -DestinationListing (Join-Path $td 'dst.csv') -OutputCsv (Join-Path $td 'one-out.csv')
        $r | Should -HaveCount 1
        (Get-Command Find-AlbumMatch).OutputType.Type | Should -Be ([object[]])
    }
}

Describe 'Find-AlbumMatch live mode' {
    BeforeAll {
        $script:live = New-TestDir
        foreach ($t in '01 - Alpha', '02 - Bravo', '03 - Charlie') {
            New-EmptyFile -Dir "$live\src\Artist\Album" -Name "$t.flac" | Out-Null
            New-EmptyFile -Dir "$live\dst\Genre\Artist\Album" -Name "$t.mp3" | Out-Null
        }
        New-EmptyFile -Dir "$live\src\Artist\Album" -Name 'cover.jpg' | Out-Null
    }
    AfterAll { Remove-TestDir $live }
    It 'matches real folders' {
        $r = @(Find-AlbumMatch -SourceDirectory "$live\src" -DestinationDirectory "$live\dst" -OutputCsv "$live\o.csv")
        $r | Should -HaveCount 1
        $r[0].SourceDirectory | Should -Be "$live\src\Artist\Album"
        $r[0].PossibleMatch | Should -Be "$live\dst\Genre\Artist\Album"
        $r[0].Confidence | Should -Be 'High'
        $r[0].SourceRoot | Should -Be "$live\src"
        Test-Path -LiteralPath "$live\o.csv" | Should -BeTrue
    }
}
