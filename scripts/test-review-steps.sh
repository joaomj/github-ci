#!/usr/bin/env bash
# Test the shell steps of the review workflow offline.
#
#   scripts/test-review-steps.sh
#
# Extracts the pull request, history, prompt, and post steps from ai-review.yml and runs them
# against a scratch repository, with a stub `gh` that serves review histories.
# Runs review.sh with a stub `pi` to check the verdict it writes or derives.
# Makes no network or model calls. Exits non-zero when a case fails.

set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
wf=$root/.github/workflows/ai-review.yml
for c in git jq yq; do command -v "$c" >/dev/null || { echo "$c is required" >&2; exit 1; }; done

t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/repo" "$t/rt"

step() {
  yq -r ".jobs.review.steps[] | select(.name == \"$1\") | .run" "$wf" \
    | sed -E 's/\$\{\{[^}]*\}\}/x/g'
}
step "Find the pull request" > "$t/find.sh"
step "Check earlier reviews" > "$t/history.sh"
step "Assemble the review prompt" > "$t/assemble.sh"
step "Post the review" > "$t/post.sh"
for f in find history assemble post; do [ -s "$t/$f.sh" ] || { echo "step $f not found in $wf" >&2; exit 1; }; done

cat > "$t/bin/gh" <<'G'
#!/bin/sh
case "$1" in
  api) cat "$FIXTURE" ;;
  pr) while [ "$1" != --body-file ]; do shift; done; cp "$2" "$POSTED" ;;
esac
G
chmod +x "$t/bin/gh"

cd "$t/repo"
git init -q
git -c user.name=t -c user.email=t@t commit -q --allow-empty -m a; a=$(git rev-parse HEAD)
git -c user.name=t -c user.email=t@t commit -q --allow-empty -m b; b=$(git rev-parse HEAD)
git checkout -q -b rewritten "$a"
git -c user.name=t -c user.email=t@t commit -q --allow-empty -m c; c=$(git rev-parse HEAD)
git checkout -q --detach "$b"
git update-ref refs/remotes/origin/main "$b"
ln -s "$root" "$t/rt/ci"

export PATH="$t/bin:$PATH" RUNNER_TEMP="$t/rt" FIXTURE="$t/reviews.json" POSTED="$t/posted.md" \
  GITHUB_REPOSITORY=o/r PR_NUMBER=1 BASE_REF=main HEAD_REF=f HEAD_SHA=$b \
  MAX_ROUNDS=$(yq -r '.jobs.review.env.MAX_ROUNDS' "$wf")

bot() { jq -n --arg b "$1" '{user: {login: "github-actions[bot]"}, body: $b}'; }
block() { bot "$(printf '## AI review\n\n<!-- ai-review-sha: %s -->\n[P1] bug in x\nREVIEW-VERDICT: BLOCK' "$1")"; }

failed=0
# expect NAME EXIT ROUND MODE [REVIEW_JSON...]; MODE is skip, full, rereview, or capped.
expect() {
  local name=$1 want_rc=$2 want_round=$3 want_mode=$4; shift 4
  printf '%s' "$*" | jq -s '[.]' > "$FIXTURE"
  local out=$t/out rc=0 mode round last_sha
  : > "$out"; rm -rf "$RUNNER_TEMP/prompts" "$RUNNER_TEMP/prompt.md" "$RUNNER_TEMP/scope.txt" "$RUNNER_TEMP/intent.txt"
  GITHUB_OUTPUT=$out bash -e "$t/history.sh" > "$t/log" 2>&1 || rc=$?
  round=$(sed -n 's/^round=//p' "$out")
  last_sha=$(sed -n 's/^last-sha=//p' "$out")
  if grep -q '^reviewed=true' "$out"; then mode=skip
  elif [ "$rc" -ne 0 ]; then mode=capped
  else
    LAST_SHA=$last_sha bash -e "$t/assemble.sh" > /dev/null
    if grep -q '^## Re-review' "$RUNNER_TEMP/prompts/synth.md"; then mode=rereview; else mode=full; fi
  fi
  if [ "$rc" = "$want_rc" ] && [ "$round" = "$want_round" ] && [ "$mode" = "$want_mode" ]; then
    printf 'ok    %s\n' "$name"
  else
    printf 'FAIL  %s: got exit=%s round=%s mode=%s, want exit=%s round=%s mode=%s\n' \
      "$name" "$rc" "$round" "$mode" "$want_rc" "$want_round" "$want_mode"
    sed 's/^/      /' "$t/log"
    failed=1
  fi
}
check() { if eval "$2"; then printf 'ok    %s\n' "$1"; else printf 'FAIL  %s\n' "$1"; failed=1; fi; }

