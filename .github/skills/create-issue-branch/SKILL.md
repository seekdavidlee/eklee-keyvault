---
name: create-issue-branch
description: "Create a typed issue branch from a verified release tip or verify an existing branch before resuming issue implementation."
---

## Inputs

- `Issue`: issue number or URL.
- `Type`: `feature`, `fix`, `doc`, or `refactor`. Honor the supplied type or
  infer it from the issue criteria; ask if ambiguous. To read the issue first,
  use [Get-IssueContext.ps1](../implement-issue/scripts/Get-IssueContext.ps1)
  without a branch handoff.
- `Slug`: concise lowercase hyphenated description of the issue's core change.
  Prefer `category-management` to a copy of the full issue title. If a
  user-supplied slug is rejected for length, ask for a shorter one.
- `Base`, `Repository`, `RepoRoot`: optional release branch and checkout identity.
- `Action`: `Resolve` (default), `Create`, or `Resume`.

## Invocation And Approval

Run [New-IssueBranch.ps1](scripts/New-IssueBranch.ps1) from the repository root:

```powershell
$Branch = & ./.github/skills/create-issue-branch/scripts/New-IssueBranch.ps1 -Issue 60 -Type feature -Slug release-routing
```

Use the `Resolved` proposal for `Create`. An issue implementation request
authorizes branch creation without a separate branch-creation approval.
A resolve-only request remains read-only. Honor explicit user limits; obtain
approval for other mutations.

```powershell
$Created = & ./.github/skills/create-issue-branch/scripts/New-IssueBranch.ps1 -Issue 60 -Type feature -Action Create -Base $Branch.Base -Slug $Branch.Slug -ExpectedBaseSha $Branch.BaseSha -Confirm:$false
```

For an explicitly chosen resume, pass its recorded `Created` result:

```powershell
$Resumed = & ./.github/skills/create-issue-branch/scripts/New-IssueBranch.ps1 -Issue 60 -Type feature -Action Resume -CreationEvidence $Created -Confirm:$false
```

## Outputs

- `Resolved`: proposal for `Create`; `Preview`: no branch change.
- `ExistingBranchFound`: select a branch from `Branches` for `Resume`. Ask
  if ambiguous; report a blocker if creation evidence is missing.
- `BaseSelectionRequired`: ask the user to choose from `Candidates` and
  rerun with `Base`.
- `Created` or `Resumed`: verified `Context`, `Issue`, `Source`, `Base`, `BaseSha`,
	and `Routing` evidence for [implementation](../implement-issue/SKILL.md).
- Error: report the blocker. Resolve again if the release tip moved. Do not
  stash, reset, rename, or overwrite existing work automatically.

Use `Get-Help` on the script for validation rules and the full contract.