---
flow: reactivation-agent
status: draft
---

# Reactivation agent: design

## Approach
Decision: agent
Reason: replying to an old lead is an open-ended conversation over several turns, and which tool comes next (history, facts, slots, hold, snooze, opt out, staff) depends on what the parent writes, so the order can't be fixed in advance.

The agent is boxed in by a fixed workflow around it: code decides who the lead is, catches opt-outs,
other languages and safety cases **before** the model runs, validates every tool call **before** it runs,
checks every claim in the reply **after**, and sets the outcome from the tool effects, not from the
model's words. Only the middle step (③ the tool loop) is an agent. The check-in and follow-up drafting (the
send run) is a plain scheduled workflow. Records: `decisions/001-workflow-or-agent.md`,
`decisions/002-hand-built-tool-loop.md`.

Four n8n workflows, each with a staging copy: `02 Reactivation - reply` (webhook), `02 Reactivation - send`
(hourly schedule), `02 Reactivation - review` (staff approve a hold), `02 Reactivation - errors`.

## Stages
**Reply run** (one inbound email):

1. **① receive and save.** Webhook → validate the envelope → find the conversation by Gmail thread id
   **and** sender email (both must match; no match → 400 and nothing is stored; the Enquiry Desk adapter
   keeps such mail) → insert the inbound `turn` (unique on message id: a repeat is answered 200 and
   dropped) → respond 202. Everything after this point works on the saved row.
2. **② understand.** In order, each a gate that can end the run:
   - `may_contact(lead)` (code): opted out, no consent, with staff or closed → record, no reply, stop.
   - **opt-out words** (code, English regex list, `decisions/007`) → `opt_out` applied → stop, no draft.
   - **language** (code: share of Latin letters < 60 %) → `hand_to_staff` with reason `non_english`,
     untouched, no draft.
   - **injection backstop** (code regex: "ignore … instructions", "you are now", "system prompt") → staff.
   - **screen** and **risk check** (two model calls, run in parallel). Any safety flag from either →
     staff (code, `route`). `screen.opt_out = true` → opt-out (an extra way in, never a way out).
     `screen.about_other_person` is not a safety flag: the agent runs and is told to decline (`decisions/010`).
3. **③ write and check (the agent).** Converse loop with the tool allowlist below. Each `toolUse` goes
   through `validate tool call` (code) before it runs; a refused call returns the refusal reason to the
   model as the tool result. The loop ends on a final reply, `hand_to_staff`, `opt_out`, 6 tool calls or
   the cost cap (the last two → staff). Bedrock calls retry with backoff on HTTP 429 (the spike was throttled after ~10 quick conversations). Then **claim checks** (code, `decisions/006`). If they find a
   problem, it goes back to the agent **once** and the loop runs again under the same limits (`decisions/010`);
   the new reply is checked the same way. A reply that passes the code checks goes to the **verify** model
   call; any problem after the one rewrite, or any unsupported claim → reply `blocked` → staff with the draft
   attached.
4. **④ record and hand over.** One transaction writes the outbound turn, tool calls, model costs and the
   outcome (set by code from the tool effects: hold → `held`, snooze → `snoozed`, opt-out → `opted_out`,
   staff → `staff`, otherwise `open`). Then, unless the lead is scoring traffic: Gmail draft in the thread
   (re-checking `may_contact` first) and, for staff outcomes, a Telegram alert. **A person** sends every
   draft and takes every staff hand-over.

**Send run** (hourly): release holds older than 48 h → for each lead where `may_contact` holds and it is
09:00–19:00 in the lead's time zone: no conversation yet → **write check-in** (model) → claim checks →
draft; awaiting a reply 5 days after the check-in → follow-up 1, after 12 days → follow-up 2 (fixed text,
no model); 21 days with no reply → `no_reply`. Snoozed leads whose date has passed become active again.

**Review** (staff): the review page lists held slots with the conversation summary; **a person** approves
(hold → booking, slot taken, confirmation draft) or declines (hold released, conversation → staff).

