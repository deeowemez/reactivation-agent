---
date: 2026-12-09
status: accepted
---

# Workflow or agent

## Context
Enquiry Desk is deliberately a fixed workflow: one enquiry, one outcome. A reactivation reply is different:
the parent may ask the price, then pick a time, then change the subject, then say not now, and which step
comes next (history, facts, slots, hold, snooze, opt out, staff) depends on what they wrote.

## Decision
An agent for the reply step only, boxed in by a fixed workflow: identity, opt-outs, language and safety are
decided by code before the model runs; every tool call is validated by code; every claim is checked after;
the outcome is set by code from the tool effects. The send run (check-ins, follow-ups) is a plain workflow.

## Why
The checklist's agent conditions both hold (an open-ended multi-turn conversation, and a tool choice that
can't be fixed in advance). Turned down: a fixed workflow with an intent classifier and one branch per
intent. It handles a single question, but not "what's the price? ok, Sunday then" or a subject change
mid-thread without a branch for every combination, and it would not show a working agent, which is the
point of Portfolio Project 02. Turned down too: an agent for the send run, which has fixed steps.
