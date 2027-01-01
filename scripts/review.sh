#!/usr/bin/env bash
# Run one council review and write its final report to OUT.
#
#   PROMPT_DIR=prompts OUT=review.md LLM_API_KEY=... \
#   LENS_MODEL=... LENS_THINKING=... SYNTH_MODEL=... SYNTH_THINKING=... \
#   CRITIC_MODEL=... CRITIC_THINKING=... scripts/review.sh
#
# Stages: the lenses named in $PROMPT_DIR/lenses.txt run in parallel
# (lens model), a synthesizer refutes and drafts (synth model), a
# cross-model critic adjudicates only proposed P0/P1 findings (critic
# model; skipped when the draft blocks nothing, non-fatal when it fails),
# and a finalizer merges the adjudication and writes the verdict (lens
# model). A failed lens is noted and the review continues unless no lens
# succeeded; a failed synthesizer or finalizer exits non-zero, so a broken
# run never looks like an approving review. The verdict is not enforced here: callers
# post the report first, then fail on it.
#
# Some models drop the REVIEW-VERDICT line, most often from a clean report. When
# it is missing, the verdict comes from the findings and is appended: a [P0] or
# [P1] tag blocks; the no-findings sentence or only [P2] and [P3] tags pass;
# anything else stays without a verdict, which callers treat as inconclusive.

set -euo pipefail

: "${PROMPT_DIR:?PROMPT_DIR must name the assembled prompt directory}"
: "${OUT:?OUT must name the report file}"
: "${LENS_MODEL:?LENS_MODEL must name a model}"
: "${LENS_THINKING:?LENS_THINKING must name a thinking level}"
: "${SYNTH_MODEL:?SYNTH_MODEL must name a model}"
: "${SYNTH_THINKING:?SYNTH_THINKING must name a thinking level}"
: "${CRITIC_MODEL:?CRITIC_MODEL must name a model}"
: "${CRITIC_THINKING:?CRITIC_THINKING must name a thinking level}"
[ -s "$PROMPT_DIR/lenses.txt" ] || { printf '::error::%s has no lenses.txt.\n' "$PROMPT_DIR" >&2; exit 1; }

if [ -z "${LLM_API_KEY:-}" ]; then
  printf '::error::LLM_API_KEY is empty. Set the repository secret.\n' >&2
  exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# run_pi LABEL MODEL THINKING PROMPT_FILE OUT_FILE; non-zero on failure.
run_pi() {
  local label=$1 model=$2 thinking=$3 prompt=$4 out=$5
  printf '==> %s (%s, thinking %s)\n' "$label" "$model" "$thinking"
  if ! pi --print --no-session --no-approve --tools read,bash \
      --model "$model" --api-key "$LLM_API_KEY" --thinking "$thinking" \
      "$(cat "$prompt")" > "$out" 2> "$tmp/$label.err"; then
    printf '::error::Pi failed at stage %s.\n' "$label" >&2
    tail -20 "$tmp/$label.err" >&2
    return 1
  fi
  if [ ! -s "$out" ]; then
    printf '::error::Pi wrote nothing at stage %s.\n' "$label" >&2
    tail -20 "$tmp/$label.err" >&2
    return 1
  fi
}

# Lenses in parallel. A failed lens writes an empty output plus a failure
# marker; the synthesizer is told, and the review continues.
pids=""
while IFS= read -r lens; do
  [ -n "$lens" ] || continue
  (
    run_pi "lens-$lens" "$LENS_MODEL" "$LENS_THINKING" \
      "$PROMPT_DIR/lens-$lens.md" "$tmp/lens-$lens.md" \
      || { : > "$tmp/lens-$lens.failed"; : > "$tmp/lens-$lens.md"; }
  ) &
  pids="$pids $!"
done < "$PROMPT_DIR/lenses.txt"
# shellcheck disable=SC2086  # word splitting of the pid list is intended
wait $pids || true

# Partial degradation is fine, but a review with zero finder evidence must
# not pass: fail inconclusive instead.
lens_ok=0
while IFS= read -r lens; do
  [ -n "$lens" ] && [ ! -e "$tmp/lens-$lens.failed" ] && lens_ok=$((lens_ok + 1))
done < "$PROMPT_DIR/lenses.txt"
if [ "$lens_ok" -eq 0 ]; then
  printf '::error::No lens finder succeeded; refusing to review on no evidence.\n' >&2
  exit 1
fi

{
  cat "$PROMPT_DIR/synth.md"
  printf '\n## Lens outputs\n'
  while IFS= read -r lens; do
    [ -n "$lens" ] || continue
    printf '\n### Lens: %s\n' "$lens"
    if [ -e "$tmp/lens-$lens.failed" ]; then
      printf '(this lens failed to run; treat its aspect as not reviewed)\n'
    else
      cat "$tmp/lens-$lens.md"
    fi
  done < "$PROMPT_DIR/lenses.txt"
} > "$tmp/synth-prompt.md"

run_pi synth "$SYNTH_MODEL" "$SYNTH_THINKING" "$tmp/synth-prompt.md" "$tmp/draft.md"

critic_note="Cross-model check skipped: the draft proposes no P0/P1 finding."
if grep -Eq '\[P[01]\]' "$tmp/draft.md"; then
  {
    cat "$PROMPT_DIR/critic.md"
    printf '\n## Draft report\n\n'
    cat "$tmp/draft.md"
  } > "$tmp/critic-prompt.md"
  if run_pi critic "$CRITIC_MODEL" "$CRITIC_THINKING" "$tmp/critic-prompt.md" "$tmp/critic.md"; then
    critic_note="Cross-model check ran; its adjudication follows."
  else
    printf '::warning::Cross-model critic failed; findings stand as drafted.\n' >&2
    critic_note="Cross-model check unavailable (the critic call failed); findings stand as drafted."
    : > "$tmp/critic.md"
  fi
fi

{
  cat "$PROMPT_DIR/final.md"
  printf '\n## Draft report\n\n'
  cat "$tmp/draft.md"
  printf '\n## Cross-model adjudication\n\n%s\n' "$critic_note"
  cat "$tmp/critic.md" 2>/dev/null || true
  printf '\n'
} > "$tmp/final-prompt.md"

run_pi final "$LENS_MODEL" "$LENS_THINKING" "$tmp/final-prompt.md" "$OUT"

if ! grep -Eq 'REVIEW-VERDICT: *(BLOCK|PASS)' "$OUT"; then
  derived=""
  if grep -Eq '\[P[01]\]' "$OUT"; then
    derived=BLOCK
  elif grep -Eq 'No actionable P0(–|-|—)P3 findings identified|\[P[23]\]' "$OUT"; then
    derived=PASS
  fi
  if [ -n "$derived" ]; then
    printf '::warning::The model omitted the verdict line; derived %s from its findings.\n' "$derived" >&2
    printf '\n<sub>The model omitted the verdict line; this one is derived from its findings.</sub>\n\nREVIEW-VERDICT: %s\n' \
      "$derived" >> "$OUT"
  fi
fi

cat "$OUT"
