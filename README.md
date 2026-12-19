# github-ci

Shared GitHub automation for my repositories:

- an AI code review of pull requests, either on every pull request opened
  against the default branch or on demand when someone comments `/review`;
- an AI review of everything a release will ship, before the release exists;
- a baseline branch policy applied to each repository.

A repository holds one small caller file naming a workflow here, pinned to a
release tag. The logic lives in this repository, so a change ships once, as a
tag, and every caller can move to it with one command.

## Layout

| Path | What it is |
|---|---|
| `.github/workflows/ai-review.yml` | Reusable review workflow called by every repository |
| `.github/workflows/release-review.yml` | Reusable pre-release review, dispatched by a repository's release script |
| `review/prelude.md` | CI-only constraints prepended to the guidelines |
| `review/guidelines.md` | What the review checks, how it ranks findings, and the report format |
| `review/rereview.md` | Scope for a review after a block: earlier findings and new commits only |
| `review/verdict.md` | The `REVIEW-VERDICT` protocol appended to the guidelines |
| `caller/ai-review.yml` | Caller template that reviews every pull request |
| `caller/ai-review-on-demand.yml` | Caller template that reviews a pull request on a `/review` comment |
| `templates/` | Pull request and issue templates installed per repository |
| `scripts/lib.sh` | Shared helpers: ref resolution, pull-request helper |
| `scripts/install-review.sh` | Writes the caller file into repositories |
| `scripts/apply-baseline.sh` | Repository settings, CodeQL, templates, ruleset |
| `scripts/release.sh` | Cuts a release tag |
| `scripts/test-review-steps.sh` | Tests the review workflow's shell steps offline |

## How a review runs

1. A pull request opens against the default branch, or someone with write
   access comments `/review` on a pull request, and the caller workflow starts
   the reusable workflow at the tag the caller pins. For a comment, the job
   looks up the pull request's branch and head commit.
