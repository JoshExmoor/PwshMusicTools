# The real-file tests need TagLibSharp already cached (the suite never
# downloads it). -Skip is evaluated at discovery, so check here.
BeforeDiscovery {
    $tagLibCached = Test-Path (Join-Path $env:LOCALAPPDATA 'TagLibSharp\TagLibSharp.dll')
}

BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools
}

Describe 'Invoke-IncomingMusic rating removal (mocked TagLib)' {

    BeforeEach {
        $script:root  = New-TestDir
        $script:album = Join-Path $root 'Album'
        New-EmptyFile -Dir $album -Name '01 rated.flac'   | Out-Null
        New-EmptyFile -Dir $album -Name '02 unrated.flac' | Out-Null
        New-EmptyFile -Dir $album -Name 'cover.jpg'       | Out-Null

        $global:RatingsCleared = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName PwshMusicTools Import-TagLibSharp { }
        Mock -ModuleName PwshMusicTools Get-AudioFileRating {
            if ($LiteralPath -like '*rated.flac' -and $LiteralPath -notlike '*unrated.flac') { 'Xiph RATING = 80' }
        }
        Mock -ModuleName PwshMusicTools Clear-AudioFileRating { $global:RatingsCleared.Add($LiteralPath); 'Xiph RATING = 80' }
        Mock -ModuleName PwshMusicTools Get-AudioTags {
            [PSCustomObject]@{ AlbumArtist = 'Band'; Artist = 'Band'; Track = 1 }
        }
    }

    AfterEach {
        Remove-TestDir -Path $script:root
        Remove-Variable -Name RatingsCleared -Scope Global -ErrorAction SilentlyContinue
    }

    It 'strips ratings by default when any step runs' {
        $r = @(Invoke-IncomingMusic -Path $root -CheckTrackNumbering -Confirm:$false 3>$null 6>$null |
               Where-Object Step -eq 'RemoveRatings')

        $r.Count      | Should -Be 1
        $r[0].Path    | Should -Be (Join-Path $album '01 rated.flac')
        $r[0].Ratings | Should -Be @('Xiph RATING = 80')
        $r[0].Removed | Should -BeTrue
        $global:RatingsCleared | Should -Be @((Join-Path $album '01 rated.flac'))
    }

    It 'only scans audio files' {
        Invoke-IncomingMusic -Path $root -CheckTrackNumbering -Confirm:$false 3>$null 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioFileRating -Times 2 -Exactly
        Should -Invoke -ModuleName PwshMusicTools Get-AudioFileRating -Times 0 -ParameterFilter { $LiteralPath -like '*.jpg' }
    }

    It 'leaves ratings alone with -KeepRatings' {
        $r = @(Invoke-IncomingMusic -Path $root -CheckTrackNumbering -KeepRatings -Confirm:$false 3>$null 6>$null |
               Where-Object Step -eq 'RemoveRatings')

        $r.Count | Should -Be 0
        Should -Invoke -ModuleName PwshMusicTools Get-AudioFileRating -Times 0
        Should -Invoke -ModuleName PwshMusicTools Clear-AudioFileRating -Times 0
        Should -Invoke -ModuleName PwshMusicTools Import-TagLibSharp -Times 0
    }

    It 'does nothing when no step is requested' {
        Invoke-IncomingMusic -Path $root 3>$null 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioFileRating -Times 0
        Should -Invoke -ModuleName PwshMusicTools Clear-AudioFileRating -Times 0
    }

    It 'previews under -WhatIf without changing files' {
        $r = @(Invoke-IncomingMusic -Path $root -CheckTrackNumbering -WhatIf 3>$null 6>$null |
               Where-Object Step -eq 'RemoveRatings')

        $r.Count      | Should -Be 1
        $r[0].Removed | Should -BeFalse
        Should -Invoke -ModuleName PwshMusicTools Clear-AudioFileRating -Times 0
    }

    It 'confirms once for the whole batch' {
        New-EmptyFile -Dir (Join-Path $root 'Other') -Name 'x rated.flac' | Out-Null
        Mock -ModuleName PwshMusicTools Confirm-ShouldProcess { $true }

        Invoke-IncomingMusic -Path $root -CheckTrackNumbering 3>$null 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Confirm-ShouldProcess -Times 1 -Exactly
        $global:RatingsCleared.Count | Should -Be 2
    }

    It 'changes nothing when the batch prompt is declined' {
        Mock -ModuleName PwshMusicTools Confirm-ShouldProcess { $false }

        $r = @(Invoke-IncomingMusic -Path $root -CheckTrackNumbering 3>$null 6>$null |
               Where-Object Step -eq 'RemoveRatings')

        $r[0].Removed | Should -BeFalse
        Should -Invoke -ModuleName PwshMusicTools Clear-AudioFileRating -Times 0
    }

    It 'does not prompt when no file is rated' {
        Mock -ModuleName PwshMusicTools Get-AudioFileRating { }
        Mock -ModuleName PwshMusicTools Confirm-ShouldProcess { $true }

        $out = Invoke-IncomingMusic -Path $root -CheckTrackNumbering 3>$null 6>&1 | Out-String

        Should -Invoke -ModuleName PwshMusicTools Confirm-ShouldProcess -Times 0
        $out | Should -Match 'no rated files'
    }

    It 'skips files already carrying the CORRUPTED prefix' {
        New-EmptyFile -Dir $album -Name 'CORRUPTED 03 rated.flac' | Out-Null

        Invoke-IncomingMusic -Path $root -CheckTrackNumbering -Confirm:$false 3>$null 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioFileRating -Times 0 -ParameterFilter { $LiteralPath -like '*CORRUPTED*' }
    }

    It 'skips files -AudioIntegrity flags in the same run, even under -WhatIf' {
        Mock -ModuleName PwshMusicTools Get-Command { [PSCustomObject]@{ Name = $Name } } -ParameterFilter { $Name -in 'ffmpeg', 'ffprobe' }
        Mock -ModuleName PwshMusicTools Test-AudioIntegrity {
            [PSCustomObject]@{ File = (Join-Path $Path '01 rated.flac'); Name = '01 rated.flac'; Status = 'CORRUPT'; Detail = 'bad' }
        }

        Invoke-IncomingMusic -Path $root -AudioIntegrity -WhatIf 3>$null 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioFileRating -Times 0 -ParameterFilter { $LiteralPath -like '*01 rated.flac' }
        Should -Invoke -ModuleName PwshMusicTools Get-AudioFileRating -Times 1 -ParameterFilter { $LiteralPath -like '*02 unrated.flac' }
    }

    It 'warns and carries on when a file cannot be read or written' {
        Mock -ModuleName PwshMusicTools Get-AudioFileRating { 'Xiph RATING = 80' }
        Mock -ModuleName PwshMusicTools Clear-AudioFileRating { if ((Split-Path $LiteralPath -Leaf) -like '01 *') { throw 'locked' } }

        $out = @(Invoke-IncomingMusic -Path $root -CheckTrackNumbering -Confirm:$false 3>&1 6>$null)
        $warn = $out | Where-Object { $_ -is [System.Management.Automation.WarningRecord] -and $_.Message -like 'Ratings:*' }
        $r = @($out | Where-Object { $_.PSObject.Properties['Step'] -and $_.Step -eq 'RemoveRatings' })

        @($warn).Count | Should -Be 1
        ($r | Where-Object Path -like '*\01 rated.flac').Removed | Should -BeFalse
        ($r | Where-Object Path -like '*\02 unrated.flac').Removed | Should -BeTrue
    }

    It 'runs before -OrganizeByArtist moves the folder' {
        Invoke-IncomingMusic -Path $root -OrganizeByArtist -Confirm:$false 3>$null 6>$null | Out-Null

        # The pre-move path was cleared, and the folder was moved afterwards.
        $global:RatingsCleared | Should -Be @((Join-Path $album '01 rated.flac'))
        Test-Path (Join-Path $root 'Band\Album') | Should -BeTrue
    }
}

