#!/usr/bin/env bash
# Apply the baseline repository policy to repositories.
#
# Usage: scripts/apply-baseline.sh [--dry-run] [--skip-ruleset] [--require-review] owner/repo...
#
# --require-review adds the "ai-review / review" status check to the ruleset, so
# a failing review blocks a merge.
#
# Per repository:
#   1. Settings: pull requests on, outside pull requests closed to
#      non-collaborators, default merge commit message, secret scanning and
#      push protection.
#   2. Pull request and issue templates.
#   3. A "default-branch" ruleset: no deletion, no force push, signed commits
#      and required pull request.
#
# CodeQL is deliberately not configured: lint, tests and Dependabot carry the
# weight on these repositories, and CodeQL's per-run cost buys little.
# Secret scanning is the security feature the free plan offers here.

set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$here/lib.sh"

dry_run=0
skip_ruleset=0
require_review=0
repos=()

usage() {
  sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=1; shift ;;
    --skip-ruleset) skip_ruleset=1; shift ;;
    --require-review) require_review=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) die "unknown option: $1" ;;
    *) repos+=("$1"); shift ;;
  esac
done

[ ${#repos[@]} -gt 0 ] || { usage >&2; die "name at least one repository as owner/name"; }
command -v gh >/dev/null || die "gh is not installed"
command -v jq >/dev/null || die "jq is not installed"

# Squash settings are rejected while squash merging is disabled, so they are
# added per repository. Secret scanning is the only security feature the free
# plan lets a public repository turn on from the API; non-provider patterns and
# validity checks are ignored there.
settings=$(jq -n '{
  has_pull_requests: true,
  pull_request_creation_policy: "collaborators_only",
  merge_commit_title: "PR_TITLE",
  merge_commit_message: "PR_BODY",
  security_and_analysis: {
    secret_scanning: { status: "enabled" },
    secret_scanning_push_protection: { status: "enabled" }
  }
}')
squash=$(jq -n '{ squash_merge_commit_title: "PR_TITLE", squash_merge_commit_message: "PR_BODY" }')

base_ruleset=$(jq -n '{
  name: "default-branch",
  target: "branch",
  enforcement: "active",
  conditions: { ref_name: { include: ["~DEFAULT_BRANCH"], exclude: [] } },
  bypass_actors: [
    { actor_id: 5, actor_type: "RepositoryRole", bypass_mode: "always" }
  ],
  rules: [
    { type: "deletion" },
    { type: "non_fast_forward" },
    { type: "required_signatures" },
    {
      type: "pull_request",
      parameters: {
        required_approving_review_count: 0,
        dismiss_stale_reviews_on_push: false,
        require_code_owner_review: false,
        require_last_push_approval: false,
        required_review_thread_resolution: true,
        allowed_merge_methods: ["merge", "squash", "rebase"]
      }
    }
  ]
}')

review_rule=$(jq -n '{
  type: "required_status_checks",
  parameters: {
    strict_required_status_checks_policy: false,
    required_status_checks: [{ context: "ai-review / review" }]
  }
}')

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/body.md" <<'MD'
Adds the standard pull request and issue templates.

The pull request template asks for the change, the reason, and the verification.
The issue templates separate a defect from a feature request and ask for the
smallest reproduction.
MD

for repo in "${repos[@]}"; do
  printf '\n== %s\n' "$repo"
  if [ "$dry_run" -eq 1 ]; then
    printf 'would set pull requests, merge message, secret scanning, templates, and the default-branch ruleset\n'
    continue
  fi

  info=$(gh api "repos/$repo" 2>&1) || die "cannot read $repo: $info"
  payload=$(printf '%s\n' "$settings")
  if [ "$(printf '%s' "$info" | jq -r .allow_squash_merge)" = true ]; then
    payload=$(printf '%s\n%s\n' "$settings" "$squash" | jq -s '.[0] * .[1]')
  fi
  if printf '%s\n' "$payload" | gh api --method PATCH "repos/$repo" --input - >/dev/null; then
    printf 'settings: pull requests on, collaborators-only, merge message, secret scanning\n'
  else
    die "cannot change the settings of $repo"
  fi

  template_result=$(open_pr "$repo" repo-baseline "Add the standard templates" "$work/body.md" \
    "Add the standard pull request and issue templates" \
    "$here/../templates/pull_request_template.md:.github/pull_request_template.md" \
    "$here/../templates/ISSUE_TEMPLATE/bug.yml:.github/ISSUE_TEMPLATE/bug.yml" \
    "$here/../templates/ISSUE_TEMPLATE/feature.yml:.github/ISSUE_TEMPLATE/feature.yml")
  printf 'templates: %s\n' "$template_result"

  if [ "$skip_ruleset" -eq 1 ]; then
    printf 'ruleset: skipped\n'
    continue
  fi

  rules=$base_ruleset
  note=""
  payload=$rules
  if [ "$require_review" -eq 1 ]; then
    payload=$(printf '%s\n%s\n' "$rules" "$review_rule" | jq -s '.[0] * {rules: (.[0].rules + [.[1]])}')
    note="requiring the AI review check"
  fi

  existing=$(gh api "repos/$repo/rulesets" 2>/dev/null | jq -r '.[] | select(.name == "default-branch") | .id' || true)
  if [ -n "$existing" ]; then
    printf '%s\n' "$payload" | gh api --method PUT "repos/$repo/rulesets/$existing" --input - >/dev/null
    printf 'ruleset: updated %s\n' "$note"
  else
    printf '%s\n' "$payload" | gh api --method POST "repos/$repo/rulesets" --input - >/dev/null
    printf 'ruleset: created %s\n' "$note"
  fi
done
