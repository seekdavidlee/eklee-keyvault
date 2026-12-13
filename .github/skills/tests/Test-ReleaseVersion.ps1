#!/usr/bin/env pwsh
#Requires -Version 7.4

[CmdletBinding()]
param(
    [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
)

$ErrorActionPreference = 'Stop'
$scriptPath = Join-Path $RepoRoot '.github/skills/create-release/scripts/New-Release.ps1'
$uiSource = Join-Path $RepoRoot 'Eklee.KeyVault.UI'
$fixtureRoot = Join-Path ([IO.Path]::GetTempPath()) "release-tests-$([guid]::NewGuid().ToString('N'))"
$global:releaseTestMilestoneWrites = 0
$global:releaseTestMilestoneResponse = '[[]]'

function gh {
    $global:LASTEXITCODE = 0
    if ($args[0] -eq 'auth') { return 'authenticated' }
    if ($args[0] -eq 'repo') { return 'owner/repo' }
    if ($args -contains 'POST') { $global:releaseTestMilestoneWrites++; return '{}' }
    if ($args -contains '--jq') { return 'true' }
    if ($args -contains '--paginate') { return $global:releaseTestMilestoneResponse }
    throw "Unexpected gh invocation: $args"
}

function Assert-Release {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function New-ReleaseFixture {
    param([string]$Name)
    $root = Join-Path $fixtureRoot $Name
    $remote = Join-Path $fixtureRoot "$Name.git"
    $null = New-Item -ItemType Directory -Path (Join-Path $root 'Eklee.KeyVault.UI') -Force
    Copy-Item (Join-Path $uiSource 'package.json'), (Join-Path $uiSource 'package-lock.json') (Join-Path $root 'Eklee.KeyVault.UI')
    & git init --bare -q $remote
    if ($LASTEXITCODE -ne 0) { throw 'Failed to initialize bare remote.' }
    Push-Location $root
    try {
        & git init -q -b main
        & git config user.name 'Release Test'
        & git config user.email 'release-test@example.invalid'
        & git config core.autocrlf false
        & git add .
        & git commit -qm 'fixture'
        & git remote add origin $remote
        & git push -q -u origin main
        if ($LASTEXITCODE -ne 0) { throw 'Failed to initialize Git fixture.' }
    }
    finally { Pop-Location }
    return $root
}

try {
    . $scriptPath -Version '2.0.0'
    $clean = New-ReleaseFixture 'clean'
    $preview = Invoke-ReleasePreparation -Version '2.0.0' -RepoRoot $clean -WhatIf
    Assert-Release ($preview.WhatIf -and -not $preview.BranchCreated -and -not $preview.VersionCommit) 'Preview must not create the branch or version commit.'
    Assert-Release ($global:releaseTestMilestoneWrites -eq 0) 'Preview must not create a milestone.'
    $result = Invoke-ReleasePreparation -Version '2.0.0' -RepoRoot $clean -Confirm:$false
    Assert-Release ($result.MilestoneCreated -and -not $result.MilestoneReused -and $global:releaseTestMilestoneWrites -eq 1) 'A new release must create one milestone.'
    Assert-Release ($result.VersionCommit -and $result.BranchPushed -and $result.BranchCheckedOut) 'Clean release must commit, push, and check out the version.'
    Push-Location $clean
    try {
        $package = Get-Content 'Eklee.KeyVault.UI/package.json' -Raw | ConvertFrom-Json
        $lock = Get-Content 'Eklee.KeyVault.UI/package-lock.json' -Raw | ConvertFrom-Json -AsHashtable
        Assert-Release ($package.version -ceq '2.0.0' -and $lock.version -ceq '2.0.0' -and $lock.packages[''].version -ceq '2.0.0') 'All UI version fields must match the release.'
        Assert-Release ((& git rev-parse HEAD) -ceq $result.VersionCommit) 'Checked-out commit must be the version commit.'
        Assert-Release ((& git rev-parse 'origin/release/2.0.0') -ceq $result.VersionCommit) 'Remote branch must contain the version commit.'
        Assert-Release (@(& git status --porcelain).Count -eq 0) 'Clean release must leave a clean worktree.'
        $changed = @(& git diff-tree --no-commit-id --name-only -r $result.VersionCommit)
        Assert-Release ($changed.Count -eq 2 -and $changed -contains 'Eklee.KeyVault.UI/package.json' -and $changed -contains 'Eklee.KeyVault.UI/package-lock.json') 'Version commit must contain only package metadata.'
        Assert-Release (((& git log -1 --format=%B) -join "`n") -match 'Co-authored-by: Copilot <223556219\+Copilot@users\.noreply\.github\.com>') 'Version commit must include the co-author trailer.'
    }
    finally { Pop-Location }

    foreach ($state in @('open', 'closed')) {
        $reuse = New-ReleaseFixture "reuse-$state"
        $global:releaseTestMilestoneResponse = "[[{`"title`":`"2.1.0`",`"state`":`"$state`",`"html_url`":`"https://github.com/owner/repo/milestone/5`"}]]"
        $rejected = $false
        try { $null = Invoke-ReleasePreparation -Version '2.1.0' -RepoRoot $reuse -WhatIf }
        catch { $rejected = $_.Exception.Message -like "*$state*https://github.com/owner/repo/milestone/5*-ReuseMilestone*" }
        Assert-Release $rejected 'An existing milestone must require explicit reuse and report its state and URL.'
        $reusePreview = & $scriptPath -Version '2.1.0' -RepoRoot $reuse -ReuseMilestone -WhatIf
        Assert-Release ($reusePreview.MilestoneReused -and $reusePreview.ReuseMilestone -and $reusePreview.MilestoneState -ceq $state -and $reusePreview.MilestoneUrl -ceq 'https://github.com/owner/repo/milestone/5') 'Approved preview must report the existing milestone.'
        $reuseResult = & $scriptPath -Version '2.1.0' -RepoRoot $reuse -ReuseMilestone -Confirm:$false
        Assert-Release ($reuseResult.MilestoneReused -and -not $reuseResult.MilestoneCreated -and $reuseResult.BranchPushed -and $reuseResult.BranchCheckedOut) 'Approved reuse must complete the release without creating a milestone.'
        Assert-Release ($global:releaseTestMilestoneWrites -eq 1) 'Reusing a milestone must not write to GitHub milestones.'
    }

    $ambiguous = New-ReleaseFixture 'ambiguous'
    $global:releaseTestMilestoneResponse = '[[{"title":"2.1.1","state":"open"},{"title":"2.1.1","state":"closed"}]]'
    $rejected = $false
    try { $null = Invoke-ReleasePreparation -Version '2.1.1' -RepoRoot $ambiguous -ReuseMilestone -Confirm:$false }
    catch { $rejected = $_.Exception.Message -like '*Multiple GitHub milestones*' }
    Assert-Release $rejected 'Multiple matching milestones must be rejected even when reuse is approved.'
    Push-Location $ambiguous
    try { Assert-Release (@(& git branch --list 'release/2.1.1').Count -eq 0) 'Ambiguous milestones must not create a branch.' }
    finally { Pop-Location }
    $global:releaseTestMilestoneResponse = '[[]]'

    $forced = New-ReleaseFixture 'forced'
    [IO.File]::WriteAllText((Join-Path $forced 'local-change.txt'), 'approved local change')
    $forcedPackagePath = Join-Path $forced 'Eklee.KeyVault.UI/package.json'
    $forcedPackage = Get-Content -LiteralPath $forcedPackagePath -Raw | ConvertFrom-Json -AsHashtable
    $forcedPackage.version = '8.0.0'
    $forcedPackage | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $forcedPackagePath
    $forcedResult = Invoke-ReleasePreparation -Version '2.0.1' -RepoRoot $forced -Force -Confirm:$false
    Assert-Release ($forcedResult.LocalChangesIncluded -and $forcedResult.LocalChangesCommit -and $forcedResult.VersionCommit) 'Forced release must commit local changes before the version.'
    Push-Location $forced
    try {
        Assert-Release ((& git rev-parse 'HEAD^') -ceq $forcedResult.LocalChangesCommit) 'Version commit must follow the local changes commit.'
        $previousPackage = (& git show 'HEAD^:Eklee.KeyVault.UI/package.json' | ConvertFrom-Json)
        Assert-Release ($previousPackage.version -ceq '8.0.0') 'Forced package changes must be committed before the release version.'
        Assert-Release ((Get-Content 'local-change.txt' -Raw) -ceq 'approved local change') 'Forced release must retain approved local changes.'
        $package = Get-Content 'Eklee.KeyVault.UI/package.json' -Raw | ConvertFrom-Json
        $lock = Get-Content 'Eklee.KeyVault.UI/package-lock.json' -Raw | ConvertFrom-Json -AsHashtable
        Assert-Release ($package.version -ceq '2.0.1' -and $lock.version -ceq '2.0.1' -and $lock.packages[''].version -ceq '2.0.1') 'Forced release must synchronize all version fields.'
        Assert-Release (@(& git status --porcelain).Count -eq 0) 'Forced release must leave a clean worktree.'
    }
    finally { Pop-Location }

    $broken = New-ReleaseFixture 'broken'
    Push-Location $broken
    try {
        & git rm -q 'Eklee.KeyVault.UI/package-lock.json'
        & git commit -qm 'remove lockfile'
        & git push -q origin main
        if ($LASTEXITCODE -ne 0) { throw 'Failed to prepare broken fixture.' }
        $failed = $false
        try { $null = Invoke-ReleasePreparation -Version '2.0.2' -RepoRoot $broken -Confirm:$false }
        catch { $failed = $_.Exception.Message -like '*no push was attempted*' }
        Assert-Release $failed 'A version update failure must stop before push.'
        Assert-Release ((& git branch --show-current) -ceq 'main') 'A failed version update must not switch branches.'
        Assert-Release (@(& git ls-remote --heads origin 'refs/heads/release/2.0.2').Count -eq 0) 'A failed version update must not push the branch.'
    }
    finally { Pop-Location }
    Write-Output 'PASS: release preview, milestone creation and reuse, version commit, push, checkout, forced changes, and failure handling.'
}
finally {
    Remove-Variable -Name releaseTestMilestoneResponse, releaseTestMilestoneWrites -Scope Global -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $fixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
}
