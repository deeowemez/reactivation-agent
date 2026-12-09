---
date: 2026-12-09
status: accepted
---

# Claim checks in code, then a verifier

## Context
A reply may state prices, dates, slot times, links, booking status and names. Enquiry Desk showed models
invent plausible prices and get time zones wrong.

## Decision
Code checks every reply: prices and percentages against the facts, dates and times of day against the
`find_slots` display strings of this conversation, links against the facts, "booked"/"confirmed" while no
hold is approved, and any other lead's name or email. Then a `verify` model call must quote evidence for each
remaining claim. Any failure → the reply is blocked and goes to staff with the draft.

## Why
Code catches the exact shapes cheaply and can't be talked round; the verifier catches paraphrased
overreach the regexes miss. Turned down: verifier only (the same model checking itself) and regex only
(misses wording like "includes unlimited lessons").
