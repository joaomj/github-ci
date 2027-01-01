# github-ci

Shared GitHub automation for my repositories:

- one AI review policy for every repository: review a pull request once
  when it opens against the default branch, and delta-review new commits
  when someone with write access comments `/review`;
- a baseline branch policy applied to each repository.

A repository holds one small caller file naming a workflow here, pinned to a
release tag. The logic lives in this repository, so a change ships once, as a
tag, and every caller can move to it with one command.

## Layout

| Path | What it is |
|---|---|
| `.github/workflows/ai-review.yml` | Reusable review workflow called by every repository |
| `.github/workflows/release-review.yml` | Reusable pre-release review; not part of the review policy (see Release review) |
| `review/prelude.md` | CI-only constraints prepended to every stage prompt |
| `review/shared.md` | Scope, priorities, proof bar, and the candidate finding format every stage shares |
| `review/lens-*.md` | One finder lens each: intent/behavior, security, tests, impact |
| `review/synthesize.md` | The refuter: kills or confirms each candidate, drafts the report |
| `review/critic.md` | The cross-model critic: adjudicates proposed P0/P1 findings only |
| `review/finalize.md` | Merges critic adjudication, count-first summary, verdict line |
| `review/rereview.md` | Scope for a review after a block: fix registry and new commits only |
| `review/verdict.md` | The `REVIEW-VERDICT` protocol, in the finalizer prompt only |
| `caller/ai-review.yml` | Caller template: automatic review on open, `/review` delta re-review by comment |
| `templates/` | Pull request and issue templates installed per repository |
| `scripts/lib.sh` | Shared helpers: ref resolution, pull-request helper |
| `scripts/install-review.sh` | Writes the caller file into repositories |
| `scripts/apply-baseline.sh` | Repository settings, templates, ruleset (no CodeQL) |
| `scripts/assemble-prompts.sh` | Builds the stage prompt files and picks the lenses for one diff |
| `scripts/review.sh` | Runs the council stages and writes the final report |
| `scripts/release.sh` | Cuts a release tag |
| `scripts/test-review-steps.sh` | Tests the review workflow's shell steps offline |

## How a review runs

1. A pull request opens against the default branch, or someone with write
   access comments `/review` on a pull request, and the caller workflow starts
   the reusable workflow at the tag the caller pins. For a comment, the job
   looks up the pull request's branch and head commit.
