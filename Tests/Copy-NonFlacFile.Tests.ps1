BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools
    function New-Content {
        param([string]$Dir, [string]$Name, [string]$Text = 'data', $Time = $null)
        if (-not (Test-Path -LiteralPath $Dir)) { New-Item -ItemType Directory -Path $Dir -Force | Out-Null }
        $p = Join-Path $Dir $Name
        [System.IO.File]::WriteAllText($p, $Text)
        if ($Time) { [System.IO.File]::SetLastWriteTimeUtc($p, $Time) }
        return $p
    }
    function Get-RelFiles {
        param([string]$Dir)
        if (-not (Test-Path -LiteralPath $Dir)) { return @() }
        @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Force | ForEach-Object {
                [System.IO.Path]::GetRelativePath($Dir, $_.FullName) } | Sort-Object)
    }
}

Describe 'Copy-NonFlacFile' {
    BeforeEach {
        $script:root = New-TestDir
        $script:src  = Join-Path $root 'src'
        $script:dst  = Join-Path $root 'dst'
        New-Item -ItemType Directory -Path $src | Out-Null
    }
    AfterEach {
        Remove-TestDir -Path $script:root
    }

    It 'is exported by the module' {
        (Get-Command Copy-NonFlacFile -Module PwshMusicTools).Name | Should -Be 'Copy-NonFlacFile'
    }

    It 'skips flac by default, case-insensitively, and keeps the tree' {
        New-Content "$src\A\Album" '01.mp3' | Out-Null
        New-Content "$src\A\Album" '01.flac' | Out-Null
        New-Content "$src\A\Album" '02.FLAC' | Out-Null
        New-Content "$src\A\Album" 'cover.jpg' | Out-Null
        $r = Copy-NonFlacFile -Source $src -Destination $dst 6>$null
        Get-RelFiles $dst | Should -Be @('A\Album\01.mp3', 'A\Album\cover.jpg')
        $r.Copied | Should -Be 2
        $r.Excluded | Should -Be 2
        $r.Failed | Should -Be 0
        $r.Partial | Should -BeFalse
        @($r).Count | Should -Be 1
    }

    It 'replaces the default with several extensions, with or without the dot' {
        New-Content $src 'a.mp3' | Out-Null
        New-Content $src 'b.jpg' | Out-Null
        New-Content $src 'c.flac' | Out-Null
        New-Content $src 'd.Mp3' | Out-Null
        Copy-NonFlacFile -Source $src -Destination $dst -ExcludeExtension 'mp3', '.JPG' 6>$null | Out-Null
        Get-RelFiles $dst | Should -Be @('c.flac')
    }

    It 'copies everything when the exclusion list is empty' {
        New-Content $src 'a.mp3' | Out-Null
        New-Content $src 'c.flac' | Out-Null
        Copy-NonFlacFile -Source $src -Destination $dst -ExcludeExtension @() 6>$null | Out-Null
        Get-RelFiles $dst | Should -Be @('a.mp3', 'c.flac')
    }

    It 'copies bracketed folder and file names literally (Copy-Item -Path would treat them as wildcards)' {
        New-Content "$src\[Bear Family]\Album [LP67]" 'Album [LP67].cue' 'cue' | Out-Null
        New-Content "$src\[Bear Family]\Album [LP67]" '01 [x].mp3' 'mp3' | Out-Null
        New-Content "$src\[Bear Family]\Album [LP67]" 'a.mp3' 'a' | Out-Null
        $r = Copy-NonFlacFile -Source $src -Destination $dst 6>$null
        $r.Failed | Should -Be 0
        Get-RelFiles $dst | Should -Be @('[Bear Family]\Album [LP67]\01 [x].mp3', '[Bear Family]\Album [LP67]\a.mp3', '[Bear Family]\Album [LP67]\Album [LP67].cue')
        Get-Content -LiteralPath "$dst\[Bear Family]\Album [LP67]\Album [LP67].cue" -Raw | Should -Be 'cue'
    }

    It 'accepts a bracketed -Source and -Destination literally' {
        $s = Join-Path $root 'in [1]'
        New-Content $s 'a.mp3' | Out-Null
        Copy-NonFlacFile -Source $s -Destination (Join-Path $root 'out [1]') 6>$null | Out-Null
        Test-Path -LiteralPath (Join-Path $root 'out [1]\a.mp3') | Should -BeTrue
    }

    It 'skips hidden files by default and copies them with -IncludeHidden' {
        $h = New-Content $src 'h.mp3'
        (Get-Item -LiteralPath $h).Attributes = 'Hidden'
        New-Content $src 'v.mp3' | Out-Null
        $r = Copy-NonFlacFile -Source $src -Destination $dst 6>$null
        Get-RelFiles $dst | Should -Be @('v.mp3')
        $r.SkippedHidden | Should -Be 1
        Copy-NonFlacFile -Source $src -Destination $dst -IncludeHidden 6>$null | Out-Null
        Get-RelFiles $dst | Should -Be @('h.mp3', 'v.mp3')
    }

    It 'creates only folders that receive a file' {
        New-Content "$src\OnlyFlac" 'a.flac' | Out-Null
        New-Content "$src\Mixed" 'a.flac' | Out-Null
        New-Content "$src\Mixed" 'a.mp3' | Out-Null
        Copy-NonFlacFile -Source $src -Destination $dst 6>$null | Out-Null
        Test-Path -LiteralPath "$dst\Mixed" | Should -BeTrue
        Test-Path -LiteralPath "$dst\OnlyFlac" | Should -BeFalse
    }

    It 'skips unchanged files on a second run' {
        New-Content $src 'a.mp3' | Out-Null
        Copy-NonFlacFile -Source $src -Destination $dst 6>$null | Out-Null
        $r = Copy-NonFlacFile -Source $src -Destination $dst 6>$null
        $r.Copied | Should -Be 0
        $r.SkippedUnchanged | Should -Be 1
    }

    It 're-copies a changed source and preserves its modified time' {
        $old = [DateTime]::UtcNow.AddDays(-5)
        New-Content $src 'a.mp3' 'one' $old | Out-Null
        Copy-NonFlacFile -Source $src -Destination $dst 6>$null | Out-Null
        New-Content $src 'a.mp3' 'two-longer' ([DateTime]::UtcNow.AddDays(-1)) | Out-Null
        $r = Copy-NonFlacFile -Source $src -Destination $dst 6>$null
        $r.Copied | Should -Be 1
        Get-Content -LiteralPath "$dst\a.mp3" -Raw | Should -Be 'two-longer'
        [Math]::Abs(((Get-Item -LiteralPath "$dst\a.mp3").LastWriteTimeUtc - (Get-Item -LiteralPath "$src\a.mp3").LastWriteTimeUtc).TotalSeconds) | Should -BeLessThan 2
    }

    It 'does not overwrite a newer destination without -Force, and does with it' {
        New-Content $src 'a.mp3' 'source' ([DateTime]::UtcNow.AddDays(-5)) | Out-Null
        New-Content $dst 'a.mp3' 'newer-dest' ([DateTime]::UtcNow) | Out-Null
        $r = Copy-NonFlacFile -Source $src -Destination $dst 6>$null
        $r.SkippedNewer | Should -Be 1
        Get-Content -LiteralPath "$dst\a.mp3" -Raw | Should -Be 'newer-dest'
        $r = Copy-NonFlacFile -Source $src -Destination $dst -Force 6>$null
        $r.Copied | Should -Be 1
        Get-Content -LiteralPath "$dst\a.mp3" -Raw | Should -Be 'source'
    }

    It 'does not recurse into a destination inside the source' {
        New-Content $src 'a.mp3' | Out-Null
        $inner = Join-Path $src 'out'
        $r1 = Copy-NonFlacFile -Source $src -Destination $inner 6>$null
        $r2 = Copy-NonFlacFile -Source $src -Destination $inner 6>$null
        $r1.Copied | Should -Be 1
        $r2.Copied | Should -Be 0
        $r2.SkippedUnchanged | Should -Be 1
        Get-RelFiles $src | Should -Be @('a.mp3', 'out\a.mp3')
    }

    It 'refuses a destination equal to the source, before copying' {
        New-Content $src 'a.mp3' | Out-Null
        { Copy-NonFlacFile -Source $src -Destination "$src\" 6>$null } | Should -Throw '*same folder*'
        Get-RelFiles $src | Should -Be @('a.mp3')
    }

    It 'errors clearly for a missing source and writes nothing' {
        { Copy-NonFlacFile -Source (Join-Path $root 'nope') -Destination $dst 6>$null } | Should -Throw '*not an existing folder*'
        Test-Path -LiteralPath $dst | Should -BeFalse
    }

    It 'does not follow junctions' {
        $outside = Join-Path $root 'outside'
        New-Content $outside 'secret.mp3' | Out-Null
        New-Content $src 'a.mp3' | Out-Null
        New-Item -ItemType Junction -Path (Join-Path $src 'link') -Target $outside | Out-Null
        Copy-NonFlacFile -Source $src -Destination $dst 6>$null | Out-Null
        Get-RelFiles $dst | Should -Be @('a.mp3')
    }

    It 'merges several sources and lets the first win on a clash, with a warning' {
        $s2 = Join-Path $root 'src2'
        New-Content $src 'same.mp3' 'first' | Out-Null
        New-Content $src 'one.mp3' | Out-Null
        New-Content $s2 'same.mp3' 'second' | Out-Null
        New-Content $s2 'two.mp3' | Out-Null
        $r = Copy-NonFlacFile -Source $src, $s2 -Destination $dst -WarningVariable w -WarningAction SilentlyContinue 6>$null
        Get-RelFiles $dst | Should -Be @('one.mp3', 'same.mp3', 'two.mp3')
        Get-Content -LiteralPath "$dst\same.mp3" -Raw | Should -Be 'first'
        $r.SkippedDuplicate | Should -Be 1
        ($w -join ' ') | Should -BeLike '*already taken*'
    }

    It 'accepts sources from the pipeline into one summary' {
        $s2 = Join-Path $root 'src2'
        New-Content $src 'one.mp3' | Out-Null
        New-Content $s2 'two.mp3' | Out-Null
        $r = @(Get-Item -LiteralPath $src, $s2 | Copy-NonFlacFile -Destination $dst 6>$null)
        $r.Count | Should -Be 1
        $r[0].Copied | Should -Be 2
    }

    It 'warns for a file that cannot be copied and carries on' {
        New-Content $src 'a.mp3' 'new-longer-content' | Out-Null
        New-Content $src 'b.mp3' 'bbb' | Out-Null
        New-Content $dst 'a.mp3' 'x' ([DateTime]::UtcNow.AddDays(-9)) | Out-Null
        $lock = [System.IO.File]::Open("$dst\a.mp3", 'Open', 'ReadWrite', 'None')
        try {
            $r = Copy-NonFlacFile -Source $src -Destination $dst -WarningVariable w -WarningAction SilentlyContinue 6>$null
        }
        finally { $lock.Dispose() }
        $r.Failed | Should -Be 1
        $r.Copied | Should -Be 1
        Test-Path -LiteralPath "$dst\b.mp3" | Should -BeTrue
        ($w -join ' ') | Should -BeLike '*failed to copy*'
    }

    It 'copies and creates nothing under -WhatIf but still reports and counts' {
        New-Content "$src\A" 'a.mp3' | Out-Null
        New-Content "$src\A" 'a.flac' | Out-Null
        $csv = Join-Path $root 'r.csv'
        $r = Copy-NonFlacFile -Source $src -Destination $dst -WhatIf -ReportPath $csv 6>$null
        Test-Path -LiteralPath $dst | Should -BeFalse
        $r.Copied | Should -Be 0
        $r.WouldCopy | Should -Be 1
        $r.Excluded | Should -Be 1
        $rows = @(Import-Csv -LiteralPath $csv)
        $rows.Count | Should -Be 2
        ($rows | Where-Object Action -eq 'WouldCopy').Count | Should -Be 1
    }

    It 'writes one verbose line per file with its action' {
        New-Content $src 'a.mp3' | Out-Null
        New-Content $src 'b.flac' | Out-Null
        $out = Copy-NonFlacFile -Source $src -Destination $dst -Verbose 4>&1 6>$null
        $v = @($out | Where-Object { $_ -is [System.Management.Automation.VerboseRecord] } | ForEach-Object Message)
        ($v | Where-Object { $_ -like 'Copied: *a.mp3*' }).Count | Should -Be 1
        ($v | Where-Object { $_ -like 'Excluded: *b.flac*' }).Count | Should -Be 1
    }

    It 'reports progress with percentages and the folder, and completes it' {
        Mock -ModuleName PwshMusicTools Write-Progress {}
        New-Content "$src\One" 'a.mp3' | Out-Null
        New-Content "$src\Two" 'b.mp3' | Out-Null
        Copy-NonFlacFile -Source $src -Destination $dst 6>$null | Out-Null
        Should -Invoke -ModuleName PwshMusicTools Write-Progress -ParameterFilter { $Status -like '*\One' -and $PercentComplete -ge 0 -and $PercentComplete -le 100 }
        Should -Invoke -ModuleName PwshMusicTools Write-Progress -ParameterFilter { $Status -like '*\Two' -and $PercentComplete -eq 50 -and $CurrentOperation -like 'Copied 1*' }
        Should -Invoke -ModuleName PwshMusicTools Write-Progress -ParameterFilter { $Completed }
    }

    It 'completes progress and still writes the report when the run throws' {
        Mock -ModuleName PwshMusicTools Write-Progress { if (-not $Completed) { throw 'boom' } }
        New-Content $src 'a.mp3' | Out-Null
        $csv = Join-Path $root 'r.csv'
        { Copy-NonFlacFile -Source $src -Destination $dst -ReportPath $csv 6>$null } | Should -Throw '*boom*'
        Should -Invoke -ModuleName PwshMusicTools Write-Progress -ParameterFilter { $Completed }
        Test-Path -LiteralPath $csv | Should -BeTrue
    }

    It 'writes the CSV report with the expected columns' {
        New-Content $src 'a.mp3' | Out-Null
        New-Content $src 'b.flac' | Out-Null
        $csv = Join-Path $root 'r.csv'
        Copy-NonFlacFile -Source $src -Destination $dst -ReportPath $csv 6>$null | Out-Null
        $rows = @(Import-Csv -LiteralPath $csv)
        $rows.Count | Should -Be 2
        ($rows[0].PSObject.Properties.Name -join ',') | Should -Be 'SourcePath,DestinationPath,Action,Note'
        ($rows | Where-Object Action -eq 'Copied').SourcePath | Should -Be (Join-Path $src 'a.mp3')
    }

    It 'fails on a bad -ReportPath before copying anything' {
        New-Content $src 'a.mp3' | Out-Null
        { Copy-NonFlacFile -Source $src -Destination $dst -ReportPath (Join-Path $root 'nofolder\r.csv') 6>$null } | Should -Throw '*ReportPath*'
        Test-Path -LiteralPath $dst | Should -BeFalse
    }
}
