function Invoke-IncomingMusic {
<#
.SYNOPSIS
    Run optional processing steps over the music files in a directory tree.

.DESCRIPTION
    Invoke-IncomingMusic walks the sub-directories of a given path and performs
    one or more opt-in processing steps on the audio files it finds. Each step is
    enabled by its own switch; with no step switch the function does nothing but
    warn, so it is safe to run exploratively.

    When several steps are requested they run in a fixed, safe order: the
    read-only / in-place steps first (-AudioIntegrity, -CheckTrackNumbering) and
    the folder-moving steps (-OrganizeByArtist, -RemoveEmptyDirectories) last, so
    moving or removing a folder never pulls it out from under an earlier step.

    Steps currently available:

    -AudioIntegrity
        For every sub-directory that directly contains audio files, run
        Test-AudioIntegrity over that folder. Any file reported CORRUPT or ERROR
        is renamed with a 'CORRUPTED ' prefix so it stands out and sorts together.
        Files already prefixed are left alone (so re-runs are idempotent). Every
        flagged file is listed at the end of the run and returned as output.

        FLAC files are also verified against the MD5 signature stored in their
        STREAMINFO block (Test-AudioIntegrity -VerifyFlacMD5), so a FLAC whose
        frames decode cleanly but whose audio no longer matches that signature is
        flagged too.

        Requires ffmpeg and ffprobe on the PATH (used by Test-AudioIntegrity). The
        FLAC MD5 check uses 'flac -t' when flac is on the PATH, otherwise ffmpeg.

    -FlacCheck
        Run FlacCheck (flaccheck.exe, which must be on the PATH) over the incoming
        music to detect fake lossless files (e.g. MP3/AAC transcoded to FLAC):
          flaccheck.exe scan <path> --mode <FlacCheckMode> --format html -o <report>
                        --quiet --color never
        and open the HTML report in the default browser. The step runs straight
        after -AudioIntegrity and before -CheckTrackNumbering and the folder-moving
        steps, so report paths match the incoming tree. Without -AudioIntegrity no
        integrity check is forced; the order is only guaranteed when both are given.

        The whole -Path directory is scanned in one run, including files that
        -AudioIntegrity flagged as corrupt (or that carry the 'CORRUPTED ' prefix
        from an earlier run).

        The tool's exit code is informational only; success means the report file
        was produced. If it was not, stderr is shown as a warning. The report is
        opened only when it exists and is not empty; failing to open it is a
        warning. Under -WhatIf nothing is run or opened. A missing flaccheck.exe,
        or an unusable -FlacCheckReportPath, fails the command before any step runs.

    -CheckTrackNumbering
        For every audio folder, read the track numbers from the tags and verify
        they form a complete run 1..max with no gaps. Track numbers are compared
        as integers, so 1, 01 and 001 are the same track. This step only reports
        (a warning plus a result object per folder); it changes nothing.

        Multi-disc folders numbered with a disc prefix (101, 102 ... for disc 1,
        201, 202 ... for disc 2) are recognized when every track number is 101 or
        higher and none is a multiple of 100. Each disc is then checked on its
        own: discs must run 1, 2, 3 ... and each disc's tracks 01..max with no
        gaps or duplicates; warnings name the disc. A folder mixing plain and
        disc-prefixed numbers is checked as plain numbering and so still flagged.
        The result object's Discs, MissingDiscs and Duplicates properties are
        filled in for disc-prefixed folders (Missing then holds prefixed numbers
        such as 203).

        Requires the TagLibSharp library used by Get-AudioTags (downloaded and
        cached on first use).

    Rating removal (on by default; -KeepRatings turns it off)
        Whenever at least one of the steps above or below is requested, every
        audio file also has its song rating stripped from its tags so it imports
        as unrated. Run with no step switch, the command still does nothing.
        Rating entries removed:
          * ID3v2 (MP3, and ID3v2 inside FLAC/WAV): POPM (Popularimeter) frames,
            and TXXX frames named RATING / FMPS_Rating. A POPM frame that also
            holds a play count is kept with its rating set to 0 (unrated).
          * Xiph comments (FLAC, Ogg, Opus) and APEv2 (APE, WavPack): RATING,
            RATING <x>, RATING:<x>, FMPS_RATING* fields.
          * WMA: WM/SharedUserRating. M4A: the 'rate' atom and
            ----:com.apple.iTunes:RATING.
        Files are only rewritten when they hold a rating. All rated files are
        found first and the removal is confirmed once for the whole batch.
        Corrupted files (flagged by -AudioIntegrity this run, or carrying the
        'CORRUPTED ' prefix) are left untouched. The step runs after
        -CheckTrackNumbering and before the folder-moving steps.

        Requires the TagLibSharp library used by Get-AudioTags.

    -OrganizeByArtist
        For every audio folder, read the tags and move the folder under an artist
        folder, based on the album artist. The artist folders are created under
        -OrganizeDestination when given, otherwise under the base -Path. Writing
        <Dest> for whichever root applies:
          * all files share one AlbumArtist -> <Dest>\<AlbumArtist>\<folder>
          * AlbumArtist is 'Various Artists' / 'Various' / 'VA' -> <Dest>\Various Artists\<folder>
          * AlbumArtist blank for all files -> fall back to Artist:
              - all files share one Artist -> <Dest>\<Artist>\<folder>
              - multiple distinct Artists   -> <Dest>\Various Artists\<folder>
        A folder whose AlbumArtist tags are present but inconsistent (and not a
        Various-Artists alias) is skipped with a warning rather than guessed at.
        Folders already in the right place, and moves whose destination already
        exists, are skipped.

        A folder that contains corrupted files is never moved: files flagged
        CORRUPT or ERROR by -AudioIntegrity in the same run (even under -WhatIf),
        and files already carrying the 'CORRUPTED ' prefix from an earlier run.
        Every such folder is listed at the end of the run with each corrupted
        file and its error detail, so it can be repaired before organizing.

        Requires the TagLibSharp library used by Get-AudioTags.

    -RemoveEmptyDirectories
        Recursively remove any sub-directory whose subtree contains no files (a
        folder holding only other empty folders counts as empty). Runs last so it
        cleans up directories left behind by -OrganizeByArtist. The base -Path
        itself is never removed.

    The function supports -WhatIf and -Confirm: under -WhatIf the renames, moves,
    and removals are previewed without touching anything.

.PARAMETER Path
    The root directory whose sub-directories will be processed. Audio files
    directly in this root are included as well. For -OrganizeByArtist this is the
    base under which artist folders are created, unless -OrganizeDestination is
    given.

.PARAMETER AudioIntegrity
    Enable the audio-integrity step described above.

.PARAMETER FlacCheck
    Enable the FlacCheck fake-lossless scan and HTML report described above.

.PARAMETER FlacCheckMode
    FlacCheck analysis depth: fast, balanced (default) or max (slowest).

.PARAMETER FlacCheckReportPath
    Where to write the HTML report. Defaults to FlacCheck-<yyyyMMdd-HHmmss>.html in
    the parent folder of -Path, or in the temp folder when that is not writable.
    The parent folder must exist and the file must be writable; checked up front.

.PARAMETER CheckTrackNumbering
    Enable the track-numbering check described above.

.PARAMETER KeepRatings
    Skip the default rating removal and leave the songs' ratings as they are.

.PARAMETER OrganizeByArtist
    Enable the tag-based folder-reorganization step described above.

.PARAMETER OrganizeDestination
    For -OrganizeByArtist, the base directory under which artist folders are
    created. Defaults to -Path. Created if it does not exist. Use this to move
    organized albums into a separate library root (e.g. organize from an incoming
    folder into D:\Music).

.PARAMETER RemoveEmptyDirectories
    Enable the empty-directory pruning step described above.

.PARAMETER Extension
    Audio file extensions to consider (without the leading dot). Defaults to the
    common lossless/lossy set.

.OUTPUTS
    PSCustomObjects describing the actions/findings of each enabled step:
      -AudioIntegrity      : one object per flagged file (Step 'AudioIntegrity').
      -FlacCheck           : one object (Step 'FlacCheck') with ReportPath, Mode, Scanned,
                             ExitCode, Ran and Opened.
      -CheckTrackNumbering : one object per folder (Step 'CheckTrackNumbering').
      Rating removal       : one object per rated file (Step 'RemoveRatings') with
                             Path, Ratings (the entries found) and Removed.
      -OrganizeByArtist    : one object per folder acted on or skipped (Step 'OrganizeByArtist').

.EXAMPLE
    Invoke-IncomingMusic -Path 'D:\Incoming' -AudioIntegrity

.EXAMPLE
    Invoke-IncomingMusic -Path 'D:\Incoming' -OrganizeByArtist -WhatIf

    Previews where each album folder would be moved based on its album-artist tags.

.EXAMPLE
    Invoke-IncomingMusic -Path 'D:\Incoming' -OrganizeByArtist -OrganizeDestination 'D:\Music'

    Organizes albums from the incoming folder into artist folders under a separate
    library root (D:\Music) rather than in place.

.EXAMPLE
    Invoke-IncomingMusic -Path 'D:\Incoming' -AudioIntegrity -FlacCheck

    Validates the files, then scans the whole directory with FlacCheck and opens the
    HTML report.

.EXAMPLE
    Invoke-IncomingMusic -Path 'D:\Incoming' -FlacCheck -FlacCheckMode max -FlacCheckReportPath 'D:\Reports\incoming.html'

.EXAMPLE
    Invoke-IncomingMusic -Path 'D:\Incoming' -CheckTrackNumbering

    Reports any album folder with gaps in its track numbering. Song ratings are
    also stripped (the default).

.EXAMPLE
    Invoke-IncomingMusic -Path 'D:\Incoming' -OrganizeByArtist -KeepRatings

    Organizes the albums but leaves their song ratings as they are.
#>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName')]
        [string] $Path,

        [switch] $AudioIntegrity,

        [switch] $FlacCheck,

        [ValidateSet('fast', 'balanced', 'max')]
        [string] $FlacCheckMode = 'balanced',

        [string] $FlacCheckReportPath,

        [switch] $CheckTrackNumbering,

        [switch] $KeepRatings,

        [switch] $OrganizeByArtist,

        [string] $OrganizeDestination,

        [switch] $RemoveEmptyDirectories,

        [string[]] $Extension = @('flac','mp3','m4a','aac','ogg','opus','wav','wma','ape','wv')
    )

    begin {
        $corruptPrefix = 'CORRUPTED '
        $variousAliases = @('various artists', 'various', 'va')
        $variousFolder  = 'Various Artists'

        # Normalize a tag value for comparison: trim and treat blank as $null.
        $normTag = {
            param($v)
            if ($null -eq $v) { return $null }
            $s = ([string]$v).Trim()
            if ([string]::IsNullOrEmpty($s)) { return $null }
            return $s
        }
    }

    process {
        if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
            Write-Error "Path '$Path' is not a valid directory."
            return
        }

        if (-not ($AudioIntegrity -or $FlacCheck -or $CheckTrackNumbering -or $OrganizeByArtist -or $RemoveEmptyDirectories)) {
            Write-Warning "No processing step was requested. Use -AudioIntegrity, -FlacCheck, -CheckTrackNumbering, -OrganizeByArtist, or -RemoveEmptyDirectories to select work to perform."
            return
        }

        $extRegex = '\.(' + (($Extension | ForEach-Object { [regex]::Escape($_.TrimStart('.')) }) -join '|') + ')$'
        $baseRoot = (Resolve-Path -LiteralPath $Path).ProviderPath

        # -FlacCheck prerequisites, checked before any step can move or rename files.
        if ($FlacCheck) {
            if (-not (Get-Command 'flaccheck.exe' -ErrorAction SilentlyContinue)) {
                Write-Error "-FlacCheck requires 'flaccheck.exe' on the PATH, but it was not found."
                return
            }
            if ($PSBoundParameters.ContainsKey('FlacCheckReportPath') -and $FlacCheckReportPath) {
                try { $flacReport = Get-WritableReportPath -Value $FlacCheckReportPath -Name '-FlacCheckReportPath' }
                catch { Write-Error $_.Exception.Message; return }
            }
            else {
                $flacName = 'FlacCheck-{0:yyyyMMdd-HHmmss}.html' -f (Get-Date)
                $flacParent = Split-Path -Parent $baseRoot
                $flacReport = $null
                if ($flacParent) {
                    try { $flacReport = Get-WritableReportPath -Value (Join-Path $flacParent $flacName) -Name 'FlacCheck report' }
                    catch { $flacReport = $null }
                }
                if (-not $flacReport) { $flacReport = Join-Path ([System.IO.Path]::GetTempPath()) $flacName }
            }
        }

        # Corrupted files found by -AudioIntegrity this run, keyed by folder. Used
        # by -OrganizeByArtist to hold those folders back instead of moving them.
        $corruptDirs = @{}
        $addCorrupt = {
            param([string] $File, [string] $Status, [string] $Detail)
            $dirKey = (Split-Path $File -Parent).TrimEnd('\', '/')
            if (-not $corruptDirs.ContainsKey($dirKey)) {
                $corruptDirs[$dirKey] = [System.Collections.Generic.List[object]]::new()
            }
            $corruptDirs[$dirKey].Add([PSCustomObject]@{ File = $File; Status = $Status; Detail = $Detail })
        }

        # Folders -OrganizeByArtist left in place because they hold corrupted
        # files; reported in detail at the very end of the run.
        $heldBack = [System.Collections.Generic.List[object]]::new()

        # Discover the directories (root + every sub-directory) that directly
        # contain at least one audio file. Snapshot the full paths up front so a
        # folder move in -OrganizeByArtist cannot disturb iteration.
        $getAudioDirs = {
            $allDirs = @(Get-Item -LiteralPath $baseRoot) +
                       @(Get-ChildItem -LiteralPath $baseRoot -Directory -Recurse -ErrorAction SilentlyContinue)
            foreach ($dir in $allDirs) {
                $hasAudio = Get-ChildItem -LiteralPath $dir.FullName -File -ErrorAction SilentlyContinue |
                            Where-Object { $_.Extension -match $extRegex } |
                            Select-Object -First 1
                if ($hasAudio) { $dir.FullName }
            }
        }

        # =====================================================================
        # Step 1: -AudioIntegrity (rename corrupt/unreadable files in place)
        # =====================================================================
        if ($AudioIntegrity) {
            foreach ($tool in 'ffmpeg', 'ffprobe') {
                if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
                    Write-Error "-AudioIntegrity requires '$tool' on the PATH, but it was not found."
                    return
                }
            }

            $flagged = [System.Collections.Generic.List[object]]::new()

            foreach ($dirPath in (& $getAudioDirs)) {
                Write-Verbose "Checking integrity of audio files in '$dirPath'."
                $checkResults = Test-AudioIntegrity -Path $dirPath -Extension $Extension -VerifyFlacMD5

                foreach ($r in $checkResults) {
                    if ($r.Status -ne 'CORRUPT' -and $r.Status -ne 'ERROR') { continue }

                    $file = Get-Item -LiteralPath $r.File -ErrorAction SilentlyContinue
                    if (-not $file) { continue }
                    if ($file.Name.StartsWith($corruptPrefix)) {
                        Write-Verbose "Already flagged, skipping: $($file.Name)"
                        & $addCorrupt $file.FullName $r.Status $r.Detail
                        continue
                    }

                    $newName = $corruptPrefix + $file.Name
                    $renamed = $false
                    if ($PSCmdlet.ShouldProcess($file.FullName, "Rename to '$newName' ($($r.Status))")) {
                        try {
                            Rename-Item -LiteralPath $file.FullName -NewName $newName -ErrorAction Stop
                            $renamed = $true
                        }
                        catch { Write-Warning "Failed to rename '$($file.FullName)': $($_.Exception.Message)" }
                    }

                    # Record it for -OrganizeByArtist (renamed or not, e.g. under -WhatIf).
                    $currentPath = if ($renamed) { Join-Path $file.DirectoryName $newName } else { $file.FullName }
                    & $addCorrupt $currentPath $r.Status $r.Detail

                    $flagged.Add([PSCustomObject][ordered]@{
                        Step         = 'AudioIntegrity'
                        OriginalPath = $file.FullName
                        NewName      = $newName
                        Status       = $r.Status
                        Detail       = $r.Detail
                        Renamed      = $renamed
                    })
                }
            }

            $flagged

            if ($flagged.Count -eq 0) {
                Write-Host "Audio integrity: no corrupt or unreadable files found." -ForegroundColor Green
            }
            else {
                Write-Host ("Audio integrity: {0} file(s) flagged as corrupt or unreadable:" -f $flagged.Count) -ForegroundColor Yellow
                foreach ($f in $flagged) { Write-Host ("  [{0}] {1}" -f $f.Status, $f.OriginalPath) -ForegroundColor Yellow }
            }
        }

        # =====================================================================
        # Step 1b: -FlacCheck (fake-lossless scan + HTML report; after integrity)
        # =====================================================================
        if ($FlacCheck) {
            # Always scan the whole incoming directory, including files flagged as corrupt.
            $scanned = @($baseRoot)

            $flacResult = [ordered]@{
                Step       = 'FlacCheck'
                ReportPath = $flacReport
                Mode       = $FlacCheckMode
                Scanned    = [object[]]@($scanned)
                ExitCode   = $null
                Ran        = $false
                Opened     = $false
            }

            if ($PSCmdlet.ShouldProcess($flacReport, "Run flaccheck.exe scan '$baseRoot' --mode $FlacCheckMode --format html, then open the report")) {
                try {
                    # Remove any earlier report so a failed scan can't leave a stale one to be opened.
                    if (Test-Path -LiteralPath $flacReport -PathType Leaf) { Remove-Item -LiteralPath $flacReport -Force }
                    $scan = Invoke-FlacCheckScan -Path $baseRoot -Mode $FlacCheckMode -ReportPath $flacReport
                    $flacResult.Ran = $true
                    $flacResult.ExitCode = $scan.ExitCode
                }
                catch { Write-Warning "FlacCheck: could not run flaccheck.exe: $($_.Exception.Message)" }

                if ($flacResult.Ran) {
                    $reportFile = Get-Item -LiteralPath $flacReport -ErrorAction SilentlyContinue
                    if ($reportFile -and $reportFile.Length -gt 0) {
                        try {
                            Open-FlacCheckReport -Path $flacReport
                            $flacResult.Opened = $true
                        }
                        catch { Write-Warning "FlacCheck: could not open report '$flacReport': $($_.Exception.Message)" }
                        Write-Host "FlacCheck: report written to $flacReport" -ForegroundColor Green
                    }
                    else {
                        $msg = "FlacCheck: no report was produced at '$flacReport' (exit code $($scan.ExitCode))."
                        if ($scan.StdErr) { $msg += " flaccheck.exe said: $($scan.StdErr)" }
                        Write-Warning $msg
                    }
                }
            }

            [PSCustomObject]$flacResult
        }

        # =====================================================================
        # Step 2: -CheckTrackNumbering (report gaps in track numbers; read-only)
        # =====================================================================
        if ($CheckTrackNumbering) {
            $trackResults = [System.Collections.Generic.List[object]]::new()

            foreach ($dirPath in (& $getAudioDirs)) {
                Write-Verbose "Checking track numbering in '$dirPath'."

                $files = Get-ChildItem -LiteralPath $dirPath -File -ErrorAction SilentlyContinue |
                         Where-Object { $_.Extension -match $extRegex }
                if (-not $files) { continue }

                $tags = $files | Get-AudioTags

                # Normalize track numbers to integers; 0 / missing count as "no number".
                $numbers = foreach ($t in $tags) {
                    $n = 0
                    if ($t.PSObject.Properties['Track'] -and $null -ne $t.Track) { $n = [int]$t.Track }
                    if ($n -gt 0) { $n }
                }
                # Plain (1..max) or disc-prefixed (101.., 201..) check; see Test-TrackSequence.
                $check   = Test-TrackSequence -Number @($numbers)
                $numbers = $check.Numbers
                $missing = $check.Missing

                $result = [PSCustomObject][ordered]@{
                    Step         = 'CheckTrackNumbering'
                    Directory    = $dirPath
                    TrackCount   = @($tags).Count
                    Numbers      = $numbers
                    Max          = $check.Max
                    Missing      = $missing
                    Complete     = $check.Complete
                    Discs        = $check.Discs
                    MissingDiscs = $check.MissingDiscs
                    Duplicates   = $check.Duplicates
                }
                $trackResults.Add($result)

                if (-not $result.Complete) {
                    if ($numbers.Count -eq 0) {
                        Write-Warning "Track numbering: no track numbers found in '$dirPath'."
                    }
                    elseif ($check.DiscPrefixed) {
                        foreach ($problem in $check.Problems) {
                            Write-Warning ("Track numbering: '{0}' {1}." -f $dirPath, $problem)
                        }
                    }
                    else {
                        Write-Warning ("Track numbering: '{0}' is missing track(s): {1} (highest is {2})." -f `
                            $dirPath, ($missing -join ', '), $result.Max)
                    }
                }
            }

            $trackResults

            $incomplete = @($trackResults | Where-Object { -not $_.Complete })
            if ($incomplete.Count -eq 0) {
                Write-Host "Track numbering: all audio folders have complete track numbering." -ForegroundColor Green
            }
            else {
                Write-Host ("Track numbering: {0} folder(s) with gaps or missing numbers." -f $incomplete.Count) -ForegroundColor Yellow
            }
        }

        # =====================================================================
        # Step 2b: rating removal (default; -KeepRatings skips it). Edits tags
        # in place, so it runs before the folder-moving steps.
        # =====================================================================
        if (-not $KeepRatings) {
            $ratingFiles = @(foreach ($dirPath in (& $getAudioDirs)) {
                $dirKey = $dirPath.TrimEnd('\', '/')
                $flaggedHere = @(if ($corruptDirs.ContainsKey($dirKey)) { $corruptDirs[$dirKey] | ForEach-Object { $_.File } })
                # Leave corrupted files alone: flagged this run or by an earlier one.
                Get-ChildItem -LiteralPath $dirPath -File -ErrorAction SilentlyContinue |
                    Where-Object {
                        $_.Extension -match $extRegex -and
                        -not $_.Name.StartsWith($corruptPrefix) -and
                        $flaggedHere -notcontains $_.FullName
                    }
            })

            $rated = [System.Collections.Generic.List[object]]::new()
            if ($ratingFiles.Count -gt 0) {
                Import-TagLibSharp

                # Find every rated file first (read-only) so the removal is
                # confirmed once for the whole batch.
                foreach ($f in $ratingFiles) {
                    try { $found = @(Get-AudioFileRating -LiteralPath $f.FullName) }
                    catch {
                        Write-Warning "Ratings: could not read tags of '$($f.FullName)': $($_.Exception.Message)"
                        continue
                    }
                    if ($found.Count -gt 0) {
                        $rated.Add([PSCustomObject][ordered]@{
                            Step    = 'RemoveRatings'
                            Path    = $f.FullName
                            Ratings = [object[]]$found
                            Removed = $false
                        })
                    }
                }
            }

            if ($rated.Count -gt 0 -and
                (Confirm-ShouldProcess -Cmdlet $PSCmdlet -Target ("{0} rated file(s) under '{1}'" -f $rated.Count, $baseRoot) -Action 'Remove song ratings')) {
                foreach ($r in $rated) {
                    try {
                        Clear-AudioFileRating -LiteralPath $r.Path | Out-Null
                        $r.Removed = $true
                    }
                    catch { Write-Warning "Ratings: could not remove ratings from '$($r.Path)': $($_.Exception.Message)" }
                }
            }

            $rated

            $removedCount = @($rated | Where-Object { $_.Removed }).Count
            if ($rated.Count -eq 0) {
                Write-Host "Ratings: no rated files found." -ForegroundColor Green
            }
            else {
                Write-Host ("Ratings: removed ratings from {0} of {1} rated file(s)." -f $removedCount, $rated.Count) -ForegroundColor $(if ($removedCount -eq $rated.Count) { 'Green' } else { 'Yellow' })
            }
        }

        # =====================================================================
        # Step 3: -OrganizeByArtist (move folders under artist folders; mutating)
        # =====================================================================
        if ($OrganizeByArtist) {
            # Artist folders are created under -OrganizeDestination when supplied,
            # otherwise under the base path. Resolve/create it up front.
            if ($PSBoundParameters.ContainsKey('OrganizeDestination') -and $OrganizeDestination) {
                if (-not (Test-Path -LiteralPath $OrganizeDestination -PathType Container)) {
                    try { New-Item -ItemType Directory -Path $OrganizeDestination -Force | Out-Null }
                    catch {
                        Write-Error "OrganizeByArtist: could not create destination '$OrganizeDestination': $($_.Exception.Message)"
                        return
                    }
                }
                $organizeRoot = (Resolve-Path -LiteralPath $OrganizeDestination).ProviderPath
            }
            else {
                $organizeRoot = $baseRoot
            }

            $moveResults = [System.Collections.Generic.List[object]]::new()

            foreach ($dirPath in (& $getAudioDirs)) {
                $dir = Get-Item -LiteralPath $dirPath -ErrorAction SilentlyContinue
                if (-not $dir) { continue }

                $files = Get-ChildItem -LiteralPath $dirPath -File -ErrorAction SilentlyContinue |
                         Where-Object { $_.Extension -match $extRegex }
                if (-not $files) { continue }

                # Never move a folder that holds corrupted files: ones flagged by
                # -AudioIntegrity this run, or renamed with the CORRUPTED prefix by
                # an earlier run. They are reported in detail at the end.
                $dirKey = $dirPath.TrimEnd('\', '/')
                $corruptHere = [System.Collections.Generic.List[object]]::new()
                if ($corruptDirs.ContainsKey($dirKey)) { $corruptHere.AddRange($corruptDirs[$dirKey]) }
                foreach ($f in $files) {
                    if ($f.Name.StartsWith($corruptPrefix) -and
                        -not ($corruptHere | Where-Object { $_.File -ieq $f.FullName })) {
                        $corruptHere.Add([PSCustomObject]@{
                            File   = $f.FullName
                            Status = 'CORRUPTED'
                            Detail = 'Flagged by an earlier -AudioIntegrity run (CORRUPTED prefix).'
                        })
                    }
                }
                if ($corruptHere.Count -gt 0) {
                    $heldBack.Add([PSCustomObject]@{ Directory = $dirPath; Files = @($corruptHere) })
                    $moveResults.Add([PSCustomObject][ordered]@{
                        Step        = 'OrganizeByArtist'
                        Directory   = $dirPath
                        Destination = $null
                        Reason      = "Held back: contains $($corruptHere.Count) corrupted file(s)"
                        Moved       = $false
                    })
                    continue
                }

                $tags = @($files | Get-AudioTags)

                # Decide the destination artist folder from the tags.
                $albumArtists = @($tags | ForEach-Object { & $normTag $_.AlbumArtist } | Where-Object { $_ })
                $distinctAA   = @($albumArtists | Sort-Object -Unique)
                $artists      = @($tags | ForEach-Object { & $normTag $_.Artist } | Where-Object { $_ })
                $distinctAr   = @($artists | Sort-Object -Unique)

                $destArtist = $null
                $reason     = $null

                if ($distinctAA.Count -ge 1) {
                    # AlbumArtist present on at least one file.
                    $allVarious = ($distinctAA.Count -ge 1) -and
                                  (@($distinctAA | Where-Object { $_.ToLowerInvariant() -notin $variousAliases }).Count -eq 0)

                    if ($allVarious) {
                        $destArtist = $variousFolder
                        $reason     = 'AlbumArtist is Various Artists'
                    }
                    elseif ($distinctAA.Count -eq 1) {
                        $destArtist = $distinctAA[0]
                        $reason     = 'AlbumArtist'
                    }
                    else {
                        # Present but inconsistent and not all Various -> ambiguous.
                        Write-Warning ("OrganizeByArtist: '{0}' has inconsistent AlbumArtist tags ({1}); skipping." -f `
                            $dirPath, ($distinctAA -join ', '))
                        $moveResults.Add([PSCustomObject][ordered]@{
                            Step        = 'OrganizeByArtist'
                            Directory   = $dirPath
                            Destination = $null
                            Reason      = 'Inconsistent AlbumArtist'
                            Moved       = $false
                        })
                        continue
                    }
                }
                else {
                    # No AlbumArtist anywhere: fall back to Artist.
                    if ($distinctAr.Count -eq 1) {
                        $destArtist = $distinctAr[0]
                        $reason     = 'Artist (AlbumArtist blank)'
                    }
                    elseif ($distinctAr.Count -gt 1) {
                        $destArtist = $variousFolder
                        $reason     = 'Multiple Artists, AlbumArtist blank'
                    }
                    else {
                        Write-Warning ("OrganizeByArtist: '{0}' has no AlbumArtist or Artist tags; skipping." -f $dirPath)
                        $moveResults.Add([PSCustomObject][ordered]@{
                            Step        = 'OrganizeByArtist'
                            Directory   = $dirPath
                            Destination = $null
                            Reason      = 'No artist tags'
                            Moved       = $false
                        })
                        continue
                    }
                }

                # Sanitize the artist name for use as a folder (strip chars illegal
                # on Windows); collapse whitespace.
                $safeArtist = ($destArtist -replace '[<>:"/\\|?*]', '_' -replace '\s+', ' ').Trim()
                $destArtistDir = Join-Path $organizeRoot $safeArtist
                $destPath      = Join-Path $destArtistDir $dir.Name

                # Already in the right place? (parent dir is the target artist folder)
                $currentParent = Split-Path $dir.FullName -Parent
                if ($currentParent.TrimEnd('\','/').Equals($destArtistDir.TrimEnd('\','/'), [StringComparison]::OrdinalIgnoreCase)) {
                    Write-Verbose "OrganizeByArtist: '$dirPath' already under '$safeArtist'; skipping."
                    $moveResults.Add([PSCustomObject][ordered]@{
                        Step = 'OrganizeByArtist'; Directory = $dirPath; Destination = $destPath
                        Reason = "$reason (already placed)"; Moved = $false
                    })
                    continue
                }

                # Destination already exists? Don't overwrite/merge.
                if (Test-Path -LiteralPath $destPath) {
                    Write-Warning ("OrganizeByArtist: destination '{0}' already exists; skipping '{1}'." -f $destPath, $dirPath)
                    $moveResults.Add([PSCustomObject][ordered]@{
                        Step = 'OrganizeByArtist'; Directory = $dirPath; Destination = $destPath
                        Reason = "$reason (destination exists)"; Moved = $false
                    })
                    continue
                }

                $moved = $false
                if ($PSCmdlet.ShouldProcess($dir.FullName, "Move to '$destPath' ($reason)")) {
                    try {
                        if (-not (Test-Path -LiteralPath $destArtistDir)) {
                            New-Item -ItemType Directory -Path $destArtistDir -Force | Out-Null
                        }
                        Move-Item -LiteralPath $dir.FullName -Destination $destPath -ErrorAction Stop
                        $moved = $true
                    }
                    catch { Write-Warning "OrganizeByArtist: failed to move '$($dir.FullName)' to '$destPath': $($_.Exception.Message)" }
                }

                $moveResults.Add([PSCustomObject][ordered]@{
                    Step        = 'OrganizeByArtist'
                    Directory   = $dirPath
                    Destination = $destPath
                    Reason      = $reason
                    Moved       = $moved
                })
            }

            $moveResults

            $movedCount = @($moveResults | Where-Object { $_.Moved }).Count
            Write-Host ("OrganizeByArtist: moved {0} of {1} audio folder(s) into artist folders." -f $movedCount, $moveResults.Count) -ForegroundColor $(if ($movedCount) { 'Green' } else { 'Yellow' })
        }

        # =====================================================================
        # Step 4: -RemoveEmptyDirectories (prune empty folders; mutating, last)
        # =====================================================================
        if ($RemoveEmptyDirectories) {
            $removeResults = [System.Collections.Generic.List[object]]::new()

            # A directory is "empty" when its subtree contains no files at all (a
            # folder holding only other empty folders is itself empty). Process
            # deepest-first (longest path first) so that removing a leaf empty
            # folder lets its now-empty parent be removed in the same pass. The
            # base -Path itself is never removed.
            $subDirs = @(Get-ChildItem -LiteralPath $baseRoot -Directory -Recurse -ErrorAction SilentlyContinue) |
                       Sort-Object { $_.FullName.Length } -Descending

            foreach ($dir in $subDirs) {
                # Re-test existence: a parent may have been removed already this pass.
                if (-not (Test-Path -LiteralPath $dir.FullName)) { continue }

                $hasFile = Get-ChildItem -LiteralPath $dir.FullName -File -Recurse -Force -ErrorAction SilentlyContinue |
                           Select-Object -First 1
                if ($hasFile) { continue }

                $removed = $false
                if ($PSCmdlet.ShouldProcess($dir.FullName, "Remove empty directory")) {
                    try {
                        Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction Stop
                        $removed = $true
                    }
                    catch { Write-Warning "RemoveEmptyDirectories: failed to remove '$($dir.FullName)': $($_.Exception.Message)" }
                }

                $removeResults.Add([PSCustomObject][ordered]@{
                    Step      = 'RemoveEmptyDirectories'
                    Directory = $dir.FullName
                    Removed   = $removed
                })
            }

            $removeResults

            $removedCount = @($removeResults | Where-Object { $_.Removed }).Count
            if ($removeResults.Count -eq 0) {
                Write-Host "Remove empty directories: none found." -ForegroundColor Green
            }
            else {
                Write-Host ("Remove empty directories: removed {0} of {1} empty folder(s)." -f $removedCount, $removeResults.Count) -ForegroundColor $(if ($removedCount) { 'Green' } else { 'Yellow' })
            }
        }

        # =====================================================================
        # End-of-run report: folders held back because of corrupted files
        # =====================================================================
        if ($heldBack.Count -gt 0) {
            $rule = '=' * 78
            Write-Host ''
            Write-Host $rule -ForegroundColor Red
            Write-Host ("NOT MOVED: {0} folder(s) contain corrupted or unreadable files and were left in place." -f $heldBack.Count) -ForegroundColor Red
            Write-Host 'Repair or replace the files below (or delete them), then run -OrganizeByArtist again.' -ForegroundColor Red
            foreach ($h in $heldBack) {
                Write-Host ''
                Write-Host ("  Folder: {0}" -f $h.Directory) -ForegroundColor Red
                foreach ($cf in $h.Files) {
                    Write-Host ("    [{0}] {1}" -f $cf.Status, (Split-Path $cf.File -Leaf)) -ForegroundColor Red
                    if ($cf.Detail) {
                        Write-Host ("        {0}" -f $cf.Detail) -ForegroundColor DarkYellow
                    }
                }
            }
            Write-Host $rule -ForegroundColor Red
            Write-Warning ("OrganizeByArtist held back {0} folder(s) containing corrupted files; see the report above." -f $heldBack.Count)
        }
    }
}