Describe 'Audio rating helpers on real files' -Skip:(-not $tagLibCached) {

    BeforeAll {
        InModuleScope PwshMusicTools { Import-TagLibSharp }

        # A minimal FLAC: 'fLaC' + a last-block STREAMINFO (44.1 kHz, 2 ch, 16-bit).
        function New-MinimalFlac {
            param([string] $Path)
            $bytes = [System.Collections.Generic.List[byte]]::new()
            $bytes.AddRange([System.Text.Encoding]::ASCII.GetBytes('fLaC'))
            $bytes.AddRange([byte[]](0x80, 0, 0, 34))
            $si = [byte[]]::new(34)
            $si[0] = 0x10; $si[2] = 0x10   # min/max block size 4096
            [UInt64] $packed = ([UInt64]44100 -shl 44) -bor ([UInt64]1 -shl 41) -bor ([UInt64]15 -shl 36) -bor [UInt64]44100
            for ($i = 0; $i -lt 8; $i++) { $si[10 + $i] = [byte](($packed -shr (56 - 8 * $i)) -band 0xFF) }
            $bytes.AddRange($si)
            [System.IO.File]::WriteAllBytes($Path, $bytes.ToArray())
        }

        # A minimal MP3: a few silent MPEG-1 Layer III frames (128 kbps, 44.1 kHz).
        function New-MinimalMp3 {
            param([string] $Path)
            $frame = [byte[]]::new(417)
            $frame[0] = 0xFF; $frame[1] = 0xFB; $frame[2] = 0x90; $frame[3] = 0x64
            $bytes = [System.Collections.Generic.List[byte]]::new()
            1..5 | ForEach-Object { $bytes.AddRange($frame) }
            [System.IO.File]::WriteAllBytes($Path, $bytes.ToArray())
        }
    }

    BeforeEach { $script:root = New-TestDir }
    AfterEach  { Remove-TestDir -Path $script:root }

    It 'finds and removes Xiph RATING fields from a FLAC, keeping other tags' {
        $path = Join-Path $root 'a.flac'
        New-MinimalFlac -Path $path
        $f = [TagLib.File]::Create($path)
        try {
            $x = $f.GetTag([TagLib.TagTypes]::Xiph, $true)
            $x.Title = 'Song'
            $x.SetField('RATING', [string[]]@('80'))
            $x.SetField('FMPS_RATING', [string[]]@('0.8'))
            $f.Save()
        } finally { $f.Dispose() }

        $found = InModuleScope PwshMusicTools -Parameters @{ P = $path } { param($P) Get-AudioFileRating -LiteralPath $P }
        @($found).Count | Should -Be 2

        InModuleScope PwshMusicTools -Parameters @{ P = $path } { param($P) Clear-AudioFileRating -LiteralPath $P } | Out-Null

        $f = [TagLib.File]::Create($path)
        try {
            $x = $f.GetTag([TagLib.TagTypes]::Xiph, $false)
            @($x.GetField('RATING')).Count      | Should -Be 0
            @($x.GetField('FMPS_RATING')).Count | Should -Be 0
            $f.Tag.Title | Should -Be 'Song'
        } finally { $f.Dispose() }
    }

    It 'removes POPM and TXXX ratings from an MP3, keeping a play count' {
        $path = Join-Path $root 'a.mp3'
        New-MinimalMp3 -Path $path
        $f = [TagLib.File]::Create($path)
        try {
            $id3 = $f.GetTag([TagLib.TagTypes]::Id3v2, $true)
            $id3.Title = 'Song'
            ([TagLib.Id3v2.PopularimeterFrame]::Get($id3, 'rated-only', $true)).Rating = 196
            $pc = [TagLib.Id3v2.PopularimeterFrame]::Get($id3, 'with-count', $true)
            $pc.Rating = 128; $pc.PlayCount = 7
            ([TagLib.Id3v2.UserTextInformationFrame]::Get($id3, 'FMPS_Rating', $true)).Text = [string[]]@('0.8')
            $f.Save()
        } finally { $f.Dispose() }

        $found = InModuleScope PwshMusicTools -Parameters @{ P = $path } { param($P) Get-AudioFileRating -LiteralPath $P }
        @($found).Count | Should -Be 3

        InModuleScope PwshMusicTools -Parameters @{ P = $path } { param($P) Clear-AudioFileRating -LiteralPath $P } | Out-Null

        $f = [TagLib.File]::Create($path)
        try {
            $id3 = $f.GetTag([TagLib.TagTypes]::Id3v2, $false)
            $popm = @(foreach ($fr in $id3) { $fr }) | Where-Object { $_ -is [TagLib.Id3v2.PopularimeterFrame] }
            @($popm).Count        | Should -Be 1
            $popm[0].User         | Should -Be 'with-count'
            $popm[0].Rating       | Should -Be 0
            $popm[0].PlayCount    | Should -Be 7
            [TagLib.Id3v2.UserTextInformationFrame]::Get($id3, 'FMPS_Rating', $false) | Should -BeNullOrEmpty
            $f.Tag.Title | Should -Be 'Song'
        } finally { $f.Dispose() }

        $again = InModuleScope PwshMusicTools -Parameters @{ P = $path } { param($P) Get-AudioFileRating -LiteralPath $P }
        $again | Should -BeNullOrEmpty
    }
}
