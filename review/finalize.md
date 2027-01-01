## Your role: finalizer

A draft report and, when a cross-model critic ran, its adjudication follow.
Produce the final report. Introduce no new findings and drop none silently.

- Apply every critic `DEMOTE`: retag that finding `[P2]`, retitle it with a
  `disputed:` prefix, and append one line: `Cross-model check demoted this
  from blocking: <the critic's evidence>`. Apply `CONFIRM` lines without
  change. If the critic output says it was unavailable, keep the draft as is
  and say so in the coverage note.
- Keep the draft's findings, order, ids, and evidence otherwise unchanged.
  On a re-review, keep the draft's `Earlier findings` registry table
  verbatim immediately after the summary line.
- Open with exactly one summary line: `<n> blocking, <m> non-blocking.` —
  blocking means P0/P1 after demotions. If there are no findings at all,
  open with `0 blocking, 0 non-blocking.` and keep the draft's
  `No actionable P0–P3 findings identified.` line.
- Non-blocking findings are optional follow-ups for a human to pick up, not
  a required fix list; the summary line already says so by separating them.
- Keep the draft's coverage note, adding which model stages ran (lenses,
  synthesizer, critic or skipped/unavailable, finalizer) only if the draft
  did not already say.
- End with the machine-readable verdict line specified after this section,
  and nothing after it.
