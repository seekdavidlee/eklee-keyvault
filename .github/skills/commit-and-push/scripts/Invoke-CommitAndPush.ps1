#!/usr/bin/env pwsh
#Requires -Version 7.4

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('Preview', 'Commit', 'Push')][string]$Action,
    [Parameter(Mandatory)][string]$ExpectedBranch,
    [string[]]$TaskFiles,
    [string]$Message,
    [ValidateRange(0, [int]::MaxValue)][int]$IssueNumber,
    [string]$ApprovedFingerprint,
    [pscustomobject]$CommitReceipt,
    [switch]$CommitAuthorized,
    [switch]$PushAuthorized,
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../../..')).Path
)

. (Join-Path $PSScriptRoot '../../_shared/RepositoryTools.ps1')

function Get-ChangedPaths {
    param([string[]]$GitArguments)
    (Invoke-SkillCommand git $GitArguments) -split "`0" | Where-Object { $_ }
}

function Add-MessageTrailer {
    param([string]$Text, [string]$Trailer, [ValidateSet('start', 'end')][string]$Position)

    $OutputEncoding = [Text.UTF8Encoding]::new($false)
    $Output = @($Text | git interpret-trailers --no-divider --where $Position --if-exists addIfDifferent --if-missing add --trailer $Trailer)
    if ($LASTEXITCODE -ne 0) { throw "Git could not prepare the commit trailer block (exit code $LASTEXITCODE)." }
    return ($Output -join "`n").TrimEnd("`n")
}

function Test-SamePaths {
    param([string[]]$Actual, [string[]]$Expected)
    return ($Actual.Count -eq $Expected.Count -and -not @($Actual | Where-Object { $_ -cnotin $Expected }).Count)
}

function Assert-CurrentHead {
    param([string]$ExpectedHead)
    if ((Invoke-SkillCommand git @('branch', '--show-current')).Trim() -cne $ExpectedBranch -or
        (Invoke-SkillCommand git @('rev-parse', 'HEAD')).Trim() -cne $ExpectedHead) {
        throw 'Branch or HEAD changed during publication.'
    }
}

function Assert-OrdinaryCommit {
    foreach ($State in @('MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-apply', 'rebase-merge', 'sequencer')) {
        $StatePath = Invoke-SkillCommand git @('rev-parse', '--git-path', $State)
        if (Test-Path -LiteralPath $StatePath) { throw "Git operation in progress ($State)." }
    }
}

function Get-ApprovedFiles {
    param([string[]]$Paths)
    foreach ($Path in $Paths) {
        if (-not $Path -or [IO.Path]::IsPathRooted($Path) -or $Path.Contains('\') -or
            $Path -match '(^|/)\.\.?(/|$)|//|/$|[\x00-\x1f]') {
            throw 'Task files must be explicit, repository-relative Git paths.'
        }
        $Part = $Path
        while ($Part) {
            $Item = $null
            try { $Item = Get-Item -LiteralPath $Part -Force }
            catch [System.Management.Automation.ItemNotFoundException] {}
            if ($Item.LinkType) {
                throw "Task paths through symbolic links are not supported: $Path"
            }
            $Part = Split-Path -Parent $Part
        }
        if (Test-Path -LiteralPath $Path -PathType Container) {
            throw "Select individual files, not directories: $Path"
        }
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            [ordered]@{
                Path = $Path
                Hash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
                Executable = (-not $IsWindows -and
                    [bool]([IO.File]::GetUnixFileMode((Join-Path $Root $Path)) -band [IO.UnixFileMode]::UserExecute))
            }
        }
        else {
            [ordered]@{ Path = $Path; Hash = $null; Executable = $false }
        }
    }
}

function Assert-VerifiedCommit {
    param($Receipt)
    $Sha = '^(?:[0-9a-f]{40}|[0-9a-f]{64})$'
    if ($Receipt.Status -cne 'Committed' -or $Receipt.Repository -cne $Context.Repository -or
        $Receipt.Branch -cne $ExpectedBranch -or $Receipt.PushUrl -cne $PushUrl -or
        $Receipt.Commit -cnotmatch $Sha -or $Receipt.Head -cnotmatch $Sha -or
        $Receipt.Tree -cnotmatch $Sha -or -not $Receipt.TaskFiles -or -not $Receipt.Message) {
        throw 'Commit receipt does not match the repository, branch, or push destination.'
    }
    Assert-CurrentHead $Receipt.Commit
    $Info = Invoke-SkillCommand git @('show', '-s', '--format=%P%n%T%n%B', $Receipt.Commit)
    $Parent, $Tree, $CommittedMessage = $Info -split "`n", 3
    $Files = @(Get-ChangedPaths @(
        'diff-tree', '--no-commit-id', '--no-renames', '--name-only', '-r', '-z', $Receipt.Commit
    ))
    if ($Parent -cne $Receipt.Head -or $Tree -cne $Receipt.Tree -or
        $CommittedMessage.TrimEnd("`n") -cne $Receipt.Message -or
        -not (Test-SamePaths $Files $Receipt.TaskFiles)) {
        throw "Commit $($Receipt.Commit) failed verification; no push was attempted."
    }
}