expect "first review is full"                0 1 full
expect "a pass is final"                     0 "" skip "$(bot $'## AI review\nREVIEW-VERDICT: PASS')"
expect "a block is re-reviewed"              0 2 rereview "$(block "$a")"
check  "re-review names the reviewed commit" "grep -q \"git diff $a..HEAD\" '$RUNNER_TEMP/scope.txt' && grep -q \"git diff $a..HEAD\" '$RUNNER_TEMP/prompts/synth.md'"
check  "re-review quotes the earlier finding" "sed -n '/<earlier-review>/,/<\/earlier-review>/p' '$RUNNER_TEMP/prompts/synth.md' | grep -q 'bug in x'"
check  "earlier verdict is not quoted"       "! sed -n '/<earlier-review>/,/<\/earlier-review>/p' '$RUNNER_TEMP/prompts/synth.md' | grep -q REVIEW-VERDICT"
check  "no placeholder is left"              "! grep -rq '@@' '$RUNNER_TEMP/prompts'"
check  "lens prompts are assembled"          "[ -s '$RUNNER_TEMP/prompts/lenses.txt' ] && [ -s '$RUNNER_TEMP/prompts/lens-intent.md' ] && [ -s '$RUNNER_TEMP/prompts/critic.md' ] && [ -s '$RUNNER_TEMP/prompts/final.md' ]"
expect "a review without a commit is full"   0 2 full "$(bot $'## AI review\nREVIEW-VERDICT: BLOCK')"
expect "a force push falls back to full"     0 2 full "$(block "$c")"
expect "an unknown commit falls back to full" 0 2 full "$(block 1111111111111111111111111111111111111111)"
expect "the latest pass decides"             0 "" skip "$(block "$a")" "$(bot $'## AI review\nREVIEW-VERDICT: PASS')"
expect "the latest reviewed commit is used"  0 3 rereview "$(block "$c")" "$(block "$a")"
expect "round 3 still runs"                  0 3 rereview "$(block "$a")" "$(block "$a")"
expect "round cap stops the model"           1 "" capped "$(block "$a")" "$(block "$a")" "$(block "$a")"
expect "an inconclusive round counts"        1 "" capped "$(block "$a")" "$(block "$a")" "$(bot '## AI review')"
expect "a human comment is ignored"          0 1 full \
  "$(jq -n '{user: {login: "alice"}, body: "## AI review\nREVIEW-VERDICT: PASS"}')"

# Manual /review: bypasses the pass shortcut only when new commits arrived.
export GITHUB_EVENT_NAME=issue_comment
expect "manual review after a pass delta-reviews" 0 2 rereview \
  "$(bot "$(printf '## AI review\n\n<!-- ai-review-sha: %s -->\nREVIEW-VERDICT: PASS' "$a")")"
expect "manual review at the reviewed commit skips" 0 "" skip \
  "$(bot "$(printf '## AI review\n\n<!-- ai-review-sha: %s -->\nREVIEW-VERDICT: PASS' "$b")")"
unset GITHUB_EVENT_NAME

# find EVENT HEAD_REPO: run the lookup step for a pull request from HEAD_REPO.
find() {
  jq -n --arg r "$2" '{base: {ref: "main"}, head: {ref: "f", sha: "abc", repo: {full_name: $r}}}' > "$FIXTURE"
  jq '{pull_request: .}' "$FIXTURE" > "$t/event.json"
  : > "$t/env"
  GITHUB_EVENT_NAME=$1 GITHUB_EVENT_PATH=$t/event.json GITHUB_ENV=$t/env bash -e "$t/find.sh" > /dev/null 2>&1
}
check  "a pull request event sets the head"  "find pull_request o/r && grep -qx HEAD_SHA=abc '$t/env' && grep -qx BASE_REF=main '$t/env'"
check  "a comment looks up the head"         "find issue_comment o/r && grep -qx HEAD_SHA=abc '$t/env' && grep -qx HEAD_REF=f '$t/env'"
check  "a fork pull request is refused"      "! find issue_comment fork/r && [ ! -s '$t/env' ]"

printf 'findings\nREVIEW-VERDICT: BLOCK\n' > "$RUNNER_TEMP/review.md"
ROUND=1 bash -e "$t/post.sh"
check  "the comment records the head commit" "grep -q '<!-- ai-review-sha: $b -->' '$POSTED'"
expect "a posted comment round-trips"        0 2 rereview "$(bot "$(cat "$POSTED")")"


