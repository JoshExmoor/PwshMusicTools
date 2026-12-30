# Private helpers for Find-AlbumMatch: read a file listing (CSV or live folder),
# group the audio files into albums, and build an inverted title index over the
# destination albums. Listings hold ~250k rows, so per-file data lives in
# parallel arrays, not in one object per file.
function Read-MusicListing {
    <#
        Reads a Name/FullName/Directory/Length listing (as written by
        Get-ChildItem | Export-Csv) and returns an object with Root, Dir[] and
        Name[] for the audio files only (non-empty Directory and an extension
        from Get-AudioExtension). Root is the parent of the first row's
        FullName: listings start with the children of the folder they list and
        never contain the folder itself. Falls back to the shortest FullName's
        parent. Throws, naming -Path, when the FullName/Directory columns are
        missing.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
        throw "Listing '$full' does not exist."
    }
    $rows = @(Import-Csv -LiteralPath $full -Encoding UTF8)
    if ($rows.Count -eq 0) { throw "Listing '$full' has no rows." }
    $cols = @($rows[0].PSObject.Properties.Name)
    if ($cols -notcontains 'FullName' -or $cols -notcontains 'Directory') {
        throw "Listing '$full' needs the columns FullName and Directory (found: $($cols -join ', '))."
    }
    $ext = [System.Collections.Generic.HashSet[string]]::new([string[]](Get-AudioExtension), [System.StringComparer]::OrdinalIgnoreCase)
    $dirs = [System.Collections.Generic.List[string]]::new()
    $names = [System.Collections.Generic.List[string]]::new()
    $firstFull = $null
    $shortest = $null
    foreach ($r in $rows) {
        $fn = $r.FullName
        if ([string]::IsNullOrEmpty($fn)) { continue }
        if ($null -eq $firstFull) { $firstFull = $fn }
        if ($null -eq $shortest -or $fn.Length -lt $shortest.Length) { $shortest = $fn }
        $d = $r.Directory
        if ([string]::IsNullOrEmpty($d)) { continue }
        $leaf = [System.IO.Path]::GetFileName($fn)
        if ($ext.Contains([System.IO.Path]::GetExtension($leaf))) {
            $dirs.Add($d.TrimEnd('\', '/'))
            $names.Add($leaf)
        }
    }
    $rootSource = if ($firstFull) { $firstFull } else { $shortest }
    $root = [System.IO.Path]::GetDirectoryName($rootSource)
    if (-not $root) { $root = [System.IO.Path]::GetPathRoot($rootSource) }
    [pscustomobject][ordered]@{
        Root = $root.TrimEnd('\', '/')
        Dir  = $dirs.ToArray()
        Name = $names.ToArray()
    }
}
function Get-LiveListing {
    <#
        Same result shape as Read-MusicListing, from a real folder. Walks the
        tree without following reparse points (links / junctions) and skips
        folders it cannot read.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not (Test-Path -LiteralPath $full -PathType Container)) {
        throw "Directory '$full' does not exist."
    }
    $root = $full.TrimEnd('\', '/')
    $ext = [System.Collections.Generic.HashSet[string]]::new([string[]](Get-AudioExtension), [System.StringComparer]::OrdinalIgnoreCase)
    $dirs = [System.Collections.Generic.List[string]]::new()
    $names = [System.Collections.Generic.List[string]]::new()
    $stack = [System.Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
    $stack.Push([System.IO.DirectoryInfo]::new($full))
    while ($stack.Count -gt 0) {
        $d = $stack.Pop()
        try {
            foreach ($f in $d.EnumerateFiles()) {
                if ($ext.Contains($f.Extension)) {
                    $dirs.Add($d.FullName.TrimEnd('\', '/'))
                    $names.Add($f.Name)
                }
            }
            foreach ($sd in $d.EnumerateDirectories()) {
                if (-not ($sd.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { $stack.Push($sd) }
            }
        }
        catch [System.UnauthorizedAccessException] { Write-Verbose "Skipped '$($d.FullName)': access denied." }
        catch [System.IO.IOException] { Write-Verbose "Skipped '$($d.FullName)': $($_.Exception.Message)" }
    }
    [pscustomobject][ordered]@{
        Root = $root
        Dir  = $dirs.ToArray()
        Name = $names.ToArray()
    }
}
function New-AlbumTable {
    <#
        Groups the audio files of a listing into albums. An album is the folder
        that directly holds audio, except a folder named like a disc (CD1,
        Disc 2, Volume 3 ...: Get-DiscFolderNumber) below the root, whose album
        is its parent; each of its files then carries that disc number.
        Returns [object[]] of albums: Id (-1 until indexed), Path, Name (leaf),
        Root, AncestorNames (every folder between Root and the album), Artist
        (the folder directly above the album, blank at depth 1), LeadingYear
        ([int] or $null), DiscSplit, Prefixed (flat folder numbered 101, 102 ..
        201 ...), Count, and Tracks: parallel arrays Disc, Track, Title, Key and
        File (the full path of each audio file).
        Per-track (disc, track): disc sub-folders -> (folder number, track);
        flat disc-prefixed -> (floor(v/100), v%100); otherwise (1, v).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Files,
        [Parameter(Mandatory)][string]$Root
    )
    $cmp = [System.StringComparer]::OrdinalIgnoreCase
    $groups = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[string]]]::new($cmp)
    $discs = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[int]]]::new($cmp)
    $fullPaths = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[string]]]::new($cmp)
    for ($i = 0; $i -lt $Files.Name.Count; $i++) {
        $dir = $Files.Dir[$i]
        $albumDir = $dir
        $disc = 0
        if ($dir.Length -gt $Root.Length) {
            $n = Get-DiscFolderNumber -Name ([System.IO.Path]::GetFileName($dir))
            if ($null -ne $n) {
                $parent = [System.IO.Path]::GetDirectoryName($dir)
                if ($parent -and $parent.Length -gt $Root.Length) {
                    $albumDir = $parent
                    $disc = $n
                }
            }
        }
        $list = $null
        if (-not $groups.TryGetValue($albumDir, [ref]$list)) {
            $list = [System.Collections.Generic.List[string]]::new()
            $groups[$albumDir] = $list
            $discs[$albumDir] = [System.Collections.Generic.List[int]]::new()
            $fullPaths[$albumDir] = [System.Collections.Generic.List[string]]::new()
        }
        $list.Add($Files.Name[$i])
        $discs[$albumDir].Add($disc)
        $fullPaths[$albumDir].Add([System.IO.Path]::Combine($dir, $Files.Name[$i]))
    }
    $albums = [System.Collections.Generic.List[object]]::new()
    foreach ($path in @($groups.Keys | Sort-Object)) {
        $names = $groups[$path]
        $fileDisc = $discs[$path]
        $n = $names.Count
        $vals = [int[]]::new($n)
        $keys = [string[]]::new($n)
        $titles = [string[]]::new($n)
        $hasValue = $true
        $min = [int]::MaxValue
        $anyMultiple = $false
        $split = $false
        for ($i = 0; $i -lt $n; $i++) {
            $info = Get-TrackInfo -Name $names[$i]
            $keys[$i] = $info.Key
            $titles[$i] = $info.Title
            if ($null -eq $info.Value) { $hasValue = $false; $vals[$i] = 0 }
            else {
                $vals[$i] = $info.Value
                if ($info.Value -lt $min) { $min = $info.Value }
                if ($info.Value % 100 -eq 0) { $anyMultiple = $true }
            }
            if ($fileDisc[$i] -gt 0) { $split = $true }
        }
        # Same rule as Test-TrackSequence's DiscPrefixed (all >= 101, none a
        # multiple of 100), inlined because this runs once per album.
        $prefixed = (-not $split) -and $hasValue -and $n -gt 0 -and $min -ge 101 -and -not $anyMultiple
        $disc = [int[]]::new($n)
        $track = [int[]]::new($n)
        for ($i = 0; $i -lt $n; $i++) {
            if ($split) {
                $disc[$i] = if ($fileDisc[$i] -gt 0) { $fileDisc[$i] } else { 1 }
                $track[$i] = $vals[$i]
            }
            elseif ($prefixed) {
                $disc[$i] = [int][Math]::Floor($vals[$i] / 100)
                $track[$i] = $vals[$i] % 100
            }
            else {
                $disc[$i] = 1
                $track[$i] = $vals[$i]
            }
        }
        $rel = if ($path.Length -gt $Root.Length) { $path.Substring($Root.Length).Trim('\', '/') } else { '' }
        $segs = @(if ($rel) { $rel -split '[\\/]' })
        $leaf = if ($segs.Count) { $segs[-1] } else { [System.IO.Path]::GetFileName($Root) }
        $ancestors = [string[]]@(if ($segs.Count -gt 1) { $segs[0..($segs.Count - 2)] })
        $year = $null
        $ym = [regex]::Match($leaf, '^(19|20)\d{2}\b')
        if ($ym.Success) { $year = [int]$ym.Value }
        $albums.Add([pscustomobject][ordered]@{
                Id            = -1
                Path          = $path
                Name          = $leaf
                Root          = $Root
                AncestorNames = $ancestors
                Artist        = if ($ancestors.Count) { $ancestors[-1] } else { '' }
                LeadingYear   = $year
                DiscSplit     = $split
                Prefixed      = $prefixed
                Count         = $n
                Tracks        = [pscustomobject][ordered]@{ Disc = $disc; Track = $track; Title = $titles; Key = $keys; File = $fullPaths[$path].ToArray() }
            })
    }
    return [object[]]$albums.ToArray()
}
function Get-AlbumNameKey {
    <#
        Compact comparison key for an album folder name: leading year, bracket
        tags, accents, case and punctuation removed.
    #>
    param([string]$Name)
    return (ConvertTo-TitleKey -Text ($Name -replace '^(19|20)\d{2}\s*[-._]?\s*', '')).Compact
}
function Build-TitleIndex {
    <#
        Inverted index over destination albums. Assigns each album its Id (its
        position in -Albums) and returns Titles (Dictionary: title key -> the
        List[int] of unique album ids holding it), Names (Dictionary: album name
        key -> album ids, so same-named albums can be scored with few shared
        titles) and Weight (Dictionary:
        title key -> 1 / (1 + factor * ln(document frequency))), so a title in
        many albums counts for less than a rare one.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Albums)
    $factor = $script:AlbumMatchSettings.WeightLogFactor
    $titles = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[int]]]::new([System.StringComparer]::Ordinal)
    for ($id = 0; $id -lt $Albums.Count; $id++) {
        $a = $Albums[$id]
        $a.Id = $id
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($k in $a.Tracks.Key) {
            if ($k -eq '' -or -not $seen.Add($k)) { continue }
            $list = $null
            if (-not $titles.TryGetValue($k, [ref]$list)) {
                $list = [System.Collections.Generic.List[int]]::new()
                $titles[$k] = $list
            }
            $list.Add($id)
        }
    }
    $names = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[int]]]::new([System.StringComparer]::Ordinal)
    foreach ($a in $Albums) {
        $nk = Get-AlbumNameKey -Name $a.Name
        if ($nk.Length -lt 3) { continue }
        $nl = $null
        if (-not $names.TryGetValue($nk, [ref]$nl)) {
            $nl = [System.Collections.Generic.List[int]]::new()
            $names[$nk] = $nl
        }
        $nl.Add($a.Id)
    }
    $weight = [System.Collections.Generic.Dictionary[string, double]]::new([System.StringComparer]::Ordinal)
    foreach ($kv in $titles.GetEnumerator()) {
        $weight[$kv.Key] = 1.0 / (1.0 + $factor * [Math]::Log($kv.Value.Count))
    }
    [pscustomobject][ordered]@{ Titles = $titles; Names = $names; Weight = $weight }
}
