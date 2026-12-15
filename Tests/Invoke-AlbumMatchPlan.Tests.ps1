BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools
    function New-PlanRow {
        param([string]$Source, [string]$Match, [string]$Rename = 'FALSE', [string]$Sync = 'FALSE')
        [pscustomobject]@{ SourceDirectory = $Source; PossibleMatch = $Match; RenameDirectory = $Rename; SyncSongs = $Sync }
    }
    function Write-Plan {
        param([string]$Dir, [object[]]$Rows, [string]$Name = 'plan.csv')
        $p = Join-Path $Dir $Name
        $Rows | Export-Csv -LiteralPath $p -NoTypeInformation -Encoding UTF8
        $p
    }
    function Add-Files {
        param([string]$Dir, [string[]]$Names)
        foreach ($n in $Names) { New-EmptyFile -Dir $Dir -Name $n | Out-Null }
    }
    function Get-Status($results, $source) { ($results | Where-Object { $_.SourceDirectory -eq $source }).Status }
}

Describe 'Invoke-AlbumMatchPlan' {
    BeforeEach {
        $script:td = New-TestDir
        $script:src = Join-Path $td 'src'
        $script:dst = Join-Path $td 'dst'
        New-Item -ItemType Directory -Path $src, $dst | Out-Null
    }
    AfterEach { Remove-TestDir $td }

    It 'ignores rows with both flags false' {
        Add-Files "$src\Artist\Album" '01 - A.flac'
        Add-Files "$dst\Artist\Album X" '01 - A.mp3'
        $plan = Write-Plan $td @(New-PlanRow "$src\Artist\Album" "$dst\Artist\Album X")
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false
        $r[0].Status | Should -Be 'Ignored'
        Test-Path "$src\Artist\Album" | Should -BeTrue
    }

    It 'renames only the album leaf, not the artist folder' {
        Add-Files "$src\Artist One\Album" '01 - A.flac'
        Add-Files "$dst\Artist 1\2001 Album" '01 - A.mp3'
        $plan = Write-Plan $td @(New-PlanRow "$src\Artist One\Album" "$dst\Artist 1\2001 Album" -Rename 'TRUE')
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false
        $r[0].Status | Should -Be 'Renamed'
        $r[0].CurrentSourceDirectory | Should -Be "$src\Artist One\2001 Album"
        Test-Path "$src\Artist One\2001 Album\01 - A.flac" | Should -BeTrue
        Test-Path "$src\Artist One\Album" | Should -BeFalse
    }

    It 'syncs song names (FLAC vs MP3, disc-prefixed vs plain, title fallback)' {
        Add-Files "$src\Sync" '01 - Hold-Up.flac'
        Add-Files "$dst\Sync" '01 - Hold Up.mp3'
        Add-Files "$src\Disc" '101 - Alpha One.flac', '102 - Beta Two.flac'
        Add-Files "$dst\Disc" '01 - Alpha One.mp3', '02 - Beta Two.mp3'
        Add-Files "$src\Fallback" '05 - Alpha Centauri.flac', '06 - Zebra Crossing.flac'
        Add-Files "$dst\Fallback" '06 - Alpha Centauri.mp3', '07 - Zebra Crossing.mp3'
        $plan = Write-Plan $td @(
            (New-PlanRow "$src\Sync" "$dst\Sync" -Sync 'TRUE'),
            (New-PlanRow "$src\Disc" "$dst\Disc" -Sync 'TRUE'),
            (New-PlanRow "$src\Fallback" "$dst\Fallback" -Sync 'TRUE'))
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false
        @($r.Status | Select-Object -Unique) | Should -Be @('Synced')
        Get-FileNames "$src\Sync" | Should -Be @('01 - Hold Up.flac')
        Get-FileNames "$src\Disc" | Should -Be @('01 - Alpha One.flac', '02 - Beta Two.flac')
        Get-FileNames "$src\Fallback" | Should -Be @('06 - Alpha Centauri.flac', '07 - Zebra Crossing.flac')
    }

    It 'renames the folder then syncs inside the renamed folder' {
        Add-Files "$src\Artist\Album" '01 - Hold-Up.flac'
        Add-Files "$dst\Artist\Album Two" '01 - Hold Up.mp3'
        $plan = Write-Plan $td @(New-PlanRow "$src\Artist\Album" "$dst\Artist\Album Two" -Rename 'TRUE' -Sync 'TRUE')
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false
        $r[0].Status | Should -Be 'RenamedAndSynced'
        Get-FileNames "$src\Artist\Album Two" | Should -Be @('01 - Hold Up.flac')
    }

    It 'takes no action when two rows are selected for one source' {
        Add-Files "$src\Album" '01 - A.flac'
        Add-Files "$dst\One" '01 - A.mp3'
        Add-Files "$dst\Two" '01 - A.mp3'
        $plan = Write-Plan $td @(
            (New-PlanRow "$src\Album" "$dst\One" -Rename 'TRUE'),
            (New-PlanRow "$src\Album" "$dst\Two" -Rename 'TRUE'))
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false -WarningAction SilentlyContinue
        @($r.Status) | Should -Be @('Skipped', 'Skipped')
        $r[0].Message | Should -BeLike '2 rows selected for this source*'
        Test-Path "$src\Album" | Should -BeTrue
        Test-Path "$src\One" | Should -BeFalse
    }

    It 'marks nonexistent source or match Invalid and changes nothing' {
        Add-Files "$src\Album" '01 - A.flac'
        $plan = Write-Plan $td @(
            (New-PlanRow "$src\Missing" "$dst\Nope" -Rename 'TRUE'),
            (New-PlanRow "$src\Album" "$dst\Nope" -Rename 'TRUE'),
            (New-PlanRow "$src\Album2" '' -Sync 'TRUE'))
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false -WarningVariable w -WarningAction SilentlyContinue
        @($r.Status) | Should -Be @('Invalid', 'Invalid', 'Invalid')
        $r[0].Message | Should -BeLike 'source directory does not exist*'
        $r[1].Message | Should -BeLike 'possible match*'
        @($w).Count | Should -Be 3
        Test-Path "$src\Album\01 - A.flac" | Should -BeTrue
    }

    It 'does not overwrite an existing rename target' {
        Add-Files "$src\Artist\Album" '01 - A.flac'
        Add-Files "$src\Artist\Album Two" '01 - B.flac'
        Add-Files "$dst\Artist\Album Two" '01 - A.mp3'
        $plan = Write-Plan $td @(New-PlanRow "$src\Artist\Album" "$dst\Artist\Album Two" -Rename 'TRUE')
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false -WarningAction SilentlyContinue
        $r[0].Status | Should -Be 'Invalid'
        $r[0].Message | Should -BeLike 'rename target already exists*'
        Get-FileNames "$src\Artist\Album Two" | Should -Be @('01 - B.flac')
        Test-Path "$src\Artist\Album" | Should -BeTrue
    }

    It 'marks two sources renaming to the same name Invalid' {
        Add-Files "$src\A\Album" '01 - A.flac'
        Add-Files "$src\A\Album Copy" '01 - A.flac'
        Add-Files "$dst\A\Target" '01 - A.mp3'
        $plan = Write-Plan $td @(
            (New-PlanRow "$src\A\Album" "$dst\A\Target" -Rename 'TRUE'),
            (New-PlanRow "$src\A\Album Copy" "$dst\A\Target" -Rename 'TRUE'))
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false -WarningAction SilentlyContinue
        @($r.Status) | Should -Be @('Invalid', 'Invalid')
        $r[0].Message | Should -BeLike "target 'Target' claimed by*"
        Test-Path "$src\A\Album" | Should -BeTrue
        Test-Path "$src\A\Album Copy" | Should -BeTrue
    }

    It 'renames a case-only difference' {
        Add-Files "$src\Artist\the album" '01 - A.flac'
        Add-Files "$dst\Artist\The Album" '01 - A.mp3'
        $plan = Write-Plan $td @(New-PlanRow "$src\Artist\the album" "$dst\Artist\The Album" -Rename 'TRUE')
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false
        $r[0].Status | Should -Be 'Renamed'
        (Get-ChildItem -LiteralPath "$src\Artist" -Directory).Name | Should -BeExactly 'The Album'
    }

    It 'changes nothing under -WhatIf and returns Planned rows' {
        Add-Files "$src\Artist\Album" '01 - Hold-Up.flac'
        Add-Files "$src\Other" '01 - Hold-Up.flac'
        Add-Files "$dst\Artist\Album Two" '01 - Hold Up.mp3'
        Add-Files "$dst\Other" '01 - Hold Up.mp3'
        $plan = Write-Plan $td @(
            (New-PlanRow "$src\Artist\Album" "$dst\Artist\Album Two" -Rename 'TRUE' -Sync 'TRUE'),
            (New-PlanRow "$src\Other" "$dst\Other" -Sync 'TRUE'))
        $r = Invoke-AlbumMatchPlan -Path $plan -WhatIf 6>$null
        @($r.Status) | Should -Be @('Planned', 'Planned')
        $r[0].Message | Should -BeLike '*sync would run after rename*'
        Test-Path "$src\Artist\Album\01 - Hold-Up.flac" | Should -BeTrue
        Get-FileNames "$src\Other" | Should -Be @('01 - Hold-Up.flac')
    }

    It 'changes nothing when the confirmation is declined' {
        Add-Files "$src\Album" '01 - A.flac'
        Add-Files "$dst\Album Two" '01 - A.mp3'
        $plan = Write-Plan $td @(New-PlanRow "$src\Album" "$dst\Album Two" -Rename 'TRUE')
        Mock -ModuleName PwshMusicTools Confirm-ShouldProcess { $false }
        $r = Invoke-AlbumMatchPlan -Path $plan
        $r[0].Status | Should -Be 'Declined'
        Test-Path "$src\Album" | Should -BeTrue
    }

    It 'confirms exactly once for a multi-row batch' {
        foreach ($n in 1..3) {
            Add-Files "$src\Album $n" '01 - A.flac'
            Add-Files "$dst\Target $n" '01 - A.mp3'
        }
        $plan = Write-Plan $td @(1..3 | ForEach-Object { New-PlanRow "$src\Album $_" "$dst\Target $_" -Rename 'TRUE' -Sync 'TRUE' })
        Mock -ModuleName PwshMusicTools Confirm-ShouldProcess { $true }
        $r = Invoke-AlbumMatchPlan -Path $plan
        Should -Invoke -ModuleName PwshMusicTools Confirm-ShouldProcess -Exactly 1
        @($r.Status | Select-Object -Unique) | Should -Be @('RenamedAndSynced')
    }

    It 'warns on a rename failure and still runs the other rows' {
        Add-Files "$src\Bad" '01 - A.flac'
        Add-Files "$src\Good" '01 - A.flac'
        Add-Files "$dst\Bad Target" '01 - A.mp3'
        Add-Files "$dst\Good Target" '01 - A.mp3'
        $plan = Write-Plan $td @(
            (New-PlanRow "$src\Bad" "$dst\Bad Target" -Rename 'TRUE' -Sync 'TRUE'),
            (New-PlanRow "$src\Good" "$dst\Good Target" -Rename 'TRUE'))
        Mock -ModuleName PwshMusicTools Rename-DirectorySafe {
            if ($Path -like '*Bad') { throw 'boom' }
            Rename-Item -LiteralPath $Path -NewName $NewName
        }
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false -WarningVariable w -WarningAction SilentlyContinue
        $r[0].Status | Should -Be 'Failed'
        $r[1].Status | Should -Be 'Renamed'
        (@($w) -join '|') | Should -BeLike '*boom*'
        Test-Path "$src\Bad" | Should -BeTrue
        Test-Path "$src\Good Target" | Should -BeTrue
    }

    It 'skips Sync across disc subfolders but still renames' {
        Add-Files "$src\Album" '01 - A.flac'
        Add-Files "$dst\Album Two\CD1" '01 - A.mp3'
        $plan = Write-Plan $td @(New-PlanRow "$src\Album" "$dst\Album Two" -Rename 'TRUE' -Sync 'TRUE')
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false -WarningAction SilentlyContinue
        $r[0].Status | Should -Be 'Renamed'
        $r[0].Message | Should -BeLike '*sync across disc subfolders is not supported*'
    }

    It 'writes a BOM log with one line per row, and a bad LogPath throws before any change' {
        Add-Files "$src\Album" '01 - A.flac'
        Add-Files "$dst\Album Two" '01 - A.mp3'
        $plan = Write-Plan $td @((New-PlanRow "$src\Album" "$dst\Album Two" -Rename 'TRUE'), (New-PlanRow "$src\X" "$dst\Y"))
        $log = Join-Path $td 'log.csv'
        Invoke-AlbumMatchPlan -Path $plan -LogPath $log -Confirm:$false | Out-Null
        $bytes = [IO.File]::ReadAllBytes($log)
        ($bytes[0..2] -join ',') | Should -Be '239,187,191'
        @(Import-Csv -LiteralPath $log).Count | Should -Be 2
        { Invoke-AlbumMatchPlan -Path $plan -LogPath "$td\nofolder\log.csv" -Confirm:$false } | Should -Throw '*LogPath*'
        Test-Path "$src\Album Two" | Should -BeTrue
    }

    It 'warns about an unknown flag value and treats it as not selected' {
        Add-Files "$src\Album" '01 - A.flac'
        $plan = Write-Plan $td @(New-PlanRow "$src\Album" "$dst\X" -Rename 'maybe')
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false -WarningVariable w -WarningAction SilentlyContinue
        (@($w) -join '|') | Should -BeLike "*unrecognised RenameDirectory value 'maybe'*"
        $r[0].Status | Should -Be 'Ignored'
    }

    It 'throws naming a missing required column' {
        $p = Join-Path $td 'bad.csv'
        [pscustomobject]@{ SourceDirectory = 'a'; PossibleMatch = 'b' } | Export-Csv -LiteralPath $p -NoTypeInformation
        { Invoke-AlbumMatchPlan -Path $p -Confirm:$false } | Should -Throw '*RenameDirectory, SyncSongs*'
    }

    It 'reads lower-case true/yes/1 flags, a UTF-8 BOM file and Excel-style quoting' {
        Add-Files "$src\A" '01 - A.flac'
        Add-Files "$src\B" '01 - A.flac'
        Add-Files "$src\C" '01 - A.flac'
        foreach ($n in 'A', 'B', 'C') { Add-Files "$dst\$n Target" '01 - A.mp3' }
        $text = "SourceDirectory,PossibleMatch,RenameDirectory,SyncSongs`r`n" +
        "`"$src\A`",`"$dst\A Target`",true,`r`n" +
        "`"$src\B`",`"$dst\B Target`",yes,false`r`n" +
        "`"$src\C`",`"$dst\C Target`",1,0`r`n"
        $p = Join-Path $td 'excel.csv'
        [IO.File]::WriteAllText($p, $text, [Text.UTF8Encoding]::new($true))
        $r = Invoke-AlbumMatchPlan -Path $p -Confirm:$false
        @($r.Status | Select-Object -Unique) | Should -Be @('Renamed')
        foreach ($n in 'A', 'B', 'C') { Test-Path "$src\$n Target" | Should -BeTrue }
    }

    It 'returns [object[]] for a single row' {
        Add-Files "$src\Album" '01 - A.flac'
        $plan = Write-Plan $td @(New-PlanRow "$src\Album" "$dst\X")
        $r = Invoke-AlbumMatchPlan -Path $plan -Confirm:$false
        (Get-Command Invoke-AlbumMatchPlan).OutputType.Type | Should -Be ([object[]])
        $r.Count | Should -Be 1
    }

    It 'runs Find-AlbumMatch then Invoke-AlbumMatchPlan end to end (Alone / Alone II stay apart)' {
        $alone = '01 - Ooh', '02 - The World We Love So Much', '03 - Lover Man', '04 - Fall Together'
        $alone2 = '01 - Blast Off', '02 - Dude We''re Gonna Ride', '03 - Buddy Holly Live', '04 - Relax'
        $disc = '101 - Ring Ring', '102 - Waterloo', '103 - SOS', '104 - Mamma Mia'
        Add-Files "$src\Rivers Cuomo\2007 Alone The Home Recordings Of Rivers Cuomo" ($alone | ForEach-Object { "$_.flac" })
        Add-Files "$src\Rivers Cuomo\2008 Alone II - The Home Recordings Of Rivers Cuomo" ($alone2 | ForEach-Object { "$_.flac" })
        Add-Files "$src\ABBA\2008 The Albums" ($disc | ForEach-Object { "$_.flac" })
        Add-Files "$dst\Rock\Rivers Cuomo\2007 The Home Recordings Of Rivers Cuomo" ($alone | ForEach-Object { "$_.mp3" })
        Add-Files "$dst\Rock\Rivers Cuomo\2008 Alone II The Home Recordings of Rivers Cuomo" ($alone2 | ForEach-Object { "$_.mp3" })
        Add-Files "$dst\Pop\ABBA\The Albums" ('01 - Ring Ring', '02 - Waterloo', '03 - SOS', '04 - Mamma Mia' | ForEach-Object { "$_.mp3" })
        $csv = Join-Path $td 'candidates.csv'
        Find-AlbumMatch -SourceDirectory $src -DestinationDirectory $dst -OutputCsv $csv -Top 1 6>$null | Out-Null
        $text = [IO.File]::ReadAllText($csv)
        $text = $text -replace '"?FALSE"?,"?FALSE"?', '"TRUE","TRUE"'
        [IO.File]::WriteAllText($csv, $text, [Text.UTF8Encoding]::new($true))
        $r = Invoke-AlbumMatchPlan -Path $csv -Confirm:$false
        @($r.Status | Select-Object -Unique) | Should -Be @('RenamedAndSynced')
        Get-FileNames "$src\Rivers Cuomo\2007 The Home Recordings Of Rivers Cuomo" | Should -Be @($alone | ForEach-Object { "$_.flac" } | Sort-Object)
        Get-FileNames "$src\Rivers Cuomo\2008 Alone II The Home Recordings of Rivers Cuomo" | Should -Be @($alone2 | ForEach-Object { "$_.flac" } | Sort-Object)
        Get-FileNames "$src\ABBA\The Albums" | Should -Be @('01 - Ring Ring.flac', '02 - Waterloo.flac', '03 - SOS.flac', '04 - Mamma Mia.flac')
    }
}

Describe 'ConvertTo-PlanFlag' {
    It 'maps flag text to true, false or null' {
        InModuleScope PwshMusicTools {
            foreach ($v in 'TRUE', 'true', ' 1 ', 'Yes') { ConvertTo-PlanFlag $v | Should -BeTrue }
            foreach ($v in 'FALSE', 'no', '0', '', '  ', $null) { ConvertTo-PlanFlag $v | Should -BeFalse }
            ConvertTo-PlanFlag 'maybe' | Should -BeNullOrEmpty
        }
    }
}