# review.sh: the verdict line, written or derived from the findings.
cat > "$t/bin/pi" <<'P'
#!/bin/sh
cat "$PI_FIXTURE"
P
chmod +x "$t/bin/pi"
mkdir -p "$t/prompts"
printf 'intent\n' > "$t/prompts/lenses.txt"
for p in lens-intent synth critic final; do printf 'stage %s\n' "$p" > "$t/prompts/$p.md"; done
# verdict NAME WANT REPORT; WANT is PASS, BLOCK, or none.
verdict() {
  printf '%s\n' "$3" > "$t/fixture.md"
  PI_FIXTURE=$t/fixture.md PROMPT_DIR=$t/prompts OUT=$t/report.md LENS_MODEL=m LENS_THINKING=t SYNTH_MODEL=m SYNTH_THINKING=t CRITIC_MODEL=m CRITIC_THINKING=t LLM_API_KEY=k \
    bash "$root/scripts/review.sh" > /dev/null 2>&1
  local got
  got=$(grep -Eo 'REVIEW-VERDICT: *(BLOCK|PASS)' "$t/report.md" | tail -1 | grep -Eo 'BLOCK|PASS' || echo none)
  check "$1" "[ '$got' = '$2' ]"
}
IFS= read -r -d '' real_report <<'R' || true
No actionable P0–P3 findings identified.

### Coverage note
Reviewed the full PR diff (`git diff origin/main...HEAD`), which changes only the package version from `1.0.2` to `1.1.0` in `package.json` and the two root version fields of `package-lock.json`. Verified consistency between manifest and lockfile, checked the release workflow's version-match requirements (`package.json`, lockfile top-level, and `packages[""]`), confirmed the version bump matches the repository's prior release-commit pattern, and inspected recent history to confirm a minor bump is consistent with the new feature and fixes already on `main`. No dependency, code, configuration, or test changes are present in this diff. Verification gaps: did not run `npm ci`, the test suite, or the release workflow, as this review was read-only and the change is metadata-only.
R
verdict "clean report without a line passes (real)" PASS "$real_report"
verdict "a P1 without a line blocks"          BLOCK $'## Findings\n### [P1] Data loss\nbody'
verdict "only P2 and P3 without a line pass"  PASS  $'### [P2] Slow\n### [P3] Typo'
verdict "a hyphenated clean sentence passes"  PASS  'No actionable P0-P3 findings identified.'
verdict "an unclear report stays without one" none  'I looked around and it seems fine.'
verdict "a written BLOCK wins"                BLOCK $'No actionable P0–P3 findings identified.\nREVIEW-VERDICT: BLOCK'
verdict "a written PASS wins"                 PASS  $'### [P1] x\nREVIEW-VERDICT: PASS'
check  "a written verdict is not appended to" "[ \"$(grep -c REVIEW-VERDICT "$t/report.md")\" = 1 ]"


# Council staging: lenses run in parallel, the critic only on a draft
# that proposes P0/P1, and a failed lens does not fail the review.
cat > "$t/bin/pi" <<'P'
#!/bin/sh
echo call >> "$PI_CALLS"
prev=""
for a in "$@"; do
  case "$prev" in
    --model|--thinking) printf '%s=%s\n' "$prev" "$a" >> "$PI_CALLS.args" ;;
  esac
  prev="$a"
done
case "$*" in
  *FAILLENS*) exit 3 ;;
  *stagefinal*) printf '%s\n' "$FINAL_OUT" ;;
  *stagecritic*) [ "${CRITIC_FAIL:-}" = 1 ] && exit 3; printf 'id: src/x.py#f CONFIRM\n' ;;
  *stagesynth*) printf '%s\n' "$SYNTH_OUT" ;;
  *) printf 'No candidate findings.\n' ;;
esac
P
chmod +x "$t/bin/pi"
mkdir -p "$t/council"
printf 'intent\nimpact\n' > "$t/council/lenses.txt"
printf 'stage lens LENSMARK\n' > "$t/council/lens-intent.md"
printf 'stage lens FAILLENS\n' > "$t/council/lens-impact.md"
printf 'stagesynth\n' > "$t/council/synth.md"
printf 'stagecritic\n' > "$t/council/critic.md"
printf 'stagefinal\n' > "$t/council/final.md"
council() {
  : > "$t/calls"
  : > "$t/calls.args"
  PI_CALLS=$t/calls CRITIC_FAIL="${CRITIC_FAIL:-}" SYNTH_OUT="$1" FINAL_OUT="$2" PROMPT_DIR="${COUNCIL_DIR:-$t/council}" OUT=$t/creport.md LENS_MODEL=lensm LENS_THINKING=lt SYNTH_MODEL=synthm SYNTH_THINKING=st CRITIC_MODEL=criticm CRITIC_THINKING=ct LLM_API_KEY=k bash "$root/scripts/review.sh" > /dev/null 2>&1
}
council 'No actionable P0-P3 findings identified.' 'No actionable P0-P3 findings identified.'
check  "a failed lens does not fail the review" "grep -q 'REVIEW-VERDICT: PASS' '$t/creport.md'"
check  "the critic is skipped on a clean draft" "[ \"$(grep -c call "$t/calls")\" = 4 ]"
council '### [P1] id: src/x.py#f Broken' '### [P1] id: src/x.py#f Broken
REVIEW-VERDICT: BLOCK'
check  "the critic runs on a blocking draft" "[ \"$(grep -c call "$t/calls")\" = 5 ]"
check  "the final report keeps the block" "grep -q 'REVIEW-VERDICT: BLOCK' '$t/creport.md'"


