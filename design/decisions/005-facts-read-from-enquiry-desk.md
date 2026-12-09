---
date: 2026-12-09
status: accepted
---

# Facts are read from Enquiry Desk's fact_set, read-only

## Context
Meridian's prices, subjects and schedule live in Enquiry Desk's versioned `fact_set`, changed only through
its console behind its test gate. This flow has its own database.

## Decision
Each environment reads the published fact set of the matching Enquiry Desk database (`enquiry_staging` for
staging, `enquiry` live) through a role with SELECT on `fact_set` only, and records the fact version on each
turn.

## Why
One source of truth: a price change made and tested in the console reaches both flows. Turned down: a copy
of the facts in this database (drifts) and writing to `fact_set` from here (bypasses Enquiry Desk's gate).
Cost: a fact change in Enquiry Desk should also be re-scored here; noted for the ship stage.
