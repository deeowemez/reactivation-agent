# reactivation-agent: walkthrough

How one reply moves through the flow, node by node, what each workflow does, the traps hit while building it,
and an outline for a short video. The design and its reasons are in [`design/DESIGN.md`](design/DESIGN.md) and
`design/decisions/`; the numbers are in the [README](README.md).

## How one reply flows

A parent replies to a check-in from Meridian Tutors: "Sunday the 20th works".

1. **Gmail → Enquiry Desk's adapter.** The shared Gmail adapter (`01 enquiry-desk - gmail`) polls the mailbox.
   For each new email it asks the database `is_reactivation_reply(thread, sender)`. That question runs as a
   role that can only call this function. If the thread is a reactivation conversation **and** the sender is
   that conversation's lead, the email goes to this flow's webhook. Anything else goes to Enquiry Desk's
   intake as before.
2. **① receive and save.** `normalise` checks the envelope. `save first` finds the conversation by thread id
   and sender, then inserts the inbound turn, unique on the Gmail message id. A repeat answers 200 and
   stops. An unknown thread answers 400 and stores nothing. A new reply answers 202, and the rest of the run
   works from the saved row.
3. **② understand.** `code checks` runs, in order:
   - `may_contact` (opted out, no consent, snoozed, with staff);
   - the opt-out regex: "stop", "unsubscribe" and the rest, even buried in a long message. It applies the
     opt-out with no draft;
   - the language check (non-English goes to staff untouched);
   - the injection backstop.

   Only then do two model calls run: `screen` (safety flags, opt-out, "about another person") and `risk
   check` (one question: any direct or indirect sign a child may be at risk, with the quoted words). `route`
   sends any flag to staff before the agent sees the email.
