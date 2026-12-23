---
name: commit-and-push
description: "Preview and commit approved KeyVault issue or release changes, then separately authorize an ordinary branch push."
---

## Inputs and outputs

Run [Invoke-CommitAndPush.ps1](scripts/Invoke-CommitAndPush.ps1) from the
repository root. `TaskFiles` takes reviewed, repository-relative file paths.
Supply `IssueNumber` for issue work if it cannot be inferred from the branch.

| Action | Inputs | Successful output |
| --- | --- | --- |
| `Preview` | `ExpectedBranch`, `TaskFiles`, `Message`, optional `IssueNumber` | `Preview`: selected files, complete message, and fingerprint |
| `Commit` | Preview inputs, `ApprovedFingerprint`, and `CommitAuthorized` | `Committed`: receipt with the commit SHA and push destination |
| `Push` | `ExpectedBranch`, `CommitReceipt`, and `PushAuthorized` | `Published`: repository, branch, and verified commit SHA |

## Example

Show the preview to the user:

```powershell
$Script = './.github/skills/commit-and-push/scripts/Invoke-CommitAndPush.ps1'
$Task = @{
    ExpectedBranch = 'fix/80-issue-aware-publication'
    TaskFiles = @('.github/skills/commit-and-push/SKILL.md')
    Message = 'fix: validate issue references before publication'
}
$Preview = & $Script @Task -Action Preview
```

After explicit approval of that preview:

```powershell
$Commit = & $Script @Task -Action Commit `
    -ApprovedFingerprint $Preview.Fingerprint -CommitAuthorized -Confirm:$false
```

Show the commit SHA and push destination. After separate push approval:

```powershell
& $Script -Action Push -ExpectedBranch $Commit.Branch `
    -CommitReceipt $Commit -PushAuthorized -Confirm:$false
```
