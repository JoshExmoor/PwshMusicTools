# The real-file tests need TagLibSharp already cached (the suite never
# downloads it). -Skip is evaluated at discovery, so check here.
BeforeDiscovery {
    $tagLibCached = Test-Path (Join-Path $env:LOCALAPPDATA 'TagLibSharp\TagLibSharp.dll')
    $nextYear = (Get-Date).Year + 1
    # Expected result for -FixYears, -StripDates, and both: '=' means unchanged,
    # '(removed)' removes the tag, otherwise the new values joined by ' + '.
    # update_audio_tag.py's clean_year follows the same rules.
    $yearCases = @(
        @{ In = @('1991');                     Fix = '=';          Strip = '=';           Both = '=' }
        @{ In = @('1991/1991');                Fix = '1991';       Strip = '=';           Both = '1991' }
        @{ In = @('1991\1991');                Fix = '1991';       Strip = '=';           Both = '1991' }
        @{ In = @('1991\\1991');               Fix = '1991';       Strip = '=';           Both = '1991' }
        @{ In = @('1991-1991');                Fix = '1991';       Strip = '=';           Both = '1991' }
        @{ In = @('1979; 2006');               Fix = '1979';       Strip = '=';           Both = '1979' }
        @{ In = @('1991, 1993');               Fix = '1991';       Strip = '=';           Both = '1991' }
        @{ In = @('2006', '1979');             Fix = '1979';       Strip = '=';           Both = '1979' }
        @{ In = @('1991', '1991');             Fix = '1991';       Strip = '=';           Both = '1991' }
        @{ In = @(' 1991 ');                   Fix = '1991';       Strip = '=';           Both = '1991' }
        @{ In = @(' ', '1991');                Fix = '1991';       Strip = '=';           Both = '1991' }
        @{ In = @('0000');                     Fix = '(removed)';  Strip = '=';           Both = '(removed)' }
        @{ In = @('0000/1991');                Fix = '1991';       Strip = '=';           Both = '1991' }
        @{ In = @('91');                       Fix = '(removed)';  Strip = '=';           Both = '(removed)' }
        @{ In = @('unknown');                  Fix = '(removed)';  Strip = '=';           Both = '(removed)' }
        @{ In = @('12345');                    Fix = '(removed)';  Strip = '=';           Both = '(removed)' }
        @{ In = @("$($nextYear + 1)");         Fix = '(removed)';  Strip = '=';           Both = '(removed)' }
        @{ In = @("$nextYear");                Fix = '=';          Strip = '=';           Both = '=' }
        @{ In = @('');                         Fix = '=';          Strip = '=';           Both = '=' }
        @{ In = @('1991-05-12');               Fix = '=';          Strip = '1991';        Both = '1991' }
        @{ In = @('1991-05-12T10:30');         Fix = '=';          Strip = '1991';        Both = '1991' }
        @{ In = @('19910512');                 Fix = '=';          Strip = '1991';        Both = '1991' }
        @{ In = @('1991-05');                  Fix = '=';          Strip = '1991';        Both = '1991' }
        @{ In = @('01-1991');                  Fix = '=';          Strip = '1991';        Both = '1991' }
        @{ In = @('05/1991');                  Fix = '=';          Strip = '1991';        Both = '1991' }
        @{ In = @('12.05.1991');               Fix = '=';          Strip = '1991';        Both = '1991' }
        @{ In = @('1991/05/12');               Fix = '=';          Strip = '1991';        Both = '1991' }
        @{ In = @('1991-05-12/1993');          Fix = '1991-05-12'; Strip = '1991/1993';   Both = '1991' }
        @{ In = @('1991-05-12', '1991-05-12'); Fix = '1991-05-12'; Strip = '1991 + 1991'; Both = '1991' }
        @{ In = @('0000-00-00');               Fix = '(removed)';  Strip = '=';           Both = '(removed)' }
        @{ In = @('c. 1991');                  Fix = '=';          Strip = '=';           Both = '=' }
    )
}
BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools
}

