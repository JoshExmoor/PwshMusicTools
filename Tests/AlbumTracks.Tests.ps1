BeforeAll {
    . $PSScriptRoot/TestHelpers.ps1
    Import-PwshMusicTools
}

Describe 'AlbumTracks helpers' {

    Context 'Get-TrackInfo' {

        It 'reads a plain leading track number and title' {
            InModuleScope PwshMusicTools {
                $i = Get-TrackInfo -Name '01 - Ooh.flac'
                $i.Value | Should -Be 1
                $i.Title | Should -Be 'ooh'
                $i.Key   | Should -Be 'ooh'
            }
        }

        It 'reads 1-01 as 101' {
            InModuleScope PwshMusicTools {
                (Get-TrackInfo -Name '1-01 - Title.flac').Value | Should -Be 101
                (Get-TrackInfo -Name '1-01 - Title.flac').Title | Should -Be 'title'
            }
        }

        It 'keeps 101 and 223 as they are' {
            InModuleScope PwshMusicTools {
                (Get-TrackInfo -Name '101 - Ring Ring.flac').Value | Should -Be 101
                (Get-TrackInfo -Name '101 - Ring Ring.flac').Title | Should -Be 'ring ring'
                (Get-TrackInfo -Name '223 - X.flac').Value | Should -Be 223
            }
        }

        It 'ignores a trailing feat. credit, bracketed or not' {
            InModuleScope PwshMusicTools {
                $a = Get-TrackInfo -Name '01 - Chuuch! feat. J Prince.flac'
                $b = Get-TrackInfo -Name '01 - Chuuch!!! (feat. J. Prince).mp3'
                $a.Key | Should -Be 'chuuch'
                $b.Key | Should -Be $a.Key
                (Get-TrackInfo -Name '03 - Featuring Nobody.flac').Key | Should -Be 'featuringnobody'
            }
        }
        It 'gives the same key for accented and unaccented titles' {
            InModuleScope PwshMusicTools {
                (Get-TrackInfo -Name '01 - Beyoncé.flac').Key | Should -Be (Get-TrackInfo -Name '01 - Beyonce.mp3').Key
            }
        }

        It 'puts bracketed tags in Tags and keeps them out of the key' {
            InModuleScope PwshMusicTools {
                $i = Get-TrackInfo -Name '03 - Song [Remastered] (Take 4).flac'
                $i.Tags | Should -Be @('remastered', 'take 4')
                $i.Key  | Should -Be 'song'
                $i.Title | Should -Be 'song'
            }
        }

        It 'keeps a numeric title after the track number' {
            InModuleScope PwshMusicTools {
                $i = Get-TrackInfo -Name '02 - 22.flac'
                $i.Value | Should -Be 2
                $i.Title | Should -Be '22'
            }
        }

        It 'does not read a year as a track number' {
            InModuleScope PwshMusicTools {
                $i = Get-TrackInfo -Name '1979.flac'
                $i.Value | Should -BeNullOrEmpty
                $i.Title | Should -Be '1979'
            }
        }

        It 'falls back to the tag-kept title when only tags remain' {
            InModuleScope PwshMusicTools {
                $i = Get-TrackInfo -Name '04 - (Intro).flac'
                $i.Title | Should -Be 'intro'
                $i.Tags  | Should -Be @('intro')
            }
        }
    }

    Context 'Get-DiscFolderNumber' {

        It 'returns the number for disc and volume folders' {
            InModuleScope PwshMusicTools {
                Get-DiscFolderNumber -Name 'CD1'      | Should -Be 1
                Get-DiscFolderNumber -Name 'Disc 2'   | Should -Be 2
                Get-DiscFolderNumber -Name 'Volume 3' | Should -Be 3
                Get-DiscFolderNumber -Name 'Vol. 4'   | Should -Be 4
            }
        }

        It 'returns null for other folder names' {
            InModuleScope PwshMusicTools {
                Get-DiscFolderNumber -Name 'Bonus'       | Should -BeNullOrEmpty
                Get-DiscFolderNumber -Name 'CDs'         | Should -BeNullOrEmpty
                Get-DiscFolderNumber -Name 'Discography' | Should -BeNullOrEmpty
            }
        }
    }

    It 'does not export the helpers' {
        Get-Command -Module PwshMusicTools -Name Get-TrackInfo, ConvertTo-TitleKey, Get-DiscFolderNumber -ErrorAction SilentlyContinue |
            Should -BeNullOrEmpty
    }
}
