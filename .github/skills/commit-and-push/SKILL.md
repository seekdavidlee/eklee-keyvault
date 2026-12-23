---
name: commit-and-push
description: "Preview and commit approved KeyVault issue or release changes, then separately authorize an ordinary branch push."
---

## Inputs and outputs

Run [Invoke-CommitAndPush.ps1](scripts/Invoke-CommitAndPush.ps1) from the
repository root. Use the reviewed, repository-relative paths for `TaskFiles`
and supply `IssueNumber` if it is known and not already in the branch name.

| Action | Inputs | Successful output |
| --- | --- | --- |
| `Preview` | `ExpectedBranch`, `TaskFiles`, `Message`, optional `IssueNumber` | `Preview`: repository, branch, selected paths, complete message, and fingerprint |
| `Commit` | Same inputs, plus `ApprovedFingerprint` and `CommitAuthorized` | `Committed`: receipt with the commit SHA and push destination |
| `Push` | `ExpectedBranch`, `CommitReceipt`, `PushAuthorized` | `Published`: repository, branch, and verified commit SHA |

## Example

Show the preview to the user for commit approval:

```powershell
$Script = './.github/skills/commit-and-push/scripts/Invoke-CommitAndPush.ps1'
$Task = @{
    ExpectedBranch = 'fix/80-issue-aware-publication'
    TaskFiles = @('.github/skills/commit-and-push/SKILL.md')
    Message = 'fix: validate issue references before publication'
}
$Preview = & $Script @Task -Action Preview
$Preview | Format-List Repository, Branch, Message
$Preview.TaskFiles
```

Only after explicit approval of that preview:

```powershell
$Commit = & $Script @Task -Action Commit `
    -ApprovedFingerprint $Preview.Fingerprint -CommitAuthorized -Confirm:$false
$Commit | Format-List Repository, Branch, Commit, PushUrl
```

Show the commit SHA and destination to the user. Only after separate push
approval:

```powershell
& $Script -Action Push -ExpectedBranch $Commit.Branch `
    -CommitReceipt $Commit -PushAuthorized -Confirm:$false
```
