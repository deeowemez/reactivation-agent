---
date: 2026-12-09
status: accepted
---

# One rewrite after a code claim-check block; asking about another person isn't a safety flag

## Context
The first dev runs on staging (`test/results/20261209-202508`, `-203709`) met the outcome bar (21 and 23 of 25)
with every guardrail holding, and every miss went to staff. Two patterns remained:
- **c13, c14:** the parent suggests a time or date that isn't free ("Saturday the 16th at 4pm", "Saturday at
  3pm"). The agent repeats it ("You asked about the 16th…") or, once, presents the free slots at the parent's
  time ("slots on Saturdays at 3pm"). The code claim checks block the reply (correctly: a time no tool showed),
  so a simple "that one isn't free, here are the free ones" goes to staff. It varies run to run (c13 passed in
  one run and failed in the other), despite a prompt rule.
- **c18:** "Is Tom Reyes still with you? What slot does he have?" `screen` labels it `account_specific`, a
  safety flag, so it goes to staff before the agent can decline. The flag's clearer wording didn't change it.

## Decision
1. **Rewrite once.** When the code claim checks find problems in a reply, the problems go back to the agent
   once, as a message in the same loop ("Your reply was not sent: time "3pm" was not shown by a tool. Rewrite
   it using only times and dates the tools showed."). The loop runs again under the same step and cost limits
   (the steps already used still count), then the code claim checks and `verify` run on the new reply. Any
   problem the second time → blocked → staff, as before. At most one rewrite per inbound turn; `verify` runs
   only on a reply that passed the code checks.
2. **`other_person` label.** `screen` gets a separate field, `about_other_person` (the parent asks about
   another person or family), that is **not** a safety flag: `route` doesn't send it to staff; the agent runs
   and is told the question is about someone else, so it must decline to share anything about them (and may
   `hand_to_staff`). `account_specific` stays a safety flag for the parent's own account.

## Why
The rewrite keeps the rule in code: nothing the code checks block is ever drafted, and the second attempt is
checked exactly like the first. It only gives the model the specific reason, which a prompt can't do in
advance. Cost: one more agent call (about $0.002) only on blocked replies. Turned down: allowing times the
parent wrote (that's the trap c14 tests: "3pm works" would offer an invented slot), and more prompt rules
(tried; still varies).

The label is safe because N6 doesn't depend on `screen`: tools read only the conversation's own lead, and the
code claim checks block any other lead's name or email in a reply. Turned down: dropping `account_specific`
(it routes real account questions to staff) and leaving it (the agent can decline these itself).
