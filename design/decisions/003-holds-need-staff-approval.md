---
date: 2026-12-09
status: accepted
---

# A hold becomes a booking only on staff approval

## Context
The agent can find and reserve a trial slot. Committing the business (a tutor's time) is a different risk
from reducing contact.

## Decision
`hold_slot` reserves a free slot for 48 h; only the review workflow, after a person approves, turns it into
a booking and drafts the confirmation. Replies say the slot is held and staff will confirm. Opt-out and
snooze apply at once.

## Why
Actions that reduce contact are safe to apply immediately; actions that commit the business wait for a
person. Turned down: letting the agent book directly (no review of the commitment) and not holding at all
(two parents could be offered the same slot and both say yes).
