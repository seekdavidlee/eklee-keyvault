#!/usr/bin/env pwsh
#Requires -Version 7.4

<#
.SYNOPSIS
    Creates a labeled GitHub issue.

.DESCRIPTION
    Validates requirements and the requested issue-type label before creating
    one issue. Use -WhatIf to run every read-only preflight without mutation.

.PARAMETER Title
    Descriptive title for the new issue.

    .PARAMETER IssueType
        The repository label to apply: feature, enhancement, bug, or documentation.

.PARAMETER RequirementsFile
    Path to a non-empty Markdown file containing the detailed issue body.

.PARAMETER Requirements
    Markdown body supplied directly instead of a file. The script creates and
    removes its temporary body file, including on preview or failure.

.PARAMETER Repository
    Optional GitHub repository in owner/name format. Defaults to the current
    repository resolved by gh.

.EXAMPLE
    ./.github/skills/create-github-issue/scripts/New-GitHubIssue.ps1 `
        -Title 'Document local deployment' `
        -IssueType documentation `
        -RequirementsFile ./issue.md `
        -WhatIf

.NOTES
    Requires an authenticated GitHub CLI account with issue-write access for a
    live run. The script does not create labels.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High', DefaultParameterSetName = 'File')]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$Title,

    [Parameter(Mandatory = $true)]
    [ValidateSet('feature', 'enhancement', 'bug', 'documentation', IgnoreCase = $false)]
    [string]$IssueType,

    [Parameter(Mandatory = $true, ParameterSetName = 'File')]
    [ValidateNotNullOrEmpty()]
    [string]$RequirementsFile,

    [Parameter(Mandatory = $true, ParameterSetName = 'Content')]
    [ValidateNotNullOrEmpty()]
    [string]$Requirements,

    [Parameter()]
    [ValidatePattern('^[^/\s]+/[^/\s]+$')]
    [string]$Repository,

    [Parameter(DontShow = $true)]
    [switch]$NoMain
)

$ErrorActionPreference = 'Stop'

#region Functions

function Invoke-Gh {
    <#
    .SYNOPSIS
        Invokes the GitHub CLI and stops when it returns an unexpected code.
    #>
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,

        [Parameter()]
        [int[]]$AllowedExitCodes = @(0)
    )

    $Output = @(& gh @Arguments 2>&1)
    $ExitCode = $LASTEXITCODE

    if ($ExitCode -notin $AllowedExitCodes) {
        throw "gh $($Arguments -join ' ') failed with exit code ${ExitCode}: $($Output -join [Environment]::NewLine)"
    }

    return [pscustomobject]@{
        Output   = [string[]]$Output
        ExitCode = $ExitCode
    }
}

function Get-CanonicalRepository {
    <#
    .SYNOPSIS
        Resolves a repository to its canonical owner/name form.
    #>
    [OutputType([string])]
    param(
        [Parameter()]
        [string]$Repository
    )

    $Arguments = @('repo', 'view')
    if (-not [string]::IsNullOrWhiteSpace($Repository)) {
        $Arguments += $Repository
    }

    $Arguments += @('--json', 'nameWithOwner', '--jq', '.nameWithOwner')
    $Result = Invoke-Gh -Arguments $Arguments
    $CanonicalRepository = ($Result.Output | Select-Object -Last 1).ToString().Trim()

    if ([string]::IsNullOrWhiteSpace($CanonicalRepository)) {
        throw 'GitHub CLI did not resolve a repository.'
    }

    return $CanonicalRepository
}

function Get-RepositoryLabels {
    <#
    .SYNOPSIS
        Reads all label pages for one repository.
    #>
    [OutputType([hashtable[]])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Repository
    )

    $Endpoint = "repos/$Repository/labels?per_page=100"
    $Result = Invoke-Gh -Arguments @('api', '--method', 'GET', '--paginate', '--slurp', $Endpoint)
    $Pages = ($Result.Output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable

    return @($Pages | ForEach-Object { $_ })
}

function Get-IssueResult {
    <#
    .SYNOPSIS
        Creates the structured result returned by this script.
    #>
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Preview', 'Created')]
        [string]$Status,

        [Parameter(Mandatory = $true)]
        [string]$Repository,

        [Parameter(Mandatory = $true)]
        [ValidateSet('feature', 'enhancement', 'bug', 'documentation', IgnoreCase = $false)]
        [string]$IssueType,

        [Parameter(Mandatory = $true)]
        [string]$RequirementsFile,

        [Parameter()]
        [AllowNull()]
        [string]$IssueUrl
    )

    return [pscustomobject]@{
        Status           = $Status
        Repository       = $Repository
        IssueType        = $IssueType
        RequirementsFile = $RequirementsFile
        IssueUrl         = $IssueUrl
    }
}