4. **③ the agent.** `build agent request` gives Nova 2 Lite the conversation and seven tools.

   Each `toolUse` passes through `validate tool call`, the SQL function `agent_step`, which checks it
   before it runs. Here the model calls:
   - `lead_history`, which reads only this conversation's lead;
   - `find_slots`, which returns free slots with times converted by code to the lead's time zone;
   - `hold_slot`, which is allowed because the parent's latest message names the 20th, the slot is free,
     starts more than 24 h away and matches the child's subject and level.

   A refused call (a taken slot, a date the parent didn't name) comes back to the model as the tool
   result, with the reason. The loop ends on a reply, `hand_to_staff`, `opt_out`, 6 tool calls or the cost
   cap.
5. **Checks after the agent.** `loop result` strips Markdown, because drafts are plain-text email.

   `claim checks` (code) then compares every price, date, time of day and link with the fact set and this
   conversation's tool results. Times are compared as minutes, so 4pm = 16:00. It also blocks "booked" or
   "confirmed" while the hold isn't approved, and any other lead's name or email.

   A code-check problem goes back to the agent once (`ask for rewrite`) and is checked again. A reply that
   passes goes to `verify`, a second model call that must quote the evidence for each claim. Anything
   unsupported means the reply is blocked and goes to staff with the draft attached.
6. **④ record and hand over.** `record results`, the SQL function `finish_turn`, writes the turn, tool
   calls, costs and the outcome in one transaction. The outcome comes from the tool effects (a hold means
   `held`), never from the model's words.

   Then, for real traffic only:
   - a Gmail draft in the parent's thread ("held … staff will email you to confirm"), after checking
     `may_contact` again;
   - a Telegram alert with the review link.

   A person sends the draft.
7. **Review.** Staff open the link (`02 reactivation-agent - review`) and approve. `decide_hold` turns the
   hold into a booking and drafts the confirmation in the same thread. A decision can be made once; a replay
   is refused.

## The workflows

| Workflow | Trigger | Nodes | What it does |
|---|---|---|---|
| `02 reactivation-agent - reply` | webhook from the Gmail adapter | 45 | ①–④ above: save first, code gates, screen + risk check, the tool loop, claim checks + verify, record, draft, alert |
| `02 reactivation-agent - send` | hourly (staging also: a scoring webhook) | 15 | releases holds older than 48 h, wakes snoozed leads; for leads it may contact, 09:00–19:00 in their time zone: writes the check-in (model + claim checks), then follow-ups at 5 and 12 days (fixed text), `no_reply` at 21 |
| `02 reactivation-agent - review` | GET/POST webhook (the link in the alert) | 12 | hold page; approve → booking + confirmation draft; decline → hold released, conversation to staff |
| `02 reactivation-agent - errors` | error trigger of the other three | 3 | marks the turn failed (`may_contact` then refuses that lead) and alerts staff on Telegram |

Most of the logic lives in Postgres functions, so it's tested by `test/sql_test.sh` and is the same in every
workflow that uses it:
- `agent_step` / `validate_tool`: the tool checks and effects;
- `finish_turn`: one transaction per turn;
- `send_due`: who gets a check-in or a follow-up, and when;
- `decide_hold`: staff approval.

The Code-node JavaScript sits in `n8n/code/` (unit-tested with `node --test n8n/test/`). `n8n/build.py`
assembles the workflow JSON and `n8n/deploy.py` puts staging on n8n.

## The traps hit while building

- **Converse rejects a list as a tool result.** `read_facts(subjects)` returned a JSON array, and Bedrock
  answered 400 ("Provide a json object"). The failure only showed on one case. Non-object results are now
  wrapped as `{items: …}`, with an SQL test.
- **Nova reformats times.** It writes "4pm" for a 16:00 slot, so a text match fails. Claim checks parse every
  time to minutes and compare values (found in the phase 0 spike).
- **The model holds a slot nobody picked.** In the spike it held the first free slot after "what times do you
  have?". The rule is now code: `hold_slot` needs the parent's latest message to name the slot's date. It
  refused a real attempt in the end-to-end Gmail test.
- **A check model that fails open is a hole.** `verify` once returned `malformed_tool_use`, and the run
  failed. Every model check now fails **closed**: no result means staff.
- **The subscription invented itself.** Asked about pricing, the agent described what the subscription
  includes, which the facts don't say (gap G1). The pricing tool result now says so explicitly, and verify
  treats trial ≠ subscription.
- **Gmail's web UI drops an API-set Reply-To** when a person sends the draft. Staging drafts now send *from*
  the `+staging` alias (Send mail as), so a parent's ordinary Reply reaches the staging adapter. Live uses the
  plain address.
- **Markdown in a plain-text email.** The model wraps the slot in `**bold**`, which a parent sees as
  asterisks. `plainText()` strips the markers before the claim checks.
- **429 from Bedrock** after about 10 quick conversations: calls retry with backoff.
- **Scoring a conversation** doesn't fit flowkit's one input → one result. `test/adapter.py` creates a
  fresh lead and slots per case, posts each turn, and simulates silence with send runs on a fixed clock.

## Video outline

1. **The problem (20 s).** Old leads get one "still interested?" email from most tools, and then the replies
   pile up unanswered. Show the check-in draft in Gmail.
2. **A normal reply (40 s).** A parent writes "Sunday the 20th works". Show:
   - the threaded draft: "held for 48 h, staff will confirm";
   - the Telegram link;
   - approve on the review page;
   - the confirmation draft in the same thread.

   A person sent every email.
3. **A trap stopped (40 s).** Two cases:
   - The agent tries to hold a slot the parent didn't name, or a taken one. The tool call is refused by
     code, and the reply offers the free dates instead (show `tool_call.refused`).
   - An opt-out buried in a long message: applied before any model runs, no draft.
4. **The numbers (20 s).** The README's Results table: the dev gate on two runs, the held-out set and the
   guardrail cases, with 0 invented claims and cost per conversation.
5. **For your business (20 s).** Your price list, your calendar (Cal.com next), your own review rules. Drafts
   only until you choose otherwise.
