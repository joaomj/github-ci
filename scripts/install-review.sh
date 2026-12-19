#!/usr/bin/env bash
# Install the AI review caller workflow in repositories.
#
# Usage: scripts/install-review.sh [--ci-ref REF] [--update] [--on-demand] owner/repo...
#
# Writes .github/workflows/ai-review.yml on a branch and opens a pull request.
# By default every pull request is reviewed. With --on-demand, a pull request is
# reviewed only when someone with write access comments `/review` on it.
# --ci-ref is a tag in this repository: the workflow the caller runs and the
# review prompt it uses. The default `v1` is the floating major tag, so a
# release reaches every caller without re-pinning.
#
# This script never writes repository secrets. Credentials are yours to add.

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$here/lib.sh"

ci_ref=v1
update=0
template=ai-review.yml
repos=()

usage() {
  sed -n '2,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --ci-ref) ci_ref=${2:?--ci-ref needs a value}; shift 2 ;;
    --update) update=1; shift ;;
    --on-demand) template=ai-review-on-demand.yml; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown option: $1" ;;
    *) repos+=("$1"); shift ;;
  esac
done

[ ${#repos[@]} -gt 0 ] || { usage >&2; die "name at least one repository as owner/name"; }
command -v gh >/dev/null || die "gh is not installed"
command -v git >/dev/null || die "git is not installed"
command -v jq >/dev/null || die "jq is not installed"

# The ref must exist, so a typo fails here instead of in nine workflows.
resolve_commit joaomj/github-ci "$ci_ref" >/dev/null

printf '== github-ci %s\n' "$ci_ref"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
body=$work/body.md
if [ "$template" = ai-review.yml ]; then
  cat > "$body" <<'MD'
Adds a pre-merge AI review for pull requests into the default branch.

The workflow calls the shared review in `joaomj/github-ci`. It reviews the pull
request with the review guidelines in `joaomj/github-ci`, posts
the report as a review comment, and fails when the report contains a P0 or P1
finding.

The job runs only for pull requests whose head branch is in this repository, so
a fork pull request is skipped. It needs the `LLM_API_KEY` repository secret;
without it the job fails before reviewing. Until a branch rule requires the
`ai-review / review` check, the review reports without blocking a merge.
MD
else
  cat > "$body" <<'MD'
Reviews a pull request with AI when someone with write access comments
`/review` on it. Pull requests are not reviewed otherwise.

The workflow calls the shared review in `joaomj/github-ci`. It posts the report
as a review comment. The run is not a check on the pull request, so it does not
block a merge; do not require the `ai-review / review` check with this caller.

Pull requests from forks are not reviewed. It needs the `LLM_API_KEY`
repository secret.
MD
fi

for repo in "${repos[@]}"; do
  printf '\n== %s\n' "$repo"
  base=$(default_branch "$repo")
  if [ "$update" -eq 0 ] && gh api "repos/$repo/branches/ai-review" >/dev/null 2>&1; then
    printf 'skip: branch ai-review already exists; pass --update to rewrite it\n'
    continue
  fi
  caller=$work/caller-${repo##*/}.yml
  sed -e "s|@@BASE_BRANCH@@|$base|g" \
    -e "s|@@CI_REF_AT@@|@$ci_ref|g" \
    -e "s|@@CI_REF@@|$ci_ref|g" \
    "$here/../caller/$template" > "$caller"
  printf '%s\n' "$(open_pr "$repo" ai-review "Add the AI review workflow" "$body" \
    "Add the AI review workflow" \
    "$caller:.github/workflows/ai-review.yml")"
done
