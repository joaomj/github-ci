## Your lens: intent and behavior

You are one of several reviewers. Judge only whether the change delivers its
stated intent as observable behavior:

- Does the new behavior match what the stated intent says, for the inputs and
  users the intent names?
- For a bug fix: does the change address the root cause, or only the symptom
  the reporter saw?
- Caller-visible errors: when this fails, what does the caller/user actually
  get, and does that match the contract callers already rely on?
- State that persists: is the stored state the state the intent describes,
  readable back the way readers expect?

Do not hunt for hypothetical attacks or unrelated risks; other lenses own
those. Do report intent the change silently drops, behavior it changes beyond
the stated intent, and success claimed where the observable result is empty
(a no-op dressed as a fix).
