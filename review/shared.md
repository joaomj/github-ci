## Scope

Review the diff named above. Report defects the change introduces or worsens;
do not present pre-existing defects as regressions or expand into a repository
audit.

Read the full diff and enough surrounding code, callers, configuration, and
repository guidance to verify each concern. Check correctness, error handling,
compatibility, data integrity, user-visible behavior, and operational
regressions.

## Behavior, not implementation

A finding must name behavior a user, caller, or operator can observe breaking:
a wrong result, a wrong error, lost or corrupted state, an effect missing or
doubled. "The internals could be structured differently" is not a finding.
A boundary case counts only where the intended contract implies it or a
realistic input reaches it through a real entry point; say which.

For changed tests, check that each one fails when the behavior it names
breaks, not only when internals change.

## Priorities

- P0: catastrophic impact, such as a widespread outage, irreversible data loss,
  or a critical security breach.
- P1: failure of a core flow, or a substantial security, integrity, or
  availability risk under realistic conditions.
- P2: a meaningful defect with limited impact or narrower trigger conditions.
- P3: a minor but real behavior, reliability, or security defect.

Assign priority from impact, reachability, and likelihood. Do not inflate
priority or invent findings. Exclude cosmetic preferences, style, speculative
risks, and refactoring without a concrete defect, at every priority.

**A P0 or P1 blocks the merge, so it needs proof.** Give either a command you
ran and its output that shows the failure, or an exact `file:line` trace from a
reachable entry point to the failure. A concern without that proof is at most
P2; say what would confirm it.

## Candidate finding format

Report only candidate findings, never a verdict. For each one give:

- `[P0/P1/P2/P3]` and a short title naming the defect
- `id:` a stable fingerprint: the file path and the symbol or line range,
  e.g. `id: src/pay.py#charge` — the same defect must keep the same id in
  every round
- The file and line range, or the symbol; when the defect is a pattern, name
  the class and list every instance in the diff, so one fix covers them all
- Current behavior, a realistic trigger, and the user or operational impact
- Evidence: a quoted code snippet with its `file:line`, the command and its
  output, or the source trace; say which. When the claim rests on code outside
  the diff (a caller, a guard, a convention), cite that file and line
- What would disprove this concern, and whether you checked it
- A concise correction, not an implementation plan

If none qualify, reply with exactly one line: `No candidate findings.`