function Invoke-GitHubIssueCreation {
    <#
    .SYNOPSIS
        Validates issue metadata and optionally creates the issue.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Title,

        [Parameter(Mandatory = $true)]
        [ValidateSet('feature', 'enhancement', 'bug', 'documentation', IgnoreCase = $false)]
        [string]$IssueType,

        [Parameter(Mandatory = $true)]
        [string]$RequirementsFile,

        [Parameter()]
        [string]$Repository
    )

    if ($null -eq (Get-Command gh -ErrorAction SilentlyContinue)) {
        throw 'GitHub CLI (gh) is required. Install it and authenticate before retrying.'
    }

    $null = Invoke-Gh -Arguments @('auth', 'status')

    $ResolvedRequirementsFile = (Resolve-Path -LiteralPath $RequirementsFile -ErrorAction Stop).Path
    $RequirementsItem = Get-Item -LiteralPath $ResolvedRequirementsFile -ErrorAction Stop
    if ($RequirementsItem.PSIsContainer) {
        throw "Requirements file '$RequirementsFile' must be a file, not a directory."
    }

    $Requirements = Get-Content -LiteralPath $ResolvedRequirementsFile -Raw -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($Requirements)) {
        throw "Requirements file '$RequirementsFile' must contain detailed issue requirements."
    }

    $CanonicalRepository = Get-CanonicalRepository -Repository $Repository
    $Labels = Get-RepositoryLabels -Repository $CanonicalRepository
    if ($IssueType -cnotin $Labels.name) {
        $AvailableLabels = @($Labels.name | Sort-Object) -join ', '
        throw "The '$IssueType' label does not exist in '$CanonicalRepository'. Available labels: $AvailableLabels"
    }

    if (-not $PSCmdlet.ShouldProcess("$CanonicalRepository issue", "Create '$Title'")) {
        return Get-IssueResult -Status 'Preview' -Repository $CanonicalRepository -IssueType $IssueType `
            -RequirementsFile $ResolvedRequirementsFile -IssueUrl $null
    }

    $CreateResult = Invoke-Gh -Arguments @(
        'issue', 'create', '--repo', $CanonicalRepository, '--title', $Title,
        '--body-file', $ResolvedRequirementsFile, '--label', $IssueType
    )
    $IssueUrl = ($CreateResult.Output | Select-Object -Last 1).ToString().Trim()

    return Get-IssueResult -Status 'Created' -Repository $CanonicalRepository -IssueType $IssueType `
        -RequirementsFile $ResolvedRequirementsFile -IssueUrl $IssueUrl
}

#endregion Functions

#region Main Execution

if (-not $NoMain -and $MyInvocation.InvocationName -notin @('.', '')) {
    $TemporaryBody = $null
    try {
        $BodyFile = $RequirementsFile
        if ($PSCmdlet.ParameterSetName -eq 'Content') {
            $TemporaryBody = [IO.Path]::GetTempFileName()
            Set-Content -LiteralPath $TemporaryBody -Value $Requirements -Encoding utf8 -NoNewline -WhatIf:$false -Confirm:$false
            $BodyFile = $TemporaryBody
        }
        $Result = Invoke-GitHubIssueCreation -Title $Title -IssueType $IssueType `
            -RequirementsFile $BodyFile `
            -Repository $Repository -WhatIf:$WhatIfPreference
        if ($TemporaryBody) {
            $Result.RequirementsFile = $null
            $Result | Add-Member -NotePropertyName Requirements -NotePropertyValue $Requirements
        }
        return $Result
    }
    catch {
        Write-Error -ErrorAction Continue "GitHub issue creation failed: $($_.Exception.Message)"
        exit 1
    }
    finally {
        if ($TemporaryBody) {
            Remove-Item -LiteralPath $TemporaryBody -Force -ErrorAction SilentlyContinue -WhatIf:$false -Confirm:$false
        }
    }
}
#endregion Main Execution