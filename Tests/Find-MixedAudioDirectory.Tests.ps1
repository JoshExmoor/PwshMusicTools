BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools

    # Paths relative to the test root, for easy comparison.
    function Get-Relative {
        param([Parameter(ValueFromPipeline)] $Item)
        process { $Item.FullName.Substring($script:root.Length).TrimStart('\', '/') }
    }
}

Describe 'Find-MixedAudioDirectory' {

    BeforeEach {
        $script:root = New-TestDir
        # Mixed: two tracks in both formats, one MP3-only, one Opus-only, plus other files.
        $mixed = Join-Path $root 'Artist\Mixed'
        foreach ($n in '01 One.mp3', '01 One.opus', '02 Two.mp3', '02 two.OPUS', '03 Three.mp3', '04 Four.opus', 'cover.jpg', '05 Five.flac') {
            New-EmptyFile -Dir $mixed -Name $n | Out-Null
        }
        # Not mixed.
        New-EmptyFile -Dir (Join-Path $root 'Artist\OnlyMp3') -Name '01 One.mp3' | Out-Null
        New-EmptyFile -Dir (Join-Path $root 'Artist\OnlyOpus') -Name '01 One.opus' | Out-Null
        # Mixed only through a sub-folder: the parent must not count.
        New-EmptyFile -Dir (Join-Path $root 'Box') -Name 'intro.mp3' | Out-Null
        New-EmptyFile -Dir (Join-Path $root 'Box\CD1') -Name '01 A.opus' | Out-Null
        # Upper-case extensions, no matching names.
        New-EmptyFile -Dir (Join-Path $root 'Upper') -Name 'X.MP3' | Out-Null
        New-EmptyFile -Dir (Join-Path $root 'Upper') -Name 'Y.Opus' | Out-Null
    }

    AfterEach { Remove-TestDir -Path $script:root }

    Context '-Directories (default)' {

        It 'returns the folders that directly hold both formats, searching sub-folders' {
            $r = @(Find-MixedAudioDirectory -Path $root)

            $r | ForEach-Object { $_ | Should -BeOfType System.IO.DirectoryInfo }
            ($r | Get-Relative) | Should -Be @('Artist\Mixed', 'Upper')
        }

        It 'gives the same result with -Directories' {
            (@(Find-MixedAudioDirectory -Path $root -Directories) | Get-Relative) | Should -Be @('Artist\Mixed', 'Upper')
        }

        It 'includes the -Path folder itself when it is mixed' {
            $r = @(Find-MixedAudioDirectory -Path (Join-Path $root 'Upper'))
            $r.Count       | Should -Be 1
            $r[0].FullName | Should -Be (Join-Path $root 'Upper')
        }

        It 'returns nothing when no folder is mixed' {
            @(Find-MixedAudioDirectory -Path (Join-Path $root 'Artist\OnlyMp3')).Count | Should -Be 0
        }

        It 'accepts other extensions, with or without the dot' {
            (@(Find-MixedAudioDirectory -Path $root -Extension '.flac', 'MP3') | Get-Relative) | Should -Be @('Artist\Mixed')
        }

        It 'accepts folders from the pipeline and reports overlapping ones once' {
            $r = @(Get-Item -LiteralPath $root, (Join-Path $root 'Artist') | Find-MixedAudioDirectory)
            ($r | Get-Relative) | Should -Be @('Artist\Mixed', 'Upper')
        }
    }

    Context '-Files' {

        It 'returns every file of either format in the mixed folders, and nothing else' {
            $r = @(Find-MixedAudioDirectory -Path $root -Files)

            $r | ForEach-Object { $_ | Should -BeOfType System.IO.FileInfo }
            ($r | Get-Relative) | Should -Be @(
                'Artist\Mixed\01 One.mp3', 'Artist\Mixed\01 One.opus', 'Artist\Mixed\02 Two.mp3',
                'Artist\Mixed\02 two.OPUS', 'Artist\Mixed\03 Three.mp3', 'Artist\Mixed\04 Four.opus',
                'Upper\X.MP3', 'Upper\Y.Opus')
        }
    }

    Context '-MatchingFiles' {

        It 'returns both files of each same-named pair, ignoring case' {
            $r = @(Find-MixedAudioDirectory -Path $root -MatchingFiles)

            $r | ForEach-Object { $_ | Should -BeOfType System.IO.FileInfo }
            ($r | Get-Relative) | Should -Be @(
                'Artist\Mixed\01 One.mp3', 'Artist\Mixed\01 One.opus',
                'Artist\Mixed\02 Two.mp3', 'Artist\Mixed\02 two.OPUS')
        }

        It 'can be filtered to one format, e.g. to remove the duplicates' {
            $mp3 = @(Find-MixedAudioDirectory -Path $root -MatchingFiles | Where-Object Extension -eq '.mp3')
            ($mp3 | Get-Relative) | Should -Be @('Artist\Mixed\01 One.mp3', 'Artist\Mixed\02 Two.mp3')
        }

        It 'only pairs files in the same folder' {
            New-EmptyFile -Dir (Join-Path $root 'Upper') -Name '03 Three.opus' | Out-Null
            $r = @(Find-MixedAudioDirectory -Path $root -MatchingFiles)
            ($r | Get-Relative) | Should -Not -Contain 'Upper\03 Three.opus'
        }
    }

    Context 'input validation' {

        It 'rejects two identical extensions' {
            { Find-MixedAudioDirectory -Path $root -Extension mp3, '.MP3' } | Should -Throw '*two different extensions*'
        }

        It 'rejects anything other than two extensions' {
            { Find-MixedAudioDirectory -Path $root -Extension mp3 } | Should -Throw
            { Find-MixedAudioDirectory -Path $root -Extension mp3, opus, flac } | Should -Throw
        }

        It 'allows only one output switch' {
            { Find-MixedAudioDirectory -Path $root -Files -MatchingFiles } | Should -Throw
        }

        It 'writes an error for a path that is not a folder and carries on' {
            $r = @(Find-MixedAudioDirectory -Path (Join-Path $root 'nope'), $root -ErrorVariable err -ErrorAction SilentlyContinue)
            $err.Count | Should -BeGreaterThan 0
            $r.Count   | Should -Be 2
        }
    }
}
