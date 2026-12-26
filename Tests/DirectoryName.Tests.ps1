BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools
}

Describe 'ConvertFrom-DirectoryName (private)' {

    It 'parses "Artist - Album (stuff) [2026] [FLAC]"' {
        InModuleScope PwshMusicTools {
            $p = ConvertFrom-DirectoryName -Path 'C:\In\Some Band - Great Album (some other stuff) [2026] [FLAC]'
            $p.Year | Should -Be 2026
            $p.Interpretations[0].Artist | Should -Be 'Some Band'
            $p.Interpretations[0].Album | Should -Be 'Great Album'
            $p.Interpretations[0].Forms | Should -Contain 'great album'
            $p.Interpretations[0].Forms | Should -Contain 'great album some other stuff'
            $p.TagCount | Should -Be 2
        }
    }
    It 'takes the artist from the parent folder for "Year Album"' {
        InModuleScope PwshMusicTools {
            $p = ConvertFrom-DirectoryName -Path 'D:\Lib\Some Band\2026 Great Album'
            $p.Year | Should -Be 2026
            $p.Interpretations[0].Artist | Should -Be 'Some Band'
            $p.Interpretations[0].Album | Should -Be 'Great Album'
        }
    }
    It 'keeps a " - " inside a year-prefixed album under an artist folder' {
        InModuleScope PwshMusicTools {
            $p = ConvertFrom-DirectoryName -Path 'E:\Flac\Black Castle\2004 A Day In Black & White - Black Castle'
            $p.Interpretations[0].Artist | Should -Be 'Black Castle'
            $p.Interpretations[0].Album | Should -Be 'A Day In Black & White - Black Castle'
        }
    }
    It 'handles Artist - Year - Album, Album (Year) and a bare album name' {
        InModuleScope PwshMusicTools {
            $a = ConvertFrom-DirectoryName -Path 'Some Band - 2026 - Great Album'
            $a.Year | Should -Be 2026; $a.Interpretations[0].Album | Should -Be 'Great Album'
            $b = ConvertFrom-DirectoryName -Path 'Great Album (2026)'
            $b.Year | Should -Be 2026; $b.Interpretations[0].Artist | Should -Be ''
            $c = ConvertFrom-DirectoryName -Path 'Great Album'
            $c.Year | Should -BeNullOrEmpty
        }
    }
    It 'does not read a year range as a year' {
        InModuleScope PwshMusicTools {
            $p = ConvertFrom-DirectoryName -Path 'E:\MP3\Band\The Last Time Around 1970-1982'
            $p.Year | Should -BeNullOrEmpty
        }
    }
    It 'strips format, edition and code tags and treats other brackets as optional' {
        InModuleScope PwshMusicTools {
            (ConvertFrom-DirectoryName 'X\Band\Album [FLAC] [24bit 96kHz] (Deluxe Edition) [LP67] [320] [V0] [WEB]').TagCount | Should -Be 7
            $p = ConvertFrom-DirectoryName 'X\Band\Album [Bear Family]'
            $p.Interpretations[0].Forms | Should -Be @('album', 'album bear family')
        }
    }
    It 'does not take the year of a remaster tag' {
        InModuleScope PwshMusicTools {
            (ConvertFrom-DirectoryName 'X\Band\Album [2003 Remaster]').Year | Should -BeNullOrEmpty
        }
    }
    It 'reads trailing "Album 2007" as a year' {
        InModuleScope PwshMusicTools {
            (ConvertFrom-DirectoryName 'X\Band - Album 2007').Year | Should -Be 2007
        }
    }
    It 'returns two readings when a year-less folder has both a prefix and a parent' {
        InModuleScope PwshMusicTools {
            $p = ConvertFrom-DirectoryName 'X\Band\Band - Album'
            $p.Interpretations.Count | Should -Be 2
        }
    }
}

Describe 'ConvertTo-NameKey and Get-SequelMarker (private)' {
    It 'normalises case, accents, ampersand, apostrophes and a leading The' {
        InModuleScope PwshMusicTools {
            ConvertTo-NameKey 'The Beyoncé & Co''s  Hits!' | Should -Be 'beyonce and cos hits'
            ConvertTo-NameKey '' | Should -Be ''
        }
    }
    It 'extracts sequel markers' {
        InModuleScope PwshMusicTools {
            @(Get-SequelMarker 'alone ii the home recordings') | Should -Be @('n2')
            @(Get-SequelMarker 'alone iii the pinkerton years') | Should -Be @('n3')
            @(Get-SequelMarker 'alone the home recordings') | Should -BeNullOrEmpty
            @(Get-SequelMarker 'bootleg series vol 11 the basement tapes') | Should -Be @('n11')
            @(Get-SequelMarker 'hits part 2') | Should -Be @('n2')
            @(Get-SequelMarker 'album disc 2') | Should -Be @('d2')
            @(Get-SequelMarker 'album cd1') | Should -Be @('d1')
            @(Get-SequelMarker 'now thats what i call music 45') | Should -Be @('n45')
            @(Get-SequelMarker 'enema of the state 1999') | Should -BeNullOrEmpty
        }
    }
}

Describe 'Resolve-DirectoryInput (private)' {
    It 'counts files as skipped and de-duplicates' {
        InModuleScope PwshMusicTools {
            $in = @(
                [pscustomobject]@{ FullName = 'C:\a\b'; PSIsContainer = $true }
                [pscustomobject]@{ FullName = 'c:\A\B\'; PSIsContainer = $true }
                [pscustomobject]@{ FullName = 'C:\a\f.flac'; PSIsContainer = $false }
                'C:\a\c'
                $null
            )
            $r = Resolve-DirectoryInput -InputObject $in
            $r.Paths | Should -Be @('C:\a\b', 'C:\a\c')
            $r.Skipped | Should -Be 1
        }
    }
}
