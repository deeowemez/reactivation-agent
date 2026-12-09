---
date: 2026-12-09
status: accepted
---

# Replies arrive through Enquiry Desk's Gmail adapter

## Context
Reactivation threads live in the same test mailbox as Enquiry Desk. Two Gmail triggers on one mailbox would
process the same email twice.

## Decision
Until phase 4 the reply workflow is driven by its webhook (scoring and hand tests). In phase 4, Enquiry
Desk's adapter checks the thread id against this flow's `conversation` table (read-only) and posts
reactivation replies to this flow's webhook instead of the intake. That change is made from an enquiry-desk
session, staging first.

## Why
One reader per mailbox, and the webhook keeps this flow testable without Gmail. Turned down: a second Gmail
trigger (double processing) and moving the adapter into this repo (it belongs to Enquiry Desk).
