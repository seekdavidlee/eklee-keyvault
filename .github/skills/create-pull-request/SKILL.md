---
name: create-pull-request
description: "Create a release-aware GitHub PR. Use when creating pull requests or resolving their base: feature branches target the active release; release branches target main."
---

Create, preview, or reuse a PR with
[Invoke-PullRequest.ps1](scripts/Invoke-PullRequest.ps1).

## Inputs

* `Action`: `Resolve` (default), `Preview`, or `Create`.
* `Base`: optional explicit remote branch.
* `RepoRoot`: optional checkout path.
* `Title`, `BodyFile`: proposed title and Markdown body for Preview/Create.
  Include changes, actual validation, and limitations; omit secrets and local
  tracking artifacts. Use the script's returned `Body` for approval.
* `ReviewedFingerprint`: fingerprint from passing
  [functional review](../functional-implementation-code-review/SKILL.md) and
  [security review](../security-implementation-code-review/SKILL.md) plus
  [performance review](../performance-implementation-code-review/SKILL.md) of the
  same complete snapshot. Security and performance reviews may only be skipped
  for verified documentation-only changes, each with a `SkippedDocumentationOnly`
  disposition, file inventory, and rationale; functional review still applies.
  Mixed or uncertain changes require both reviews. The script verifies content
  identity, not review verdicts; the calling workflow must verify all three
  review dispositions before Preview/Create.
* `TaskFiles`: same optional working-file selection used for local review.
* `IssueNumber`: verified issue number from the issue handoff, if applicable.
* `CompletedIssues`: verified issue numbers delivered by a release PR into
  `main`. Verify completion from the reviewed release changes, not just issue
  mentions. Leave open any related issues the release does not complete.

## Examples

```powershell
$Runner = './.github/skills/create-pull-request/scripts/Invoke-PullRequest.ps1'
$Route = & $Runner -Action Resolve
```

Confirm routing before review. Use [commit-and-push](../commit-and-push/SKILL.md)
with the resolved base and review fingerprint to publish the reviewed content
with separate approvals. The preview places generated issue links before the
draft body so they remain active even if the body contains code examples.
For a release PR:

```powershell
$Arguments = @{
    Base = $Route.Routing.Base
    Title = $ProposedTitle
    BodyFile = $DraftBodyFile
    ReviewedFingerprint = $PassingReviewFingerprint
    CompletedIssues = @(78, 79)
}
$Preview = & $Runner @Arguments -Action Preview
```

For issue work targeting a release branch, pass `IssueNumber` instead of
`CompletedIssues`. Run `& $Runner @Arguments -Action Create -Confirm:$false`
only after approval of the previewed title and final body.

## Outputs

* `Resolved`: repository context and routing.
* `BaseSelectionRequired` or `PullRequestSelectionRequired`: get a user decision.
* `Preview`: verified branch pair, title, and final body, with `Refs` links for
  issue PRs into `release/*` or `Closes` links for completed release issues.
* `Created` or `Reused`: also returns `PullRequest` and published `Head` for the
  separate [remote review](../request-github-code-review/SKILL.md) handoff.