$PreviousLocks = $env:GIT_OPTIONAL_LOCKS
Push-Location -LiteralPath $RepoRoot
try {
    $env:GIT_OPTIONAL_LOCKS = '0'
    $Root = Invoke-SkillCommand git @('rev-parse', '--show-toplevel')
    Set-Location -LiteralPath $Root
    $Context = Get-SkillContext
    if ($Context.Source -cne $ExpectedBranch) { throw 'Current branch does not match the expected branch.' }
    $PushUrl = Invoke-SkillCommand git @('remote', 'get-url', '--push', '--all', 'origin')
    $AllowedUrls = @($Context.RepositoryUrl, "$($Context.RepositoryUrl).git",
        "git@github.com:$($Context.Repository)", "git@github.com:$($Context.Repository).git")
    if ($PushUrl -cnotin $AllowedUrls) { throw 'Origin must have one push URL matching the verified GitHub repository.' }

    if ($Action -eq 'Push') {
        if (-not $PushAuthorized -or $CommitAuthorized -or -not $CommitReceipt) {
            throw 'Push requires separate named-branch approval and the verified commit receipt.'
        }
        Assert-VerifiedCommit $CommitReceipt
        $Commit = $CommitReceipt.Commit
        $Ref = "refs/heads/$ExpectedBranch"
        if (-not $PSCmdlet.ShouldProcess("$PushUrl $Ref", "Push $Commit")) { return }
        Assert-CurrentHead $Commit
        try {
            $null = Invoke-SkillCommand git @(
                '-c', 'push.followTags=false', '-c', 'push.recurseSubmodules=no',
                'push', '--porcelain', $PushUrl, "${Commit}:$Ref"
            )
            $Remote = Invoke-SkillCommand git @('ls-remote', '--heads', $PushUrl, $Ref)
            if ($Remote -cne "$Commit`t$Ref") { throw 'Remote branch does not point to the approved commit.' }
        }
        catch {
            throw "Could not verify push of $Commit to $Ref. Inspect the remote before retrying. $($_.Exception.Message)"
        }
        return [pscustomobject]@{ Status = 'Published'; Repository = $Context.Repository; Branch = $ExpectedBranch; Commit = $Commit }
    }

    if ($Action -eq 'Commit' -and (-not $CommitAuthorized -or $PushAuthorized -or -not $ApprovedFingerprint)) {
        throw 'Commit requires separate approval of the preview fingerprint.'
    }
    $ResolvedIssue = Get-SkillCommitIssue -Source $Context.Source -IssueNumber $IssueNumber
    if (-not $ResolvedIssue -and $ExpectedBranch -cnotlike 'release/*') { throw 'A verified issue is required outside release/*.' }
    if ($ResolvedIssue) {
        $Issue = Invoke-SkillJson @('issue', 'view', "$ResolvedIssue", '--repo', $Context.Repository, '--json', 'number,url')
        if ($Issue.number -ne $ResolvedIssue -or $Issue.url -cne "$($Context.RepositoryUrl)/issues/$ResolvedIssue") {
            throw 'GitHub did not verify the issue in the checkout repository.'
        }
    }
    if (-not $TaskFiles -or [string]::IsNullOrWhiteSpace($Message)) { throw 'Task files and a complete commit message are required.' }
    $FinalMessage = ($Message -replace "`r`n", "`n").TrimEnd("`n")
    if ($FinalMessage -match '[\x00\r]') { throw 'Commit message contains an invalid control character.' }
    foreach ($Line in $FinalMessage -split "`n") {
        if ($Line -match '^\s*Refs\s*#' -and (-not $ResolvedIssue -or $Line -cne "Refs #$ResolvedIssue")) {
            throw 'Commit message contains a conflicting or malformed issue reference.'
        }
    }
    $Metadata = @()
    if ($ResolvedIssue -and $FinalMessage -cnotmatch "(?m)^Refs #${ResolvedIssue}$") {
        $Metadata += "Refs #$ResolvedIssue"
    }
    if ($FinalMessage -cnotmatch '(?m)^.+ - Generated by Copilot$') {
        $Metadata += "$([char]::ConvertFromUtf32(0x1F4E6)) - Generated by Copilot"
    }
    if ($Metadata.Count) {
        # Let Git locate the existing trailer block instead of parsing trailer syntax ourselves.
        $Marker = "KeyVault-Publication-Marker: $([guid]::NewGuid())"
        $WithMarker = Add-MessageTrailer $FinalMessage $Marker start
        if ($WithMarker -cnotmatch "(?m)^$([regex]::Escape($Marker))$") {
            throw 'Git did not identify where to insert commit metadata.'
        }
        $FinalMessage = $WithMarker.Replace($Marker, ($Metadata -join "`n`n") + "`n").TrimEnd("`n")
    }
    if ($ResolvedIssue) {
        Assert-SkillCommitIssueReference -Message $FinalMessage -IssueNumber $ResolvedIssue
        if ($FinalMessage -cnotmatch "(?m)\n\nRefs #${ResolvedIssue}$" -or $FinalMessage.StartsWith("Refs #$ResolvedIssue")) {
            throw 'Separate the standalone issue reference from the commit subject and body with a blank line.'
        }
    }
    $Trailer = 'Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>'
    $FinalMessage = Add-MessageTrailer $FinalMessage $Trailer end

    Assert-OrdinaryCommit
    $StagedArgs = @('diff', '--cached', '--name-only', '-z', '--no-renames', '--')
    if (@(Get-ChangedPaths $StagedArgs).Count) { throw 'The index already contains staged changes.' }
    $TaskFiles = @($TaskFiles | Sort-Object -CaseSensitive -Unique)
    $Working = @(
        Get-ChangedPaths @('diff', '--name-only', '-z', '--no-renames', 'HEAD', '--')
        Get-ChangedPaths @('ls-files', '-z', '--others', '--exclude-standard')
    )
    if (@($TaskFiles | Where-Object { $_ -cnotin $Working }).Count) {
        throw 'Every task file must be a changed, nonignored repository path.'
    }
    $Files = @(Get-ApprovedFiles $TaskFiles)
    $Identity = [ordered]@{
        Repository = $Context.Repository; Root = $Root; Branch = $ExpectedBranch; Head = $Context.Head
        PushUrl = $PushUrl; IssueNumber = $ResolvedIssue; Message = $FinalMessage; Files = $Files
    }
    $Snapshot = $Identity | ConvertTo-Json -Compress -Depth 6
    $Fingerprint = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Snapshot)))
    $Preview = [pscustomobject]@{
        Status = 'Preview'; Repository = $Context.Repository; Branch = $ExpectedBranch; Head = $Context.Head
        PushUrl = $PushUrl; IssueNumber = $ResolvedIssue; TaskFiles = $TaskFiles
        Message = $FinalMessage; Fingerprint = $Fingerprint
    }
    if ($Action -eq 'Preview') { return $Preview }
    if ($Fingerprint -cne $ApprovedFingerprint) { throw 'The approved preview is stale. Preview and approve the changes again.' }
    if (-not $PSCmdlet.ShouldProcess("$($Context.Repository) $ExpectedBranch", 'Commit approved files')) { return $Preview }

    $ExpectedBlobs = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($File in $Files) {
        if ($File.Hash) {
            $ExpectedBlobs[$File.Path] = (Invoke-SkillCommand git @('hash-object', "--path=$($File.Path)", '--', $File.Path)).Trim()
        }
    }
    Assert-CurrentHead $Context.Head
    if (@(Get-ChangedPaths $StagedArgs).Count) { throw 'The index already contains staged changes.' }
    $null = Invoke-SkillCommand git (@('--literal-pathspecs', 'add', '--') + $TaskFiles)
    $Staged = @(Get-ChangedPaths $StagedArgs)
    if (-not (Test-SamePaths $Staged $TaskFiles)) {
        throw 'Staged paths differ from the approved files. Inspect the index before retrying.'
    }
    foreach ($File in $Files) {
        $Entry = Invoke-SkillCommand git @('--literal-pathspecs', 'ls-files', '--stage', '--', $File.Path)
        if (($File.Hash -and $Entry -cnotmatch "^100(644|755) $($ExpectedBlobs[$File.Path]) 0`t") -or
            (-not $File.Hash -and $Entry)) {
            throw "Staged content differs from the preview: $($File.Path). Inspect the index before retrying."
        }
    }
    $RestagedFiles = @(Get-ApprovedFiles $TaskFiles)
    if ((ConvertTo-Json -InputObject $RestagedFiles -Compress) -cne (ConvertTo-Json -InputObject $Files -Compress)) {
        throw 'Selected files changed while staging. Inspect the index before retrying.'
    }
    $Tree = (Invoke-SkillCommand git @('write-tree')).Trim()
    $TreeFiles = @(Get-ChangedPaths @(
        'diff-tree', '--no-commit-id', '--no-renames', '--name-only', '-r', '-z', $Context.Head, $Tree
    ))
    if (-not (Test-SamePaths $TreeFiles $TaskFiles)) {
        throw 'Staged tree differs from the approved files. Inspect the index before retrying.'
    }
    Assert-OrdinaryCommit
    Assert-CurrentHead $Context.Head
    $null = Invoke-SkillCommand git @('commit', '--cleanup=verbatim', '-m', $FinalMessage)
    $Receipt = [pscustomobject]@{
        Status = 'Committed'; Repository = $Context.Repository; Branch = $ExpectedBranch; Head = $Context.Head
        Commit = (Invoke-SkillCommand git @('rev-parse', 'HEAD')).Trim(); Tree = $Tree
        PushUrl = $PushUrl; IssueNumber = $ResolvedIssue; TaskFiles = $TaskFiles; Message = $FinalMessage
    }
    Assert-VerifiedCommit $Receipt
    return $Receipt
}
finally {
    $env:GIT_OPTIONAL_LOCKS = $PreviousLocks
    Pop-Location
}