Describe 'ConvertTo-TagYear' {

    BeforeAll {
        function Get-YearResult {
            param([string[]] $In, [switch] $FixYears, [switch] $StripDates)
            $r = InModuleScope PwshMusicTools -Parameters @{ V = $In; F = [bool]$FixYears; S = [bool]$StripDates } {
                param($V, $F, $S) ConvertTo-TagYear -Value $V -FixYears:$F -StripDates:$S
            }
            if (-not $r.Changed) { return '=' }
            if ($null -eq $r.Values) { return '(removed)' }
            return ($r.Values -join ' + ')
        }
    }

    It '-FixYears turns <In> into <Fix>' -ForEach $yearCases {
        Get-YearResult -In $In -FixYears | Should -Be $Fix
    }

    It '-StripDates turns <In> into <Strip>' -ForEach $yearCases {
        Get-YearResult -In $In -StripDates | Should -Be $Strip
    }

    It 'both switches turn <In> into <Both>' -ForEach $yearCases {
        Get-YearResult -In $In -FixYears -StripDates | Should -Be $Both
    }

    It 'changes nothing without a switch' {
        Get-YearResult -In @('1991/1991') | Should -Be '='
    }

    It 'leaves a tag with no values alone' {
        $r = InModuleScope PwshMusicTools { ConvertTo-TagYear -Value @() -FixYears -StripDates }
        $r.Changed | Should -BeFalse
    }
}

