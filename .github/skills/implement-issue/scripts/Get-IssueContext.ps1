#!/usr/bin/env pwsh
#Requires -Version 7.4

<#
.SYNOPSIS
    Reads an issue and checks the checkout without creating branches.
.PARAMETER Issue
    Issue number or GitHub issue URL in the checkout's repository.
.PARAMETER Repository
    Optional owner/name, verified against the checkout.
.PARAMETER RepoRoot
    Checkout to inspect; defaults to this script's repository.
.PARAMETER BranchHandoff
    Created or Resumed result from New-IssueBranch.ps1. Required for Ready.
.OUTPUTS
    Ready, FeatureBranchRequired, or BranchHandoffRequired, with checkout
    context and issue details. Ready also includes Source, Base, and BaseSha.
.EXAMPLE
    ./Get-IssueContext.ps1 -Issue 60
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Issue,
    [string]$Repository,
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../../..')).Path,
    [pscustomobject]$BranchHandoff
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../_shared/RepositoryTools.ps1')

if ($MyInvocation.InvocationName -ne '.') {
    Push-Location $RepoRoot
    try {
        $Context = Get-SkillContext -Repository $Repository
        $Details = Invoke-SkillJson @(
            'issue', 'view', $Issue, '--repo', $Context.Repository,
            '--json', 'number,url,title,body,comments,state'
        )
        if ($Details.url -cne "$($Context.RepositoryUrl)/issues/$($Details.number)") {
            throw 'The issue does not belong to the checkout repository.'
        }
        if (-not $BranchHandoff) {
            $Status = if ((Get-SkillCommitIssue -Source $Context.Source) -eq $Details.number) {
                'BranchHandoffRequired'
            }
            else { 'FeatureBranchRequired' }
            return [pscustomobject]@{ Status = $Status; Context = $Context; Issue = $Details }
        }
        if ($BranchHandoff.Status -cnotin @('Created', 'Resumed') -or
            $BranchHandoff.Milestone.Status -cnotin @('AlreadyAssigned', 'Assigned') -or
            $BranchHandoff.Context.Repository -cne $Context.Repository -or
            $BranchHandoff.Issue.number -ne $Details.number -or
            $BranchHandoff.Source -cne $Context.Source -or
            $BranchHandoff.Context.Head -cne $Context.Head -or
            (Get-SkillCommitIssue -Source $Context.Source) -ne $Details.number -or
            $BranchHandoff.Base -cnotlike 'release/*' -or
            $BranchHandoff.BaseSha -cnotmatch '^(?:[0-9a-f]{40}|[0-9a-f]{64})$') {
            throw 'Branch handoff is incomplete or does not match the current repository, issue, source, or HEAD. Create or resume the issue branch to obtain a verified handoff.'
        }
        [pscustomobject]@{
            Status = 'Ready'; Context = $Context; Issue = $Details
            Source = $BranchHandoff.Source; Base = $BranchHandoff.Base; BaseSha = $BranchHandoff.BaseSha
        }
    }
    finally {
        Pop-Location
    }
}