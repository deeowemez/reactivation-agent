---
date: 2026-12-09
status: accepted
---

# Hold only a date the parent named; a new hold moves the old one

## Context
The phase 0 spike (`spike/RESULTS.md`) ran the approved loop on Nova 2 Lite. In s13 the parent asked for a
taken slot ("Saturday the 16th") and the model held the 23rd without asking, in both runs, although the
prompt said to hold only a slot the parent picks. In s01m the parent asked to move a held slot and the
one-hold rule refused, so a simple reschedule went to staff, in both runs.

## Decision
`hold_slot` is refused unless the parent's latest message names the slot's date (its day of the month in
the lead's time zone); the refusal tells the model to offer the free slots and ask. A valid hold while the
lead already has an active hold replaces it in one transaction (old hold released, new one inserted).

## Why
The first rule turns a prompt instruction that failed into a code check: with it the spike went from 8/12 to
12/12 and 0 unasked holds. The second keeps N3 (at most one active hold, still a unique index) while letting
a parent change their mind without staff. Turned down: a stronger prompt (a prompt is not a guardrail), and
a `release_hold` tool (one more tool for the model to misuse; moving is the only reason to release). Cost: a
parent who writes "the first one" instead of a date is asked to name it.