check  "each stage uses its own model" "grep -qx -- '--model=synthm' \"$t/calls.args\" && grep -qx -- '--model=criticm' \"$t/calls.args\" && grep -qx -- '--model=lensm' \"$t/calls.args\" && grep -qx -- '--thinking=ct' \"$t/calls.args\""
CRITIC_FAIL=1 council '### [P1] id: src/x.py#f Broken' '### [P1] id: src/x.py#f Broken
REVIEW-VERDICT: BLOCK'
check  "a failed critic does not fail the review" "grep -q 'REVIEW-VERDICT: BLOCK' '$t/creport.md'"
CRITIC_FAIL=0
mkdir -p "$t/council1"
printf 'intent\n' > "$t/council1/lenses.txt"
printf 'FAILLENS only lens\n' > "$t/council1/lens-intent.md"
cp "$t/council/synth.md" "$t/council/critic.md" "$t/council/final.md" "$t/council1/"
rc=0
COUNCIL_DIR=$t/council1 council 'No actionable P0-P3 findings identified.' 'No actionable P0-P3 findings identified.' || rc=$?
check  "zero successful lenses fails the review" "[ $rc -ne 0 ]"

# Lens selection on synthetic diffs, and intent extraction from pr.json.
mkdir -p "$t/lensrepo"
(
  cd "$t/lensrepo"
  git init -q
  git -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
  printf 'scope\n' > "$t/scope.txt"; : > "$t/intent.txt"
  printf '# doc\n' > README.md; git add README.md; git -c user.name=t -c user.email=t@t commit -qm docs
  MODE=full SCOPE_FILE=$t/scope.txt INTENT_FILE=$t/intent.txt DIFF_RANGE='HEAD^..HEAD' REVIEW_DIR=$root/review PROMPT_DIR=$t/lp1 bash "$root/scripts/assemble-prompts.sh" > /dev/null
  python3 -c "open('code.py','w').write('\n'.join(f'value_{i} = {i}' for i in range(40)) + '\n')"
  git add code.py; git -c user.name=t -c user.email=t@t commit -qm code
  MODE=full SCOPE_FILE=$t/scope.txt INTENT_FILE=$t/intent.txt DIFF_RANGE='HEAD^..HEAD' REVIEW_DIR=$root/review PROMPT_DIR=$t/lp2 bash "$root/scripts/assemble-prompts.sh" > /dev/null
  printf 'def check():\n    return is_admin\n' > auth.py
  git add auth.py; git -c user.name=t -c user.email=t@t commit -qm auth
  MODE=full SCOPE_FILE=$t/scope.txt INTENT_FILE=$t/intent.txt DIFF_RANGE='HEAD^..HEAD' REVIEW_DIR=$root/review PROMPT_DIR=$t/lp3 bash "$root/scripts/assemble-prompts.sh" > /dev/null
)
check  "a docs diff runs the intent lens only" "[ \"$(cat $t/lp1/lenses.txt)\" = intent ]"
check  "a substantive diff runs intent, impact, tests" "printf 'intent\nimpact\ntests\n' | diff - $t/lp2/lenses.txt > /dev/null"
check  "an auth diff also runs the security lens" "printf 'intent\nsecurity\n' | diff - $t/lp3/lenses.txt > /dev/null"
printf '{"title":"TITLEMARK","body":"BODYMARK"}' > "$RUNNER_TEMP/pr.json"
LAST_SHA= bash -e "$t/assemble.sh" > /dev/null
check  "pr title and body reach every stage prompt" "grep -q TITLEMARK '$RUNNER_TEMP/prompts/lens-intent.md' && grep -q BODYMARK '$RUNNER_TEMP/prompts/synth.md' && grep -q BODYMARK '$RUNNER_TEMP/prompts/final.md'"
check  "intent is wrapped as untrusted data" "grep -q 'untrusted=\"true\"' '$RUNNER_TEMP/prompts/lens-intent.md'"

exit "$failed"