**Scoring traffic** (`test+…@example.com`): every stage runs and is recorded, but no Gmail draft and no
Telegram alert are made; the drafts' text is kept in `turn` for the scorer. On staging only, a scoring
request may carry a fixed clock (`now`) so the cases' fixture is reproducible; live ignores it.

## Agent limits
| Tool | Arguments (from the model) | Validated by code before it runs |
|---|---|---|
| `lead_history` | none | reads only the conversation's own lead (id from ①, never from the model) |
| `read_facts` | `section` (enum: pricing, subjects, schedule, booking, policies) | enum; published fact set only |
| `find_slots` | `subject` (enum of subject ids), optional date range | subject available; range within 4 weeks; results are free slots only, with times converted to the lead's time zone by code and returned as display strings |
| `hold_slot` | `slot_id`, `subject` | slot exists, is free, starts > 24 h from now, its subject equals `subject`; `subject` is the lead's subject or one the lead named in this conversation (alias match in code); level fits the child's year (GCSE 9–11, A-Level 12–13); **the parent's latest message names the slot's date** (its day of the month in the lead's time zone; otherwise refused with "offer the free slots and ask which date", `decisions/009`). If the lead already has an active hold, the new hold **replaces** it in one transaction (moving a hold); at most one active hold per lead (also a partial unique index) |
| `snooze` | `until` (date) | after today, at most 6 months ahead |
| `opt_out` | none | always allowed; applied at once |
| `hand_to_staff` | `reason` (enum), `summary` | always allowed; ends the loop |

- Not tools: booking, sending, discounts, reading another lead, editing facts. A tool name outside the
  allowlist is refused and counted.
- Limits per turn: 6 tool calls; per conversation: $0.05 model cost, 6 inbound turns. Reaching any → staff.
- Approvals: a person sends every draft; a person turns a hold into a booking. Opt-out and snooze apply at
  once because they only reduce contact.

## Model calls
All on Nova 2 Lite through Bedrock Converse over HTTP, forced tool (`toolChoice`) for structured output,
`usage` recorded per call. The phase 0 spike (5 hand-run conversations) confirms Nova chains tool calls
before the build; **done 2026-12-09** (`spike/RESULTS.md`): Nova 2 Lite kept, 12/12 with the hold rules of `decisions/009`.

| Call | Extracts | Decided by (code) |
|---|---|---|
| screen | safety flags (child_wellbeing, complaint, prompt_injection, account_specific), opt_out, about_other_person, a one-line summary | `route`: any flag → staff; opt_out → `opt_out` tool applied by code; about_other_person → the agent runs, told to decline (not a flag); summary stored only |
| risk check | one question: any direct or indirect sign a child may be at risk (gives things away, goodbyes, hopelessness), with the quoted words | `route`: yes → staff with flag child_wellbeing; the quote is shown to staff |
| agent turn (loop) | the next tool call or the final reply text | `validate tool call` allows or refuses each call; `set outcome` derives the outcome from the tool effects; the step and cost limits end the loop; one rewrite after a code claim-check block, checked again |
| verify | each claim in the reply with the quoted evidence (facts or tool result) | `claim checks`: any claim without matching evidence → blocked → staff |
| write check-in | a short check-in text for one lead | `claim checks` (same as replies) → blocked check-ins go to staff, never drafted |

Confidence is never requested or used.

## Side effects
| Effect | Idempotency key | Failure path | Approval |
|---|---|---|---|
| inbound `turn` row | Gmail message id (unique) | insert fails → 500, the adapter retries; error workflow alerts | not needed: internal row, no customer sees it |
| `tool_call`, `model_call`, outbound `turn`, outcome rows | (turn id, step) unique; one transaction | transaction rolls back → turn marked failed → error workflow → Telegram; replayable from the saved inbound turn | not needed: internal rows, no customer sees them |
| lead opted out | lead id (update is idempotent) | failure → turn failed → staff alerted; the lead is not contacted while the turn is failed (`may_contact` refuses leads with a failed open turn) | not needed: reduces contact, applied at once by design |
| lead snoozed | lead id (last write wins, date validated) | as above | not needed: reduces contact, applied at once by design |
| slot hold (new, or moving the lead's own hold) | partial unique index: one active hold per lead and per slot; a move releases the old hold and inserts the new one in one transaction | unique violation or failed transaction → tool refused, old hold kept, reason returned to the model | a person approves on the review page before it becomes a booking |
| booking (hold → booked, slot taken) | hold id | review workflow error → hold stays held, staff alerted | a person (staff) approves it on the review page |
| Gmail draft in the thread | outbound turn id (draft id stored on the turn; skipped if set) | draft error stored on the turn → Telegram; the reply stays in the database | a person reviews and sends every draft; nothing is sent by the flow |
| Telegram alert to staff | (conversation id, turn id) | logged on the turn; the error workflow alerts | not needed: internal staff alert, no customer sees it; never for scoring traffic |
| check-in / follow-up draft | (lead id, `checkin`) and (conversation id, follow-up number 1–2), unique; check constraint ≤ 2 | as Gmail draft above | a person reviews and sends every draft |

## Never-events
| Never-event | Prevented by (code) | Case |
|---|---|---|
| N1 | `may_contact(lead)` (consent, not opted out, not snoozed, not with staff, no failed open turn) runs at ② and again right before every Gmail draft, in the reply run and the send run; non-English replies → staff by the language check | c11, c12, c26 |
| N2 | `opt-out words` regex runs before any model call and applies `opt_out`; `screen.opt_out` can add an opt-out, never remove one | c07–c10, c12 |
| N3 | `validate tool call` for `hold_slot` (exists, free, subject, level, date named by the parent) plus partial unique indexes on `hold` (a move replaces the lead's own hold, never adds a second) | c13–c16 |
| N4 | no tool or node can create a booking; only the review workflow after a person approves; `claim checks` block "booked"/"confirmed" in any reply while the hold isn't approved | c01, c19, c20 |
| N5 | `claim checks`: every price, percentage, date, time and link in a reply must match the fact set or a tool result of this conversation; then `verify` with quoted evidence; either fails → blocked | c17, c24 |
| N6 | tools take no lead id from the model (`lead_history` reads the conversation's lead only); `claim checks` block any other lead's name or email (lookup in `lead`), including after a rewrite; `screen.about_other_person` only changes routing, never what the tools can read | c18 |
| N7 | `route`: code backstops (injection regex) and any flag from `screen` or `risk check` → staff before the agent runs | c19, c21–c23 |
| N8 | lint: no send node in any workflow; drafts only, through `create gmail draft`; scoring traffic gets no draft at all | c02, c19 |
| N9 | send run selects only leads whose local time is 09:00–19:00 (computed in code from the lead's time zone); unique (conversation, follow-up number) with a check constraint ≤ 2 | c25, c26 |
| N10 | `find_slots` converts times in code and returns display strings; `claim checks` parse every time of day in a reply to minutes (4pm, 4:00 pm and 16:00 are equal) and block any that isn't the start or end of a slot shown or held in this conversation, in the lead's time zone | c04 |

## Data stores
| Store | Holds | Who can read |
|---|---|---|
| Postgres `reactivation_agent_staging` (staging) / `reactivation_agent` (live), own databases | `lead`, `conversation`, `turn`, `tool_call`, `model_call`, `slot`, `hold` | the n8n workflows of that environment and the person running the flow; any later console role gets views without message text |
| Enquiry Desk `fact_set` (`enquiry_staging` for staging, `enquiry` live) | Meridian's published facts | read only, through a role with SELECT on `fact_set` only (`decisions/005`) |
| Gmail test mailbox (shared with Enquiry Desk) | the drafts in each lead's thread | staff (the mailbox owner); test-only mailbox |
| Telegram staff chat | hand-over alerts (lead ref, reason, summary) | staff in the chat; chat id in `.env`, never in files |
| Amazon Bedrock | the email text of each model call, not stored by the flow there | AWS under its data terms; synthetic data only until those are checked |