2. The job installs [Pi](https://pi.dev) and Node on a fresh `ubuntu-latest`
   runner, then fetches this repository at `ci-ref`.
3. `scripts/assemble-prompts.sh` builds one prompt file per stage from a
   scope header, the pull request's stated intent, `review/prelude.md`, and
   the stage's own file under `review/`; it also picks the lenses for the
   diff (intent always; impact and tests on substantive diffs; security when
   a trust boundary is touched). A re-review adds `review/rereview.md` and
   the earlier review to the impact lens and the synthesizer.
4. `scripts/review.sh` runs the council (see Reviewer architecture) with
   two tools, `read` and `bash`, and writes the final report to stdout.
5. The report is posted as a pull-request review comment by the job's own token.
6. The final `REVIEW-VERDICT` line decides the job status. A `BLOCK` verdict
   fails the job; a missing verdict fails it too, because an inconclusive review
   must not read as approval.

A pull request passes review once. A push after a `PASS` still runs the job,
so a required check reports, but the job finds the passing `## AI review`
comment and ends green without calling the model. Code pushed after a `PASS`
is not reviewed unless someone with write access comments `/review`, which
bypasses the shortcut and delta-reviews only the commits added since the
last reviewed commit (with no new commits it still skips).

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

### Manual re-review with `/review`

Commenting `/review` (owner, member, or collaborator only, so a stranger
cannot spend model calls on a public repository) delta-reviews just the
commits added since the last reviewed commit, including after a pass. The
automatic opened/synchronize runs still report the `ai-review / review`
check that gates merges; follow a comment run with
`gh run list --repo joaomj/<repo> --workflow "AI review" --event issue_comment`.

Nothing is hosted. Each review is one job in the repository being reviewed, so
there is no server, no queue, and no long-lived agent process.

### Inputs

| Input | Default | Meaning |
|---|---|---|
| `ci-ref` | required | Tag in this repository supplying the workflow and the review prompt |
| `config-ref` | `''` | Ignored; accepted so callers installed with it keep working |
| `model` / `thinking` | `''` | Ignored; kept so callers installed before the council keep working |
| `lens-model` / `lens-thinking` | `opencode-go/muse-ember-1.1` / `medium` | Lens finders and the finalizer |
| `synth-model` / `synth-thinking` | `opencode-go/muse-ember-1.1` / `max` | Refuting synthesizer |
| `critic-model` / `critic-thinking` | `opencode-go/kimi-k3.2-flash` / `max` | Cross-model critic (blocking candidates only) |

### Credentials

The job reads exactly one secret, `LLM_API_KEY`, and passes it to Pi with
`--api-key`. The name is provider-neutral: swap a stage model to a different
provider and the same secret name still works.

The write-scoped `GITHUB_TOKEN` reaches only the step that posts the comment.
The review step, where the agent runs commands, has no token in its environment.

## Release review

There is no release review gate. A whole-range review at release time
re-reviews code that pull-request reviews already saw, has no round cap, and
loops: fix a finding, release again, find another. The policy puts review at
pull-request time instead, where re-reviews converge on the delta.

`release-review.yml` stays in this repository as a reusable workflow for a
manual `workflow_dispatch` when a whole-range look is wanted, but no
repository's release script dispatches it and nothing blocks a release on it.
Releases run tests and package checks only.

## Install a review in a repository

```bash
# 1. install the caller on a branch and open a pull request
scripts/install-review.sh joaomj/example-repo

# 2. give the job its credential
gh secret set LLM_API_KEY --repo joaomj/example-repo

# 3. after the caller merges, require the check (see Baseline policy)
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

- Bypass mode `always` means a repository admin skips every rule, including
  required reviews. On a single-admin account the policy constrains future
  collaborators, not its owner.

## CI across repositories

One policy everywhere, verified 2026-12-26. Triggers are only pull-request
opened/synchronized and push to the default branch, plus release-time checks
where a repository has them. There are no scheduled/nightly runs. CodeQL is
off in every repository below (`not-configured`, or never enabled); lint,
tests, review, and Dependabot carry the weight.

| Repository | Vis. | CI (`ci` workflow) | AI review | Dependabot |
|---|---|---|---|---|
| `pi-agent-config` | public | oxlint, strict `tsc`, extension paths, ShellCheck, permission-policy checks, eval seeds | required | actions, npm (grouped weekly) |
| `finrod` | public | ShellCheck (deploy), pytest via uv (Python-only since the 2026-12 migration; Ruff not gated — 75 style findings) | required | uv, actions (grouped weekly) |
| `imladris` | public | Ruff, ShellCheck (deploy), pytest | required | uv, actions (grouped weekly) |
| `github-ci` | public | review-steps tests, workflow/shell lint; canary at release | none on its own PRs (no caller installed here) | actions (grouped weekly) |
| `local-llm` | public | ShellCheck | required | pre-existing |
| `computer-cleanup-services` | public | ShellCheck, pytest | required | pre-existing |
| `video-to-text` | public | pre-existing: Ruff, pytest subset, macOS Swift build | required | pre-existing |
| `brazil-crime` | private | none (no locally-verified step) | reports only¹ | actions |
| `linkedin` | private | ShellCheck | reports only¹ | actions |
| `minipc` | private | ShellCheck | reports only¹ | actions |
| `dotfiles` | private | ShellCheck | reports only¹ | actions |
| `home-network` | private | none (Ruff debt: 24 findings under the default rule set, 170 with E501 line length; not gated) | reports only¹ | uv, actions |
| `contador` | private | Ruff, pytest | reports only¹ | uv, actions |
| `my-tv` | private | none | reports only¹ | actions |
| `camera` | private | ShellCheck, pytest (CI installs ffmpeg) | reports only¹ | uv, actions |

¹ Private repositories on the free plan cannot require status checks or use
branch rulesets (GitHub Pro required), so the review runs and reports but
cannot block a merge there. Public repositories have it required via the
`default-branch` ruleset.

Skipped repositories:

- `joaomj` — GitHub profile repository. No pull requests, no CI, no reviews,
  by decision. (A legacy review caller from before this policy still sits in
  the repo; it is not maintained.)
- `vps-infra`, `genera-dna` — inactive: last pushed 2026-10-15 and 2026-10-11,
  outside the 60-day activity window at the 2026-12-26 rollout. Apply the
  rollout when they become active again.
- Forks and long-inactive repositories (e.g. `rossman_sales_prediction`,
  last pushed 2022) are out of scope.

The reviewer models default to Muse Ember for lenses (`medium`), the
synthesizer (`max`), and the finalizer, plus Kimi K3.2 Flash (`max`) for the
cross-model critic, run by Pi 1.12.0; every repository's `LLM_API_KEY`
secret holds the opencode-go key for that provider.

### Reviewer architecture

Four stages per review, run by `scripts/review.sh`:

1. **Lens finders** (Ember, `medium`, parallel): intent/behavior, security,
   tests, and impact lens agents propose candidate findings only — no
   verdicts. Each gets the diff scope, the pull request's stated intent,
   and its own lens file. `assemble-prompts.sh` picks the lenses per diff:
   intent always, impact/tests on substantive diffs, security only when a
   trust boundary is touched, intent alone on docs-only diffs.
2. **Synthesizer** (Ember, `max`): re-opens cited code, tries to refute
   every candidate, dedupes by root cause and fingerprint, drops style and
   pre-existing candidates, and drafts the report. No verdict yet. A failed
   lens is noted in its prompt and the review continues, unless no lens
   succeeded — then the review fails inconclusive rather than passing on
   no finder evidence.
3. **Cross-model critic** (Kimi, `max`): runs only when the draft proposes
   a P0/P1. With minimal context it confirms or demotes each blocking
   finding; a demotion needs cited evidence. If the critic call fails, the
   draft stands and the coverage note says the check was unavailable.
4. **Finalizer** (Ember, `medium`): applies critic demotions, opens with a
   blocking/non-blocking count, keeps the coverage note, and alone emits
   `REVIEW-VERDICT`.

Chosen on the Go plan's shared allowance: Ember's token prices and its $60
monthly Go limit make a token cost roughly 15x less allowance than Kimi's,
so parallel Ember lenses plus a synthesizer cost a fraction of one Kimi
review at `max`, while parallel lenses cut wall-clock. Kimi at `max` is
reserved for the critic, where calls are rare (blocking candidates only)
and bounded to adjudication. DeepSeek V4.1 Flash was rejected for these
roles: it thinks ~2.5x more tokens per task than Ember, erasing its larger
$100 Go allowance. Findings carry stable `id:` fingerprints across rounds;
a re-review verifies earlier P0/P1 fixes in a registry table before
looking at new commits.

## Operations

| Task | Command |
|---|---|
| Change a reviewer model or thinking level | edit the stage inputs in `.github/workflows/ai-review.yml`, run `scripts/release.sh vX.Y.Z` |
| Change the review guidelines | edit the relevant file under `review/`, run `scripts/release.sh vX.Y.Z` |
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
- Each review is several model calls (lenses, synthesizer, maybe the
  cross-model critic, finalizer), still a small share of the Go allowance,
  and consumes Actions minutes on private repositories (public repositories
  are free).
- Muse Ember prompts are retained by Meta for 30 days and the model is
  limited to permitted regions; Kimi calls retain nothing. The critic sees
  only blocking candidates, but lens prompts carry the diff and intent.
- The reviewer sees the diff and the repository at the pull request head, not
  the runtime behavior of the change.
- A re-review sees only the commits added since the blocked review, so a defect
  the first round missed in older code stays missed.
- CodeQL is not configured, matching the policy in `apply-baseline.sh`:
  lint, tests, and Dependabot carry the weight on these repositories.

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
