function Find-MixedAudioDirectory {
<#
.SYNOPSIS
    Find folders that hold audio files of two different formats (by default
    MP3 and Opus) side by side.

.DESCRIPTION
    Find-MixedAudioDirectory searches each -Path and all of its sub-folders for
    folders that directly contain at least one file with each of the two
    -Extension values, for example an album folder holding both MP3 and Opus
    copies of its tracks. Only a folder's own files count, not its sub-folders'.

    What it returns depends on the switch:
      -Directories   (default) the mixed folders, as DirectoryInfo objects.
      -Files         every file with either extension in the mixed folders, as
                     FileInfo objects.
      -MatchingFiles only the files whose name, apart from the extension, also
                     exists with the other extension in the same folder
                     ('01 Song.mp3' and '01 Song.opus'). Both files of each pair
                     are returned, as FileInfo objects.
    Names and extensions are compared case-insensitively.

    The output can be piped to other commands, e.g. to Remove-Item to delete the
    MP3 copy of every track that also exists as Opus (preview with -WhatIf).
    The command itself only reads.

.PARAMETER Path
    One or more folders to search (with all their sub-folders). Accepts pipeline
    input, e.g. from Get-Item or Get-ChildItem -Directory.

.PARAMETER Extension
    The two extensions to look for, with or without the leading dot. Defaults to
    mp3 and opus.

.PARAMETER Directories
    Return the mixed folders. This is the default.

.PARAMETER Files
    Return every file with either extension in the mixed folders.

.PARAMETER MatchingFiles
    Return only the files that have a same-named counterpart with the other
    extension in the same folder.

.OUTPUTS
    System.IO.DirectoryInfo (-Directories) or System.IO.FileInfo (-Files,
    -MatchingFiles), sorted by folder and then by name.

.EXAMPLE
    Find-MixedAudioDirectory -Path 'E:\Music'

    Lists every folder under E:\Music holding both MP3 and Opus files.

.EXAMPLE
    Find-MixedAudioDirectory -Path 'E:\Music' -Extension flac, mp3 -Files

    Lists every FLAC and MP3 file in folders that hold both.

.EXAMPLE
    Find-MixedAudioDirectory -Path 'E:\Music' -MatchingFiles |
        Where-Object Extension -eq '.mp3' | Remove-Item -WhatIf

    Previews deleting the MP3 copy of every track that also exists as Opus.
#>
    [CmdletBinding(DefaultParameterSetName = 'Directories')]
    [OutputType([System.IO.DirectoryInfo], ParameterSetName = 'Directories')]
    [OutputType([System.IO.FileInfo], ParameterSetName = ('Files', 'MatchingFiles'))]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName')]
        [string[]] $Path,

        [ValidateCount(2, 2)]
        [ValidateNotNullOrEmpty()]
        [string[]] $Extension = @('mp3', 'opus'),

        [Parameter(ParameterSetName = 'Directories')]
        [switch] $Directories,

        [Parameter(Mandatory, ParameterSetName = 'Files')]
        [switch] $Files,

        [Parameter(Mandatory, ParameterSetName = 'MatchingFiles')]
        [switch] $MatchingFiles
    )

    begin {
        # Normalize to '.ext', lower-case, for case-insensitive comparison.
        $ext = @($Extension | ForEach-Object { '.' + $_.Trim().TrimStart('.').ToLowerInvariant() })
        if ($ext[0] -eq $ext[1]) {
            throw "Find-MixedAudioDirectory: -Extension needs two different extensions, got '$($Extension -join "', '")'."
        }
        # Folders already reported, so overlapping -Path values do not repeat them.
        $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    }

    process {
        foreach ($p in $Path) {
            $root = Get-Item -LiteralPath $p -ErrorAction SilentlyContinue
            if (-not $root -or -not $root.PSIsContainer) {
                Write-Error "Find-MixedAudioDirectory: '$p' is not a folder."
                continue
            }

            # One walk of the whole tree; group the two kinds of file by folder.
            $byDir = @{}
            foreach ($f in (Get-ChildItem -LiteralPath $root.FullName -File -Recurse -ErrorAction SilentlyContinue)) {
                $e = $f.Extension.ToLowerInvariant()
                if ($e -ne $ext[0] -and $e -ne $ext[1]) { continue }
                $d = $f.DirectoryName
                if (-not $byDir.ContainsKey($d)) {
                    $byDir[$d] = @{
                        $ext[0] = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
                        $ext[1] = [System.Collections.Generic.List[System.IO.FileInfo]]::new()
                    }
                }
                $byDir[$d][$e].Add($f)
            }

            foreach ($d in ($byDir.Keys | Sort-Object)) {
                $a = $byDir[$d][$ext[0]]
                $b = $byDir[$d][$ext[1]]
                if ($a.Count -eq 0 -or $b.Count -eq 0) { continue }   # not mixed
                if (-not $seen.Add($d)) { continue }                   # already reported

                switch ($PSCmdlet.ParameterSetName) {
                    'Directories' { Get-Item -LiteralPath $d }
                    'Files' { @($a) + @($b) | Sort-Object Name }
                    'MatchingFiles' {
                        $other = [System.Collections.Generic.HashSet[string]]::new(
                            [string[]]@($b | ForEach-Object { $_.BaseName }), [StringComparer]::OrdinalIgnoreCase)
                        $mine = [System.Collections.Generic.HashSet[string]]::new(
                            [string[]]@($a | ForEach-Object { $_.BaseName }), [StringComparer]::OrdinalIgnoreCase)
                        @($a | Where-Object { $other.Contains($_.BaseName) }) +
                        @($b | Where-Object { $mine.Contains($_.BaseName) }) | Sort-Object BaseName, Extension
                    }
                }
            }
        }
    }
}
