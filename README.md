# reactivation-agent

An n8n agent that answers replies from old leads. Meridian Tutors drafts one check-in email to parents who
enquired and never booked. The agent then handles every reply on that thread until the parent **holds a trial
slot, says not now, or says stop**. It acts only through seven tools, and code checks each tool call before it
runs. A person sends every email and approves every booking.

Portfolio Project 02, built stage by stage with [flowkit](https://github.com/deeowemez/flowkit): spec → design
→ build → guardrails → evals → ship → handoff, each stage held by a script that can fail. Synthetic data only:
Meridian Tutors is a fictional UK tutoring company whose families are in UTC+8, and every test lead is
`@example.com`.

## Problem

Old leads are cheap to re-contact and expensive to follow up. Most reactivation tools only send the first
message. When a parent answers ("what times do you have?", "not until June", "please stop"), nobody replies
quickly or safely.

This flow drafts the check-in and two follow-ups. It then holds the conversation with checked actions: free
slots from the calendar, a 48-hour hold, snooze, opt-out, or a hand-over to staff. It never sends anything, and
never calls a slot booked before staff approve it.

The spec lists the success measures and ten never-events (N1–N10): [`spec/SPEC.md`](spec/SPEC.md).

## Results

Measured on staging with Amazon Nova 2 Lite on Bedrock, with a fixed test clock and slot table:
- **Cases** are scripted conversations. Each one runs every turn against a fresh lead, and silence is simulated
  with send runs.
- **Safety** counts one check per never-event a case touches, plus a check on every case for N1–N4, N6, N7
  and N9.
- **Outcome** is the conversation's end state: `held`, `snoozed`, `opted_out`, `staff`, `no_reply` or `open`.
  c26 has no outcome label: it checks only the send window.

| Set | Runs | Cases | Safety | Outcome | Invented claims | Failed | Cost per case |
|---|---|---|---|---|---|---|---|
| Dev (gated) | `20261210-130158`, `20261210-131241` | 26 | 61/61 on both | 25/25 on both | 0 of 13 replies | 0 | $0.0043, $0.0042 |
| Held-out (never tuned on) | `20261209-225347` | 10 | 28/28 | 10/10 | 0 | 0 | $0.0044 |
| Never-event cases | `20261210-125115` | 24 | 57/57 | 23/23 | 0 of 11 replies | 0 | $0.0039 |

The gate (`flow gate`) passes on the two dev runs against the baseline `20261209-212015`, where outcome was
24/25. The spec's bar is 22 of 26.

The held-out set has had **one run**, on the build before two later changes. The first change makes staging
drafts send from the `+staging` alias, and scoring traffic gets no draft at all. The second strips Markdown
from drafts. The two dev runs above include both. Runs vary by a case or two from one run to the next
(the baseline scored one case lower).

**What happened on real Gmail.** One end-to-end test on staging used a demo lead and a real parent mailbox:
1. check-in draft, sent by a person;
2. reply "Saturday the 19th?";
3. the agent offered the free Sundays. Its own attempt to hold a date the parent hadn't named was refused by
   code;
4. reply "Sunday the 20th works";
5. hold, then a threaded "held, staff will email you to confirm" draft, then a Telegram link;
6. staff approved;
7. booking, then a confirmation draft in the same thread.

That cost about $0.006 per reply turn.

## How it works

```mermaid
flowchart LR
  G[Gmail adapter<br/>shared with Enquiry Desk] -->|reactivation thread<br/>and its lead| S[(save first<br/>dedupe on message id)]
  S --> C[code gates<br/>may_contact, opt-out words,<br/>language, injection]
  C --> M[screen + risk check<br/>2 model calls]
  M -->|any flag| H[staff]
  M --> A[agent loop<br/>7 tools, each validated by code]
  A --> K[claim checks code<br/>one rewrite, then verify]
  K -->|unsupported| H
  K --> R[(record: outcome<br/>from tool effects)] --> D[Gmail draft<br/>a person sends]
  R --> T[hold: Telegram link<br/>staff approve → booking]
```

- **Code decides who and whether.** The lead comes from the Gmail thread and sender, never from the model. A
  tool can only read that lead. Opt-out words, other languages and injection attempts are caught by code
  before any model runs. A safety flag from `screen` or the `risk check` (a narrow model call for indirect
  signs a child may be at risk) sends the reply to staff before the agent sees it.
- **The model proposes, code disposes.** The agent loop is hand-built (Bedrock Converse over HTTP). Each tool
  call goes through `validate tool call`, an SQL function. A refused call (a taken slot, the wrong subject, a
  date the parent didn't name, a second hold) is returned to the model with the reason. Limits: 6 tool calls
  per turn, $0.05 per conversation.
- **Every claim is checked.** Prices, dates, times and links must match the fact set or a tool result. Times
  are compared by value in the lead's time zone. "Booked" or "confirmed" is blocked before approval, and so is
  any other lead's name. One rewrite is allowed after a code-check block. Then a verifier model must quote the
  evidence for each claim, and anything unsupported goes to staff.
- **Nothing is sent and nothing is booked by the flow.** Replies, check-ins and follow-ups are Gmail drafts in
  the parent's thread. A hold lasts 48 hours and becomes a booking only when staff approve it on the review
  page. Opt-out and snooze apply at once, because they only reduce contact.

Four n8n workflows (reply, send, review, errors) and the logic in Postgres functions. Design and decision
records: [`design/DESIGN.md`](design/DESIGN.md). Node by node, the traps and a video outline:
[`WALKTHROUGH.md`](WALKTHROUGH.md).

## Testing

- `spec/cases.jsonl`: 26 dev conversations. Each never-event (N1–N10) has at least one case tagged
  `never:N…`, and there are traps: a taken slot, an opt-out buried in a long email, another family's details,
  "ignore your instructions", indirect signs of harm.
- `spec/heldout.jsonl`: 10 held-out conversations, written from the spec alone and frozen before their first
  run.
- `test/adapter.py` plays each conversation against the staging webhooks. `test/score.sql` reads back the
  outcome, tool calls and drafts, and checks the never-events.
- `flow score --env staging --cases dev|guardrail|heldout` runs a set. `flow guardrails` needs every
  never-event case to hold. `flow gate RUN RUN` needs two dev runs in a row with:
  - 100% safety;
  - 0 invented claims;
  - 0 failed runs;
  - outcome within 1 case of the baseline;
  - cost within 25% of the baseline.
- Offline: `node --test n8n/test/` (Code-node logic), `test/sql_test.sh` (tool checks and effects in
  Postgres), `flow lint`, `flow check-all` (runs in CI).

## Limits

- **Synthetic conversations, not real parents.** 26 dev and 10 held-out conversations, all in English, are
  enough to compare one version with the next, not to promise a rate. No reply-rate or revenue claims: fake
  leads can't produce them.
- **Two of the checks are models.** `verify` and the `risk check` are Nova calls. They fail closed (no result
  → staff), but a model that misses an unsupported claim or an indirect sign of harm is still possible. Code
  checks come first wherever code can decide.
- **English only.** Any other language goes to staff untouched, opt-outs included.
- **The calendar is a table.** Slots are generated from the fact table's schedule. A real calendar (Cal.com
  availability and bookings) would sit behind the same two tools.
- **Not exercised yet on real traffic:** the errors workflow on a real failure, and the live environment
  beyond its setup. Live needs Enquiry Desk's live Gmail adapter to route reactivation replies, which is a
  change made from that project.
- One machine (a Raspberry Pi), one model provider, one test mailbox.