2. The job installs [Pi](https://pi.dev) and Node on a fresh `ubuntu-latest`
   runner, then fetches this repository at `ci-ref`.
3. It assembles one prompt: a scope header, `review/prelude.md`,
   `review/guidelines.md`, then `review/verdict.md`. A re-review after a block
   adds `review/rereview.md` and the earlier review before the verdict text.
4. Pi reviews the checkout with two tools, `read` and `bash`, and writes the
   report to stdout.
5. The report is posted as a pull-request review comment by the job's own token.
6. The final `REVIEW-VERDICT` line decides the job status. A `BLOCK` verdict
   fails the job; a missing verdict fails it too, because an inconclusive review
   must not read as approval.

A pull request passes review once. A push after a `PASS` still runs the job,
so a required check reports, but the job finds the passing `## AI review`
comment and ends green without calling the model. Code pushed after a `PASS`
is not reviewed.

After a `BLOCK` or a review without a verdict, every push is reviewed again,
so a block cannot be cleared by pushing past it. Re-reviews converge instead of
looping between an agent author and the reviewer:

- **Only what changed.** Each review comment records the commit it reviewed.
  A re-review checks whether the earlier P0 and P1 findings are fixed and
  reviews only the commits added since. It cannot raise a new finding in code
  the earlier round already saw. After a force push that drops the reviewed
  commit, the next round is a full review.
- **Bug classes.** A finding that is a pattern lists every instance, so one
  fix round covers them all.
- **A cap of 3 rounds.** After 3 AI reviews without a pass, the job fails
  without calling the model. A person decides: fix it, close it, or merge with
  the admin bypass. `MAX_ROUNDS` in the workflow sets the cap.

### On-demand reviews

A repository installed with `--on-demand` is reviewed only when the owner, a
member, or a collaborator comments a line starting with `/review` on a pull
request. Comments from anyone else are ignored, so a stranger cannot spend
model calls on a public repository. The same rules apply as for automatic
reviews: a pull request that already passed is not reviewed again, a
re-review after a block covers only the new commits, and the round cap holds.

A comment-triggered run is not a check on the pull request, so it cannot block
a merge. Do not require the `ai-review / review` check in a repository that
uses the on-demand caller: the check would never report, and every merge would
stay blocked. Follow a run with
`gh run list --repo joaomj/<repo> --workflow "AI review" --event issue_comment`.

Nothing is hosted. Each review is one job in the repository being reviewed, so
there is no server, no queue, and no long-lived agent process.

### Inputs

| Input | Default | Meaning |
|---|---|---|
| `ci-ref` | required | Tag in this repository supplying the workflow and the review prompt |
| `config-ref` | `''` | Ignored; accepted so callers installed with it keep working |
| `model` | `openrouter/google/gemini-helium` | Reviewer model |
| `thinking` | `high` | Thinking level, clamped to what the model supports |

### Credentials

The job reads exactly one secret, `LLM_API_KEY`, and passes it to Pi with
`--api-key`. The name is provider-neutral: swap `model` to a different provider
and the same secret name still works.

The write-scoped `GITHUB_TOKEN` reaches only the step that posts the comment.
The review step, where the agent runs commands, has no token in its environment.

## Release review

A pull request review sees one change. A release ships every change since the
previous release together, including code pushed after a pull request passed,
merges through the admin bypass, and changes that only break in combination.
`release-review.yml` reviews that whole range before the release exists:

1. The repository's release script dispatches its caller with the commit to
   release, and waits for the run.
2. The job reviews `git diff <previous vX.Y.Z tag>..<commit>` with the same
   prelude, guidelines, verdict text, and model as a pull request review.
3. The report goes to the run's job summary. A `BLOCK` or a missing verdict
   fails the run, and the release script stops before it commits, tags, or
   publishes anything.

A blocked release is fixed with new commits and a new release attempt, so the
pull-request round cap does not apply. Pass `base` to review from a tag other
than the newest one reachable from the commit.

The gate runs before the tag because a tag can already be the release: a
package installed from a Git tag is out once the tag is pushed. It runs in
Actions rather than locally so it uses the repository's `LLM_API_KEY`, and the
release script keeps signing the commit and tag with your key.

The caller, in the repository being released:

```yaml
name: Release review

on:
  workflow_dispatch:
    inputs:
      head:
        description: Commit to release
        type: string
        required: true

permissions:
  contents: read

jobs:
  release-review:
    uses: joaomj/github-ci/.github/workflows/release-review.yml@v1
    with:
      ci-ref: v1
      head: ${{ inputs.head }}
    secrets:
      LLM_API_KEY: ${{ secrets.LLM_API_KEY }}
```

`joaomj/pi-agent-config` uses it from `scripts/release.sh`.

## Install a review in a repository

```bash
# 1. install the caller on a branch and open a pull request
#    (add --on-demand to review only on a /review comment)
scripts/install-review.sh joaomj/example-repo

# 2. give the job its credential
gh secret set LLM_API_KEY --repo joaomj/example-repo

# 3. after the caller merges, require the check (see Baseline policy);
#    skip this for an on-demand caller
```

`install-review.sh` validates the tag before touching anything, so a typo
fails once, not in nine workflows. It never writes repository secrets — that
stays an explicit step. Re-running it with `--update` rewrites the branch it
created earlier.

Verify the check name on a real pull request before requiring it: a required
check that never reports blocks every merge. The context is
`ai-review / review`, and the first run on any repository confirms it.

## Releases and pinning

Callers pin `v1`, a floating major tag. A release produces two tags:

| Tag | Behavior |
|---|---|
| `v1.1.0` | Permanent. Protected by the `release` ruleset, signed, never moves |
| `v1` | Moves to the newest release. What every caller pins |

```bash
scripts/release.sh v1.1.0
```

That one command tags the commit, pushes it, runs the canary against the exact
tag, and only then moves `v1`. Nothing to re-pin, no pull requests in nine
repositories, nothing to merge.

The protection pattern is `refs/tags/v*.*.*`, so version tags are immutable
while the major tag stays movable on purpose. A version tag is evidence; the
major tag is a pointer.

### How a release reaches the repositories

Nothing is pushed into the repositories. Each one holds a caller naming
`@v1`, and GitHub resolves that name when a run starts:

1. A pull request opens, and GitHub resolves `v1` to its current commit and runs
   that workflow version.
2. The job fetches `github-ci` at `ci-ref` (`v1`) for the review prompt.

Updates are therefore lazy and per-event: a release takes effect on each
repository's next pull request, a run already in flight keeps the code it
started with, and nothing retroactively re-runs. A repository with no pull
request activity keeps running older code until its next one.

Rolling back is the same motion: move `v1` back to the previous release tag.

```bash
git tag --force --sign --annotate v1 --message "v1: back to v1.0.0" v1.0.0
git push --force origin refs/tags/v1
```

### The canary

`scripts/release.sh` refuses to move `v1` unless a real review succeeds against
the exact tag being released: `.github/workflows/canary.yml` installs Pi,
assembles the same prompt, calls the same `scripts/review.sh`, and requires a
`REVIEW-VERDICT` line.

It catches a broken Pi install, a bad model id, a broken prompt chain, and a
missing verdict. It does not catch a broken caller workflow file, because only a
real pull request exercises that path. If the canary fails, the version tag
stays (it is immutable) and `v1` stays where it was: fix forward with the next
patch release.

The canary needs `LLM_API_KEY` on this repository, like any repository that runs
a review.

### Trust boundary

A floating tag means whoever can push here can run code in every repository that
holds `LLM_API_KEY`. That is why this repository carries the same baseline
policy as the others: no deletion, no force push, signed commits, and merges
through a pull request. Admin bypass still applies, as everywhere.

## Baseline policy

`scripts/apply-baseline.sh` applies, per repository:

| Item | Mechanism |
|---|---|
| Deletion and force-push protection | ruleset rules |
| Required signed commits | ruleset rule |
| Required pull request, thread resolution | ruleset rule |
| CodeQL gate at high-risk severity | ruleset rule, added once CodeQL reports |
| Required AI review | ruleset rule with `--require-review` |
| Admin escape hatch | ruleset bypass, mode `always` |
| Secret scanning and push protection | repository settings |
| Pull requests closed to non-collaborators | repository setting |
| Default merge commit message | repository settings |
| Pull request and issue templates | files from `templates/` |

This repository carries the same baseline, without the required AI review:
nothing reviews `github-ci`'s own pull requests yet, so requiring the check there
would block every merge.

```bash
scripts/apply-baseline.sh --dry-run joaomj/example-repo
scripts/apply-baseline.sh --require-review joaomj/example-repo
```

Two limits are worth knowing:

- The CodeQL rule needs scan results, so the first run configures scanning and
  adds the rule only where an analysis exists. Re-run later to add it.
- Bypass mode `always` means a repository admin skips every rule, including
  required reviews. On a single-admin account the policy constrains future
  collaborators, not its owner.

## Operations

| Task | Command |
|---|---|
| Change the reviewer model or thinking level | edit `.github/workflows/ai-review.yml`, run `scripts/release.sh vX.Y.Z` |
| Change the review guidelines | edit `review/guidelines.md`, run `scripts/release.sh vX.Y.Z` |
| Change the re-review round cap | edit `MAX_ROUNDS` in `.github/workflows/ai-review.yml`, run `scripts/release.sh vX.Y.Z` |
| Run the canary by hand | `gh workflow run canary.yml --ref v1` |
| Run a release review by hand | `gh workflow run release-review.yml --repo joaomj/<repo> -f head=<sha>` |
| Move `v1` back to an older release | the rollback commands above |
| Pause reviews in one repository | `gh workflow disable "AI review" --repo joaomj/<repo>` |
| Resume reviews | `gh workflow enable "AI review" --repo joaomj/<repo>` |
| Rotate the key | `gh secret set LLM_API_KEY --repo joaomj/<repo>` |
| Check a run | `gh run list --repo joaomj/<repo> --workflow "AI review" --limit 5` |

## Troubleshooting

**The check never appears.** The caller must exist on the pull request head or
the base branch, and the repository must have pull requests enabled. Check
`gh run list --repo joaomj/<repo> --event pull_request`.

**The job fails with "LLM_API_KEY is empty".** The secret is missing on that
repository. This failure is deliberate: a review that cannot authenticate must
not report success.

**The job fails with "Cannot fetch ...".** The pinned tag does not exist on the
remote. Check `git ls-remote https://github.com/joaomj/github-ci refs/tags/v1`.

**The canary failed during a release.** The version tag exists and `v1` did not
move, so no repository changed. Read `gh run view <id> --log-failed`, fix, then
release the next patch version.

**Every repository broke at once.** `v1` moved to a bad release. Roll it back to
the previous version tag; the next pull request in each repository uses it.

**The job fails with "The review did not end with a REVIEW-VERDICT line".**
The model omitted the protocol line, and `scripts/review.sh` could not derive
one: the report had no `[P0]`–`[P3]` tag and no "No actionable P0–P3 findings
identified." sentence. A missing line is derived when it can be: a `[P0]` or
`[P1]` tag blocks, and the clean sentence or only `[P2]` and `[P3]` tags pass;
the comment says when a verdict was derived. Re-run the job; if it repeats,
tighten `review/verdict.md` rather than letting an inconclusive report pass. The posted
inconclusive review counts as one of the 3 rounds.

**The job fails with "3 AI reviews without a pass".** The pull request hit the
round cap, and the job stops calling the model. Read the last review and decide:
fix the findings and merge with `gh pr merge --admin`, close the pull request,
or open a fresh one if the approach changed.

**A merge is blocked with "base branch policy prohibits the merge".** A required
check is pending or failing. `gh pr checks` shows which. A repository admin can
merge anyway with `gh pr merge --admin`.

**A release stops with "the release review blocked".** Open the run the
message names; the job summary holds the report. Fix the findings through a
pull request, then release again. A repository admin who accepts the findings
can release without the gate; see that repository's release script.

**Fork pull requests never run.** The job skips them: GitHub does not give fork
pull requests the secret, and running without it would fail the required check
for an outside contributor.

## Limits

- Private repositories are out of scope: a free plan cannot require a status
  check there, so a review would report without blocking.
- Each review costs a model call of unknown size until measured, and consumes
  Actions minutes on private repositories (public repositories are free).
- The reviewer sees the diff and the repository at the pull request head, not
  the runtime behavior of the change.
- A re-review sees only the commits added since the blocked review, so a defect
  the first round missed in older code stays missed.
- This repository is scanned with CodeQL default setup for the `actions`
  language. Its own ruleset gains the CodeQL gate once a first analysis exists.

## Development

```bash
bash -n scripts/*.sh
actionlint
scripts/test-review-steps.sh
scripts/apply-baseline.sh --dry-run joaomj/<repo>
```

`scripts/test-review-steps.sh` runs the review workflow's history, prompt, and
post steps against a scratch repository and a stubbed `gh`, covering the skip
after a pass, the re-review scope, the force-push fallback, and the round cap.
It needs `git`, `jq`, and `yq`, and makes no network or model calls.
