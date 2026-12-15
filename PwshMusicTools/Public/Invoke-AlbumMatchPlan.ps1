function Invoke-AlbumMatchPlan {
    <#
    .SYNOPSIS
        Stage 3 of album matching: applies the rows you approved in the CSV from Find-AlbumMatch.

    .DESCRIPTION
        Reads the candidates CSV written by Find-AlbumMatch after you reviewed it
        (stage 2). For every row where RenameDirectory is TRUE the source album
        folder is renamed to the leaf name of PossibleMatch; for every row where
        SyncSongs is TRUE, Sync-SongFiles renames the source songs to match the
        songs in PossibleMatch (-IgnoreExtension -DiscAware -TitleFallback). When a
        row has both, the folder is renamed first and the songs are synced inside
        the renamed folder. Only the last folder name of the source is renamed,
        never a parent folder, and nothing is ever deleted, merged or overwritten.

        Everything is validated before anything changes. A row that is invalid
        (missing folder, rename target already exists, two sources renaming to the
        same name) or ambiguous (more than one row of the same SourceDirectory is
        selected) is reported with a warning and left alone; the other rows still
        run. Rows with both flags false are ignored. Flags accept TRUE, true, 1
        and yes (selected) and FALSE, false, 0, no and blank (not selected); any
        other value gives a warning and counts as not selected.

        Sync across disc subfolders is not supported: when the source or the match
        folder has its audio only in subfolders (CD1, Disc 2, Volume 1 ...), the
        Sync part of the row is skipped (a rename still happens).

        The whole batch is confirmed once. With -WhatIf the plan is printed, nothing
        changes, and Sync-SongFiles runs with -WhatIf for rows that need no rename
        first. The CSV is read with Import-Csv, so a UTF-8 file with or without BOM
        and Excel's re-quoting both work. If Excel saved the file as ANSI "CSV",
        accented characters may be garbled; those folders then fail the existence
        check and are reported as Invalid.

        Returns one result object per CSV row with SourceDirectory, PossibleMatch,
        RenameDirectory, SyncSongs, Status (Ignored, Skipped, Invalid, Planned,
        Declined, Renamed, Synced, RenamedAndSynced, Failed), CurrentSourceDirectory
        and Message.

    .PARAMETER Path
        The edited CSV from Find-AlbumMatch. Required columns: SourceDirectory,
        PossibleMatch, RenameDirectory, SyncSongs. Other columns are optional.

    .PARAMETER LogPath
        Optional CSV file that receives the results (UTF-8 with BOM) after a real
        run. Checked before anything changes. Not written under -WhatIf.

    .PARAMETER TitleMatchThreshold
        Passed to Sync-SongFiles: minimum title similarity (0 to 1) for a file pair.
        Default 0.6.

    .EXAMPLE
        Invoke-AlbumMatchPlan -Path .\candidates.csv -WhatIf

        Shows what would be renamed and synced, changing nothing.

    .EXAMPLE
        Invoke-AlbumMatchPlan -Path .\candidates.csv -LogPath .\applied.csv

        Confirms the batch once, applies it, and writes a result log.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [string]$Path,

        [string]$LogPath,

        [ValidateRange(0.0, 1.0)]
        [double]$TitleMatchThreshold = 0.6
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    $csvFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not (Test-Path -LiteralPath $csvFull -PathType Leaf)) {
        throw "Path '$csvFull' does not exist or is not a file."
    }
    $logFull = $null
    if ($LogPath) { $logFull = Get-WritableReportPath -Value $LogPath -Name 'LogPath' }

    $csvRows = @(Import-Csv -LiteralPath $csvFull)
    if ($csvRows.Count -gt 0) {
        $have = @($csvRows[0].PSObject.Properties.Name)
        $missing = @('SourceDirectory', 'PossibleMatch', 'RenameDirectory', 'SyncSongs' | Where-Object { $have -notcontains $_ })
        if ($missing.Count -gt 0) {
            throw "Path '$csvFull' is missing required column(s): $($missing -join ', ')."
        }
    }
    $hasReasons = $csvRows.Count -gt 0 -and (@($csvRows[0].PSObject.Properties.Name) -contains 'Reasons')

    $trim = { param($s) if ($null -eq $s) { '' } else { ([string]$s).Trim().TrimEnd('\', '/') } }
    $audioExt = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($e in (Get-AudioExtension)) { [void]$audioExt.Add($e) }
    # 'direct' = audio files in the folder itself; 'nested' = audio only in subfolders.
    $audioKind = {
        param($dir)
        $direct = @(Get-ChildItem -LiteralPath $dir -File -Force -ErrorAction SilentlyContinue |
                Where-Object { $audioExt.Contains($_.Extension) }).Count
        if ($direct -gt 0) { return 'direct' }
        $nested = @(Get-ChildItem -LiteralPath $dir -File -Force -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $audioExt.Contains($_.Extension) }).Count
        if ($nested -gt 0) { return 'nested' }
        return 'none'
    }

    # --- Build one entry per CSV row ---------------------------------------------
    $entries = New-Object 'System.Collections.Generic.List[object]'
    $line = 1
    foreach ($r in $csvRows) {
        $line++
        $rename = ConvertTo-PlanFlag $r.RenameDirectory
        $sync = ConvertTo-PlanFlag $r.SyncSongs
        if ($null -eq $rename) {
            Write-Warning "Row $line ($($r.SourceDirectory)): unrecognised RenameDirectory value '$($r.RenameDirectory)'; treated as not selected."
            $rename = $false
        }
        if ($null -eq $sync) {
            Write-Warning "Row $line ($($r.SourceDirectory)): unrecognised SyncSongs value '$($r.SyncSongs)'; treated as not selected."
            $sync = $false
        }
        $src = & $trim $r.SourceDirectory
        $mat = & $trim $r.PossibleMatch
        $reasons = ''
        if ($hasReasons) { $reasons = [string]$r.Reasons }
        $result = [pscustomobject][ordered]@{
            SourceDirectory        = [string]$r.SourceDirectory
            PossibleMatch          = [string]$r.PossibleMatch
            RenameDirectory        = $rename
            SyncSongs              = $sync
            Status                 = ''
            CurrentSourceDirectory = $src
            Message                = ''
        }
        $entries.Add([pscustomobject]@{
                Line = $line; Source = $src; Match = $mat; Rename = $rename; Sync = $sync
                Reasons = $reasons; Result = $result; DoRename = $false; DoSync = $false
                NewName = $null; Parent = $null; Pending = $false
            })
    }

    $fail = {
        param($entry, $status, $message)
        $entry.Result.Status = $status
        $entry.Result.Message = $message
        Write-Warning "Row $($entry.Line) ($($entry.Source)): $message"
    }

    # --- Plan, rule 1 and 2: ignored rows, one selected row per source -------------
    $active = New-Object 'System.Collections.Generic.List[object]'
    foreach ($e in $entries) {
        if (-not $e.Rename -and -not $e.Sync) {
            $e.Result.Status = 'Ignored'
            $e.Result.Message = 'neither RenameDirectory nor SyncSongs is selected'
        }
        else { $active.Add($e) }
    }
    $bySource = @{}
    foreach ($e in $active) {
        $k = $e.Source.ToLowerInvariant()
        if (-not $bySource.ContainsKey($k)) { $bySource[$k] = New-Object 'System.Collections.Generic.List[object]' }
        $bySource[$k].Add($e)
    }
    $valid = New-Object 'System.Collections.Generic.List[object]'
    foreach ($e in $active) {
        $group = $bySource[$e.Source.ToLowerInvariant()]
        if ($group.Count -gt 1) {
            & $fail $e 'Skipped' "$($group.Count) rows selected for this source; select exactly one"
        }
        else { $valid.Add($e) }
    }

    # --- Rule 3 and 5: folders must exist; sync needs direct audio -----------------
    $stillValid = New-Object 'System.Collections.Generic.List[object]'
    foreach ($e in $valid) {
        if (-not $e.Source -or -not (Test-Path -LiteralPath $e.Source -PathType Container)) {
            & $fail $e 'Invalid' "source directory does not exist: '$($e.Source)'"
            continue
        }
        if (-not $e.Match -or -not (Test-Path -LiteralPath $e.Match -PathType Container)) {
            & $fail $e 'Invalid' "possible match is blank or does not exist: '$($e.Match)'"
            continue
        }
        $stillValid.Add($e)
    }

    # --- Rule 4: rename targets ----------------------------------------------------
    $claims = @{}
    foreach ($e in $stillValid) {
        if (-not $e.Rename) { continue }
        $leaf = Split-Path -Leaf $e.Source
        $new = Split-Path -Leaf $e.Match
        $e.Parent = Split-Path -Parent $e.Source
        if ($leaf -ceq $new) { continue }
        $e.NewName = $new
        $key = ($e.Parent + '\' + $new).ToLowerInvariant()
        if (-not $claims.ContainsKey($key)) { $claims[$key] = New-Object 'System.Collections.Generic.List[object]' }
        $claims[$key].Add($e)
    }
    $final = New-Object 'System.Collections.Generic.List[object]'
    foreach ($e in $stillValid) {
        if ($e.Rename -and $e.NewName) {
            $key = ($e.Parent + '\' + $e.NewName).ToLowerInvariant()
            $group = $claims[$key]
            if ($group.Count -gt 1) {
                $others = @($group | Where-Object { $_ -ne $e } | ForEach-Object { "'$($_.Source)'" })
                & $fail $e 'Invalid' "target '$($e.NewName)' claimed by $($others -join ', ')"
                continue
            }
            $leaf = Split-Path -Leaf $e.Source
            $targetPath = Join-Path $e.Parent $e.NewName
            if ((Test-Path -LiteralPath $targetPath) -and ($leaf -ine $e.NewName)) {
                & $fail $e 'Invalid' "rename target already exists: '$targetPath'"
                continue
            }
            $e.DoRename = $true
        }
        elseif ($e.Rename) {
            $e.Result.Message = 'already named'
        }
        $final.Add($e)
    }

    # --- Sync eligibility ----------------------------------------------------------
    foreach ($e in $final) {
        if (-not $e.Sync) { continue }
        $skipReason = $null
        if ($e.Reasons -match 'sync across disc subfolders is not supported') {
            $skipReason = 'sync across disc subfolders is not supported'
        }
        else {
            $a = & $audioKind $e.Source
            $b = & $audioKind $e.Match
            if (($a -eq 'nested') -or ($b -eq 'nested')) { $skipReason = 'sync across disc subfolders is not supported' }
        }
        if ($skipReason) {
            $e.Result.Message = (@($e.Result.Message, "sync skipped: $skipReason") | Where-Object { $_ }) -join '; '
            Write-Warning "Row $($e.Line) ($($e.Source)): sync skipped: $skipReason"
            if (-not $e.DoRename) { $e.Result.Status = 'Skipped' }
        }
        else { $e.DoSync = $true }
    }
    $todo = @($final | Where-Object { $_.DoRename -or $_.DoSync })
    foreach ($e in $final) {
        if (-not $e.DoRename -and -not $e.DoSync -and -not $e.Result.Status) {
            $e.Result.Status = 'Skipped'
            if (-not $e.Result.Message) { $e.Result.Message = 'nothing to do' }
            else { $e.Result.Message += '; nothing to do' }
        }
        $e.Pending = $e.DoRename
    }
    $renameCount = @($todo | Where-Object { $_.DoRename }).Count
    $syncCount = @($todo | Where-Object { $_.DoSync }).Count

    $forward = @{}
    foreach ($name in 'Verbose') {
        if ($PSBoundParameters.ContainsKey($name)) { $forward[$name] = $PSBoundParameters[$name] }
    }
    $runSync = {
        param($e)
        Sync-SongFiles -RenameDir $e.Result.CurrentSourceDirectory -ReferenceDir $e.Match -IgnoreExtension -DiscAware -TitleFallback `
            -TitleMatchThreshold $TitleMatchThreshold -WhatIf:$WhatIfPreference -Confirm:$false @forward | Out-Host
    }

    # --- Print the plan ------------------------------------------------------------
    foreach ($e in $todo) {
        $parts = @()
        if ($e.DoRename) { $parts += "rename to '$($e.NewName)'" }
        if ($e.DoSync) { $parts += 'sync songs' }
        Write-Host ("Plan: '{0}' -> {1} (match '{2}')" -f $e.Source, ($parts -join ' and '), $e.Match)
    }

    if ($todo.Count -gt 0) {
        $target = "$renameCount rename(s) and $syncCount sync(s)"
        $ok = Confirm-ShouldProcess -Cmdlet $PSCmdlet -Target $target -Action 'Apply the album match plan'
        if (-not $ok) {
            foreach ($e in $todo) {
                if ($WhatIfPreference) {
                    $e.Result.Status = 'Planned'
                    if ($e.DoRename -and $e.DoSync) {
                        $e.Result.Message = 'WhatIf: rename planned; sync would run after rename'
                    }
                    elseif ($e.DoRename) { $e.Result.Message = 'WhatIf: rename planned' }
                    else {
                        try { & $runSync $e }
                        catch {
                            Write-Warning "Sync-SongFiles failed for '$($e.Source)': $($_.Exception.Message)"
                        }
                        $e.Result.Message = 'WhatIf: sync planned'
                    }
                }
                else {
                    $e.Result.Status = 'Declined'
                    $e.Result.Message = 'confirmation declined'
                }
            }
        }
        else {
            # Renames, deepest path first. $renamed maps original path -> new leaf name.
            $renamed = @{}
            $renameFailed = @{}
            foreach ($e in @($todo | Where-Object { $_.DoRename } | Sort-Object -Property @{ Expression = { ($_.Source -split '\\').Count } } -Descending)) {
                try {
                    Rename-DirectorySafe -Path $e.Source -NewName $e.NewName
                    $renamed[$e.Source.ToLowerInvariant()] = $e.NewName
                }
                catch {
                    $renameFailed[$e.Source.ToLowerInvariant()] = $true
                    & $fail $e 'Failed' "could not rename to '$($e.NewName)': $($_.Exception.Message)"
                }
            }
            # Current path of every row, reflecting renames of itself and of its parents.
            foreach ($e in $final) {
                $segments = @($e.Source -split '\\')
                $cur = $segments[0]
                $orig = $segments[0]
                for ($i = 1; $i -lt $segments.Count; $i++) {
                    $orig = $orig + '\' + $segments[$i]
                    $name = $segments[$i]
                    if ($renamed.ContainsKey($orig.ToLowerInvariant())) { $name = $renamed[$orig.ToLowerInvariant()] }
                    $cur = $cur + '\' + $name
                }
                $e.Result.CurrentSourceDirectory = $cur
            }
            foreach ($e in $todo) {
                if ($e.Result.Status -eq 'Failed') { continue }
                $didRename = $e.DoRename
                $didSync = $false
                if ($e.DoSync) {
                    try {
                        & $runSync $e
                        $didSync = $true
                    }
                    catch {
                        & $fail $e 'Failed' "Sync-SongFiles failed: $($_.Exception.Message)"
                        continue
                    }
                }
                if ($didRename -and $didSync) { $e.Result.Status = 'RenamedAndSynced' }
                elseif ($didRename) { $e.Result.Status = 'Renamed' }
                else { $e.Result.Status = 'Synced' }
            }
        }
    }

    $results = [object[]]@($entries | ForEach-Object { $_.Result })
    if ($logFull -and -not $WhatIfPreference) {
        $lines = if ($PSVersionTable.PSVersion.Major -ge 6) { $results | ConvertTo-Csv } else { $results | ConvertTo-Csv -NoTypeInformation }
        $text = ($lines -join "`r`n") + "`r`n"
        [System.IO.File]::WriteAllText($logFull, $text, [System.Text.UTF8Encoding]::new($true))
    }
    return $results
}
