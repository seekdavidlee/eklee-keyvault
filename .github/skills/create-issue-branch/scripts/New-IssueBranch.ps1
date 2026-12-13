#!/usr/bin/env pwsh
#Requires -Version 7.4

<#
.SYNOPSIS
    Resolves or creates a typed issue branch from a remote release tip.
.DESCRIPTION
    Fetches origin and reuses release routing without falling back to main.
    Creation requires a clean checkout and supports WhatIf and Confirm.
.PARAMETER Issue
    Issue number or URL in the checkout repository.
.PARAMETER Type
    Work category: feature, fix, doc, or refactor.
.PARAMETER Slug
    Optional lowercase hyphenated description; otherwise derived from the title.
    The complete type/issue-slug branch name must be fewer than 50 characters.
.PARAMETER Base
    Optional explicit release/* branch when discovery is ambiguous.
.PARAMETER ExpectedBaseSha
    Verified release SHA from Resolve; required with Base and Slug for Create.
.PARAMETER CreationEvidence
    Recorded Created result required for Resume. Verifies repository, issue,
    source, release base, and starting-commit ancestry without switching branches.
.PARAMETER Action
    Resolve (default), Create, or Resume. Create and Resume ensure a milestone;
    only Create switches branches.
.PARAMETER Repository
    Optional owner/name, verified against the checkout.
.PARAMETER RepoRoot
    Repository checkout; defaults to this script's repository.
.OUTPUTS
    ExistingBranchFound with matching branch names, BaseSelectionRequired with
    release candidates, or Resolved, Preview, Created, or Resumed with the
    proposed or verified branch handoff.
.EXAMPLE
    ./New-IssueBranch.ps1 -Issue 60 -Type feature
.EXAMPLE
    ./New-IssueBranch.ps1 -Issue 60 -Type feature -Action Resume -CreationEvidence $Created
.NOTES
    Does not commit, push, or create a release branch.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Issue,
    [ValidateSet('feature', 'fix', 'doc', 'refactor')][string]$Type,
    [ValidatePattern('^[a-z0-9]+(?:-[a-z0-9]+)*$')][string]$Slug,
    [string]$Base,
    [string]$ExpectedBaseSha,
    [pscustomobject]$CreationEvidence,
    [ValidateSet('Resolve', 'Create', 'Resume')][string]$Action = 'Resolve',
    [string]$Repository,
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../../..')).Path
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../_shared/RepositoryTools.ps1')

if ($MyInvocation.InvocationName -ne '.') {
    if ([string]::IsNullOrWhiteSpace($Type)) {
        throw 'Type is required. Resolve the issue category and supply -Type feature, fix, doc, or refactor; interactive prompting is not supported.'
    }
    Push-Location $RepoRoot
    try {
        if ($Action -eq 'Create' -and (-not $Base -or -not $Slug -or -not $ExpectedBaseSha)) {
            throw 'Create requires the verified Base, Slug, and ExpectedBaseSha from Resolve.'
        }
        $InputContext = & (Join-Path $PSScriptRoot '../../implement-issue/scripts/Get-IssueContext.ps1') `
            -Issue $Issue -Repository $Repository -RepoRoot $RepoRoot
        if ($Action -eq 'Resume') {
            if (-not $CreationEvidence -or $CreationEvidence.Status -cne 'Created' -or
                $CreationEvidence.Base -cnotlike 'release/*' -or
                $CreationEvidence.BaseSha -cnotmatch '^(?:[0-9a-f]{40}|[0-9a-f]{64})$' -or
                $CreationEvidence.Slug -cnotmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') {
                throw 'Resume requires complete recorded branch-creation evidence from Created.'
            }
            $Context = $InputContext.Context
            $ExpectedSource = "$($Type.ToLowerInvariant())/$($InputContext.Issue.number)-$($CreationEvidence.Slug)"
            if ($ExpectedSource.Length -ge 50) {
                throw 'Recorded branch name must be fewer than 50 characters. Resume requires a separately authorized rename and updated evidence.'
            }
            if ($CreationEvidence.Context.Repository -cne $Context.Repository -or
                $CreationEvidence.Issue.number -ne $InputContext.Issue.number -or
                $CreationEvidence.Source -cne $ExpectedSource -or
                $Context.Source -cne $CreationEvidence.Source -or
                ($Base -and $Base -cne $CreationEvidence.Base) -or
                ($Slug -and $Slug -cne $CreationEvidence.Slug) -or
                ($ExpectedBaseSha -and $ExpectedBaseSha -cne $CreationEvidence.BaseSha)) {
                throw 'Resume evidence does not match the checkout repository, issue, source, or selected release.'
            }
            $Routing = Get-SkillRouting -Source $Context.Source -Base $CreationEvidence.Base
            try {
                $null = Invoke-SkillCommand git @('merge-base', '--is-ancestor', $CreationEvidence.BaseSha, 'HEAD')
            }
            catch {
                throw "Recorded starting SHA is not a verified ancestor of HEAD: $($_.Exception.Message)"
            }
            $Milestone = & (Join-Path $PSScriptRoot 'Set-IssueMilestone.ps1') `
                -Issue $Issue -Base $CreationEvidence.Base `
                -Repository $Context.Repository -RepoRoot $RepoRoot
            if ($Milestone.Status -eq 'Resolved') {
                if ($PSCmdlet.ShouldProcess($InputContext.Issue.url, 'Assign the missing release milestone before resuming')) {
                    $Milestone = & (Join-Path $PSScriptRoot 'Set-IssueMilestone.ps1') `
                        -Issue $Issue -Base $CreationEvidence.Base -Action Ensure `
                        -Repository $Context.Repository -RepoRoot $RepoRoot -Confirm:$false
                }
                else { $Milestone.Status = 'Preview' }
            }
            $Status = if ($Milestone.Status -eq 'Preview') { 'Preview' } else { 'Resumed' }
            return [pscustomobject]@{
                Status = $Status; Context = $Context; Issue = $InputContext.Issue
                Source = $Context.Source; Slug = $CreationEvidence.Slug
                Base = $CreationEvidence.Base; BaseSha = $CreationEvidence.BaseSha; Routing = $Routing
                Milestone = $Milestone
            }
        }
        if ($CreationEvidence) { throw 'CreationEvidence is only supported with Action Resume.' }
        $LocalBranches = Invoke-SkillCommand git @('for-each-ref', '--format=%(refname:strip=2)', 'refs/heads/')
        $OriginHeads = Invoke-SkillCommand git @('ls-remote', '--heads', 'origin')
        $OriginBranches = ($OriginHeads -split "`n") -creplace '^.+\trefs/heads/', ''
        $ExistingBranches = @(($LocalBranches -split "`n") + $OriginBranches |
            Where-Object {
                $_ -cmatch "/$($InputContext.Issue.number)(?:-|$)" -and
                (Get-SkillCommitIssue -Source $_) -eq $InputContext.Issue.number
            } |
            Sort-Object -CaseSensitive -Unique)
        if ($ExistingBranches.Count) {
            return [pscustomobject]@{
                Status = 'ExistingBranchFound'; Branches = $ExistingBranches
                Context = $InputContext.Context; Issue = $InputContext.Issue
            }
        }
        if (-not $Slug) {
            $Slug = [regex]::Replace($InputContext.Issue.title.ToLowerInvariant(), '[^a-z0-9]+', '-').Trim('-')
        }
        if ([string]::IsNullOrWhiteSpace($Slug)) {
            throw 'The issue title has no ASCII slug. Supply an explicit Slug.'
        }
        if ($Base -and $Base -cnotlike 'release/*') {
            throw 'Issue branches must start from a release/* branch, not main or another work branch.'
        }
        $Source = "$($Type.ToLowerInvariant())/$($InputContext.Issue.number)-$Slug"
        if ($Source.Length -ge 50) {
            throw "Branch name must be fewer than 50 characters (received $($Source.Length)). Supply a shorter meaningful -Slug and resolve again."
        }
        $null = Invoke-SkillCommand git @('check-ref-format', '--branch', $Source)
        $Routing = Get-SkillRouting -Source $Source -Base $Base
        if ($Routing.Status -eq 'BaseSelectionRequired') { return $Routing }
        $BaseSha = (Invoke-SkillCommand git @('rev-parse', "refs/remotes/origin/$($Routing.Base)")).Trim()
        if ($ExpectedBaseSha -and $ExpectedBaseSha -cne $BaseSha) {
            throw 'The release tip changed after resolution. Resolve again and verify the new starting SHA before retrying.'
        }
        $Context = Get-SkillContext -Repository $Repository
        $Milestone = & (Join-Path $PSScriptRoot 'Set-IssueMilestone.ps1') `
            -Issue $Issue -Base $Routing.Base -Repository $Context.Repository -RepoRoot $RepoRoot
        $Status = 'Resolved'
        if ($Action -eq 'Create') {
            if (-not [string]::IsNullOrWhiteSpace($Context.Worktree)) {
                throw 'Branch creation requires a clean worktree. Preserve existing changes and retry; do not stash or reset automatically.'
            }
            $Status = 'Preview'
            if ($PSCmdlet.ShouldProcess($Source, "Ensure the issue milestone and create branch from $($Routing.Base) at $BaseSha")) {
                $Milestone = & (Join-Path $PSScriptRoot 'Set-IssueMilestone.ps1') `
                    -Issue $Issue -Base $Routing.Base -Action Ensure `
                    -Repository $Context.Repository -RepoRoot $RepoRoot -Confirm:$false
                if ($Milestone.Status -notin @('AlreadyAssigned', 'Assigned')) {
                    throw 'Milestone assignment is required before creating the issue branch.'
                }
                $null = Invoke-SkillCommand git @('switch', '--create', $Source, '--no-track', $BaseSha)
                $Context = Get-SkillContext -Repository $Repository
                if ($Context.Source -cne $Source -or $Context.Head -cne $BaseSha) {
                    throw 'Issue branch verification failed: source or starting commit differs from the selected release.'
                }
                $Status = 'Created'
            }
        }
        [pscustomobject]@{
            Status = $Status; Context = $Context; Issue = $InputContext.Issue
            Source = $Source; Slug = $Slug; Base = $Routing.Base; BaseSha = $BaseSha; Routing = $Routing
            Milestone = $Milestone
        }
    }
    finally {
        Pop-Location
    }
}