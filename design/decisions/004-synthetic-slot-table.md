---
date: 2026-12-09
status: accepted
---

# A synthetic slot table, not a real calendar

## Context
The trap cases need known free and taken slots, and the tests must be repeatable.

## Decision
A `slot` table generated from the fact table's weekly schedule (dated rows, free or taken), seeded per
environment; the test fixture fixes the clock and three taken slots.

## Why
Repeatable cases and a testable double-booking rule. Turned down for now: Cal.com availability (the
booking link already exists in the facts), which can replace the table behind `find_slots` and `hold_slot`
later without changing the agent.
