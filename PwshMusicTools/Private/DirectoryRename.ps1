# Private: folder rename and plan-CSV flag helpers for Invoke-AlbumMatchPlan.
function Rename-DirectorySafe {
    <#
        Renames the folder at Path to NewName (a leaf name, not a path) without
        prompting. A change that only differs in case is done in two steps
        through a temporary name, because Windows treats the names as equal;
        if the second step fails the first is rolled back and the error is
        rethrown. Throws on failure.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$NewName
    )
    $leaf = Split-Path -Leaf $Path
    if ($leaf -ieq $NewName) {
        $parent = Split-Path -Parent $Path
        $tmp = $leaf + '.pmt-' + [guid]::NewGuid().ToString('N')
        Rename-Item -LiteralPath $Path -NewName $tmp -Confirm:$false -WhatIf:$false
        try {
            Rename-Item -LiteralPath (Join-Path $parent $tmp) -NewName $NewName -Confirm:$false -WhatIf:$false
        }
        catch {
            Rename-Item -LiteralPath (Join-Path $parent $tmp) -NewName $leaf -Confirm:$false -WhatIf:$false
            throw
        }
    }
    else {
        Rename-Item -LiteralPath $Path -NewName $NewName -Confirm:$false -WhatIf:$false
    }
}

function ConvertTo-PlanFlag {
    <#
        Reads a TRUE/FALSE cell from an edited plan CSV. TRUE, true, 1 and yes
        (any case, trimmed) give $true; FALSE, false, 0, no, blank and $null
        give $false; anything else gives $null so the caller can warn.
    #>
    param([AllowNull()][AllowEmptyString()][object]$Value)
    if ($null -eq $Value) { return $false }
    $text = ([string]$Value).Trim()
    if ($text -eq '') { return $false }
    if ($text -in @('true', '1', 'yes')) { return $true }
    if ($text -in @('false', '0', 'no')) { return $false }
    return $null
}
