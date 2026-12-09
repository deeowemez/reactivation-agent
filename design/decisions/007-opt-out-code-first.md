---
date: 2026-12-09
status: accepted
---

# Opt-outs: code first, the model can only add

## Context
An opt-out must be honoured every time, including one buried in a friendly reply, and English only is in
scope (other languages go to staff).

## Decision
An English regex list (stop, unsubscribe, don't/do not email or contact, take us off, remove me, no longer
interested, …) runs before any model call; a match applies `opt_out`. The `screen` call also returns
`opt_out`; true adds an opt-out, false never removes one. Non-English replies go to staff untouched.

## Why
Code is deterministic and testable for the common wordings; the model covers phrasings the list misses, and
the OR means a model mistake can only reduce contact. Turned down: model-only detection (a prompt is not a
guardrail) and translating other languages (out of scope; staff handle them).