Describe 'Update-AudioTag (mocked TagLib)' {

    BeforeEach {
        $script:root  = New-TestDir
        $script:album = Join-Path $root 'Album'
        $script:a = New-EmptyFile -Dir $album -Name '01 a.flac'
        $script:b = New-EmptyFile -Dir $album -Name '02 b.mp3'
        New-EmptyFile -Dir $album -Name 'cover.jpg' | Out-Null
        $script:deep = New-EmptyFile -Dir (Join-Path $album 'CD2') -Name '01 c.flac'

        $global:Updated = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName PwshMusicTools Import-TagLibSharp { }
        Mock -ModuleName PwshMusicTools Get-AudioTagUpdate {
            if ($LiteralPath -like '*01 a.flac') { "Xiph DATE: '1991/1991' -> '1991'" }
        }
        Mock -ModuleName PwshMusicTools Invoke-AudioTagUpdate { $global:Updated.Add($LiteralPath) }
    }

    AfterEach {
        Remove-TestDir -Path $script:root
        Remove-Variable -Name Updated -Scope Global -ErrorAction SilentlyContinue
    }

    It 'checks only the audio files directly in a folder without -Recurse' {
        Update-AudioTag -FixYears -Path $album -Confirm:$false 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioTagUpdate -Times 2 -Exactly
        Should -Invoke -ModuleName PwshMusicTools Get-AudioTagUpdate -Times 0 -ParameterFilter { $LiteralPath -like '*.jpg' -or $LiteralPath -like '*CD2*' }
    }

    It 'searches sub-folders with -Recurse' {
        Update-AudioTag -FixYears -Path $album -Recurse -Confirm:$false 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioTagUpdate -Times 3 -Exactly
    }

    It 'accepts files from the pipeline and checks each once' {
        Get-Item -LiteralPath $a, $b, $a | Update-AudioTag -FixYears -Confirm:$false 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioTagUpdate -Times 2 -Exactly
    }

    It 'updates only files that need it and reports them' {
        $r = @(Update-AudioTag -FixYears -Path $album -Confirm:$false 6>$null)

        $r.Count       | Should -Be 1
        $r[0].Path     | Should -Be $a
        $r[0].Changes  | Should -Be @("Xiph DATE: '1991/1991' -> '1991'")
        $r[0].Updated | Should -BeTrue
        $global:Updated | Should -Be @($a)
    }

    It 'warns and does nothing when no fix switch is given' {
        $w = Update-AudioTag -Path $album -Confirm:$false 3>&1 6>$null | Out-String

        $w | Should -Match 'no fix was requested'
        Should -Invoke -ModuleName PwshMusicTools Import-TagLibSharp -Times 0
        Should -Invoke -ModuleName PwshMusicTools Get-AudioTagUpdate -Times 0
    }

    It 'passes -FixYears and -StripDates through to the check and the update' {
        Update-AudioTag -Path $album -FixYears -StripDates -Confirm:$false 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioTagUpdate -Times 2 -Exactly -ParameterFilter { $FixYears -and $StripDates }
        Should -Invoke -ModuleName PwshMusicTools Invoke-AudioTagUpdate -Times 1 -Exactly -ParameterFilter { $FixYears -and $StripDates }
    }

    It 'passes only the switches given' {
        Update-AudioTag -Path $album -StripDates -Confirm:$false 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioTagUpdate -Times 0 -ParameterFilter { $FixYears }
        Should -Invoke -ModuleName PwshMusicTools Get-AudioTagUpdate -Times 2 -Exactly -ParameterFilter { $StripDates }
    }

    It 'does not touch ratings unless -RemoveRating is given' {
        Update-AudioTag -FixYears -Path $album -Confirm:$false 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioTagUpdate -Times 0 -ParameterFilter { $RemoveRating }
        Should -Invoke -ModuleName PwshMusicTools Invoke-AudioTagUpdate -Times 0 -ParameterFilter { $RemoveRating }
    }

    It 'passes -RemoveRating through to the check and the update' {
        Update-AudioTag -Path $album -RemoveRating -Confirm:$false 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Get-AudioTagUpdate -Times 2 -Exactly -ParameterFilter { $RemoveRating }
        Should -Invoke -ModuleName PwshMusicTools Invoke-AudioTagUpdate -Times 1 -Exactly -ParameterFilter { $RemoveRating }
    }

    It 'changes nothing under -WhatIf' {
        $r = @(Update-AudioTag -FixYears -Path $album -WhatIf 6>$null)

        $r.Count       | Should -Be 1
        $r[0].Updated | Should -BeFalse
        Should -Invoke -ModuleName PwshMusicTools Invoke-AudioTagUpdate -Times 0
    }

    It 'confirms once for the whole batch' {
        Mock -ModuleName PwshMusicTools Get-AudioTagUpdate { 'Rating removed: Xiph RATING = 80' }
        Mock -ModuleName PwshMusicTools Confirm-ShouldProcess { $true }

        Update-AudioTag -Path $album -Recurse -RemoveRating 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Confirm-ShouldProcess -Times 1 -Exactly
        $global:Updated.Count | Should -Be 3
    }

    It 'changes nothing when the prompt is declined' {
        Mock -ModuleName PwshMusicTools Confirm-ShouldProcess { $false }

        $r = @(Update-AudioTag -FixYears -Path $album 6>$null)

        $r[0].Updated | Should -BeFalse
        Should -Invoke -ModuleName PwshMusicTools Invoke-AudioTagUpdate -Times 0
    }

    It 'does not prompt or load TagLib when there is nothing to check' {
        Mock -ModuleName PwshMusicTools Confirm-ShouldProcess { $true }
        $empty = Join-Path $root 'Empty'
        New-Item -ItemType Directory -Path $empty | Out-Null

        Update-AudioTag -FixYears -Path $empty 6>$null | Out-Null

        Should -Invoke -ModuleName PwshMusicTools Import-TagLibSharp -Times 0
        Should -Invoke -ModuleName PwshMusicTools Confirm-ShouldProcess -Times 0
    }

    It 'does not prompt when no file needs a fix' {
        Mock -ModuleName PwshMusicTools Get-AudioTagUpdate { }
        Mock -ModuleName PwshMusicTools Confirm-ShouldProcess { $true }

        $out = Update-AudioTag -FixYears -Path $album 6>&1 | Out-String

        Should -Invoke -ModuleName PwshMusicTools Confirm-ShouldProcess -Times 0
        $out | Should -Match 'nothing to fix'
    }

    It 'warns and carries on when a file cannot be read or written' {
        Mock -ModuleName PwshMusicTools Get-AudioTagUpdate {
            if ($LiteralPath -like '*02 b.mp3') { throw 'corrupt' }
            "Xiph DATE: '0000' -> (removed)"
        }
        Mock -ModuleName PwshMusicTools Invoke-AudioTagUpdate { throw 'locked' }

        $out = @(Update-AudioTag -FixYears -Path $album -Confirm:$false 3>&1 6>$null)
        $warn = @($out | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
        $r = @($out | Where-Object { $_ -isnot [System.Management.Automation.WarningRecord] })

        $warn.Count    | Should -Be 2
        $r.Count       | Should -Be 1
        $r[0].Updated | Should -BeFalse
    }

    It 'writes an error for a missing path and still processes the rest' {
        $out = @(Update-AudioTag -FixYears -Path (Join-Path $root 'nope.flac'), $a -Confirm:$false -ErrorVariable err -ErrorAction SilentlyContinue 6>$null)

        $err.Count | Should -BeGreaterThan 0
        $out.Count | Should -Be 1
    }
}

Describe 'Update-AudioTag on real files' -Skip:(-not $tagLibCached) {

    BeforeAll {
        InModuleScope PwshMusicTools { Import-TagLibSharp }

        # A minimal FLAC: 'fLaC' + a last-block STREAMINFO (44.1 kHz, 2 ch, 16-bit).
        function New-MinimalFlac {
            param([string] $Path)
            $bytes = [System.Collections.Generic.List[byte]]::new()
            $bytes.AddRange([System.Text.Encoding]::ASCII.GetBytes('fLaC'))
            $bytes.AddRange([byte[]](0x80, 0, 0, 34))
            $si = [byte[]]::new(34)
            $si[0] = 0x10; $si[2] = 0x10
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

    It 'fixes FLAC year fields and removes ratings only with -RemoveRating' {
        $path = Join-Path $root 'a.flac'
        New-MinimalFlac -Path $path
        $f = [TagLib.File]::Create($path)
        try {
            $x = $f.GetTag([TagLib.TagTypes]::Xiph, $true)
            $x.Title = 'Song'
            $x.SetField('DATE', [string[]]@('1991/1991'))
            $x.SetField('ORIGINALDATE', [string[]]@('0000'))
            $x.SetField('YEAR', [string[]]@('1985'))
            $x.SetField('RATING', [string[]]@('80'))
            $f.Save()
        } finally { $f.Dispose() }

        $r = @(Update-AudioTag -Path $path -FixYears -Confirm:$false 6>$null)
        $r[0].Changes.Count | Should -Be 2

        $f = [TagLib.File]::Create($path)
        try {
            $x = $f.GetTag([TagLib.TagTypes]::Xiph, $false)
            $x.GetField('DATE')                | Should -Be @('1991')
            @($x.GetField('ORIGINALDATE')).Count | Should -Be 0
            $x.GetField('YEAR')                | Should -Be @('1985')
            $x.GetField('RATING')              | Should -Be @('80')
            $f.Tag.Title                       | Should -Be 'Song'
        } finally { $f.Dispose() }

        $r = @(Update-AudioTag -Path $path -RemoveRating -Confirm:$false 6>$null)
        $r[0].Changes | Should -Be @('Rating removed: Xiph RATING = 80')

        $again = @(Update-AudioTag -Path $path -RemoveRating -Confirm:$false 6>$null)
        $again.Count | Should -Be 0
    }

    It 'fixes ID3v2 year frames in an MP3' {
        $path = Join-Path $root 'a.mp3'
        New-MinimalMp3 -Path $path
        $f = [TagLib.File]::Create($path)
        try {
            $id3 = $f.GetTag([TagLib.TagTypes]::Id3v2, $true)
            $id3.Version = 4
            $id3.Title = 'Song'
            $id3.SetTextFrame('TDRC', [string[]]@('01-1991'))
            $id3.SetTextFrame('TDOR', [string[]]@('1979/1991'))
            $f.Save()
        } finally { $f.Dispose() }

        # -FixYears alone leaves the date in TDRC and fixes TDOR.
        $r = @(Update-AudioTag -Path $path -FixYears -Confirm:$false 6>$null)
        $r[0].Changes | Should -Be @("ID3v2 TDOR: '1979/1991' -> '1979'")

        $r = @(Update-AudioTag -Path $path -StripDates -Confirm:$false 6>$null)
        $r[0].Changes | Should -Be @("ID3v2 TDRC: '01-1991' -> '1991'")

        $f = [TagLib.File]::Create($path)
        try {
            $id3 = $f.GetTag([TagLib.TagTypes]::Id3v2, $false)
            $text = { param($id) @(foreach ($fr in $id3) { $fr }) | Where-Object { $_.FrameId.ToString([TagLib.StringType]::Latin1) -eq $id } | ForEach-Object { $_.Text } }
            & $text 'TDRC' | Should -Be @('1991')
            & $text 'TDOR' | Should -Be @('1979')
            $f.Tag.Year  | Should -Be 1991
            $f.Tag.Title | Should -Be 'Song'
        } finally { $f.Dispose() }
    }
}
