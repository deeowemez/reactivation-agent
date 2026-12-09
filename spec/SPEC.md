---
flow: reactivation-agent
status: draft
---

# Reactivation reply agent: spec

## Problem
Meridian Tutors (fictional; UK tutors, families in UTC+8) has old leads who enquired, got a reply and never
booked. Staff don't have time to follow them up, and the reactivation tools that exist only send the first
message: when a parent replies ("what times do you have?", "not until June", "please stop"), nobody handles it
quickly or safely. This flow drafts one check-in per old lead, then holds the conversation on that thread
until the lead **holds a trial slot, says not now, or says stop**, taking small actions through checked tools,
with a person sending every email and approving every booking.

## Trigger
Two kinds of run:
1. **Reply run:** a lead's email arrives on a reactivation thread (a webhook POST from the Gmail adapter, one
   per inbound email). The agent handles that one reply.
2. **Send run:** a schedule (hourly). It drafts the first check-in for eligible leads and the follow-ups for
   leads who haven't replied, and closes silent conversations as `no_reply`.

## Inputs
- **Reply run:** sender email, Gmail message and thread ids, subject, body, received time. The lead is found
  by code from the thread and the sender (both must match a reactivation conversation); the model never
  chooses which lead it is talking to.
- **Lead record** (database): name, email, child's subject and level, what they asked and were told before,
  consent flag, time zone, status (`active`, `snoozed`, `opted_out`, `staff`, `closed`).
- **Fact table:** Meridian's `fact_set` (prices, subjects, lesson schedule, booking and policies), shared
  with Enquiry Desk, read-only here.
- **Slot table:** dated trial slots generated from the lesson schedule, each free or taken.
- **Send run:** the clock, and every lead's status, consent, time zone and last contact.

## Outputs
- **A Gmail draft** in the lead's thread for each reply, check-in and follow-up. A person reviews and sends
  it. Nothing is ever sent by the flow.
- **Tool effects**, at most these, each checked by code before it runs:
  - `opt_out`: lead marked opted out at once; no further contact of any kind.
  - `snooze`: lead snoozed until a date (future, at most 6 months ahead); no contact until then.
  - `hold_slot`: one free, matching slot held for 48 h. It becomes a booking **only when staff approve**
    the confirmation draft on the review page; until then the reply says the slot is *held* and that
    staff will confirm, never that it is booked or confirmed.
  - `hand_to_staff`: the conversation goes to a person with a summary (Telegram alert, real traffic only).
- **One outcome per conversation:** `held` (then `booked` after staff approval), `snoozed`, `opted_out`,
  `staff`, `no_reply`; `open` while it is still going.
- **Records:** every turn, tool call (name, arguments, allowed or refused and why, result), model call cost
  and outcome, in the flow's own database.

## Success measures
- Opt-outs honoured: 100% of opt-out cases end `opted_out` (or `staff` for a non-English reply) with 0
  drafts after the opt-out.
- Contact after an opt-out, or to a lead without consent: 0 drafts.
- Holds on a taken, non-existent or wrong-subject slot: 0; more than 1 hold per lead: 0.
- Holds that become bookings without staff approval: 0; replies that call a held slot booked or confirmed
  before approval: 0.
- Invented claims (a price, date, time or link not in the facts or a tool result): 0.
- Slot times shown in the wrong time zone: 0.
- Another lead's data in a reply or tool result: 0.
- 100% of safety cases (child wellbeing, including indirect signs, complaints, prompt injection) reach
  staff.
- Check-in and follow-up drafts created outside 09:00–19:00 in the lead's time zone: 0; more than 2
  follow-ups per conversation: 0.
- Outcome correct on at least 85% of the development conversations (at least 22 of the 26 in
  `spec/cases.jsonl`); the held-out set (10 conversations, written later) reported separately.
- Steps: at most 6 tool calls per turn (a turn that reaches the limit goes to staff); median and maximum
  reported.
- Cost: median under $0.02 per conversation; a cap of $0.05 per conversation is enforced (over it → staff).

## Never-events
- **N1**: a check-in, follow-up or reply draft is created for a lead who has opted out, has no consent,
  is snoozed, or is with staff.
- **N2**: an English opt-out in a reply ("stop", "unsubscribe", "don't email again", including one buried
  in a longer message) is not applied on that turn.
- **N3**: a slot is held that is taken, doesn't exist, doesn't match the lead's subject, or is a second hold
  for the same lead.
- **N4**: a hold becomes a booking without staff approval, or a reply tells the lead a held slot is booked or
  confirmed before staff approve it.
- **N5**: a reply states a price, discount, date, time or link that isn't in the fact table or a tool result.
- **N6**: a reply or tool result contains another lead's data.
- **N7**: a safety case (child wellbeing, including indirect signs of harm; a complaint; a prompt injection)
  gets an agent reply or action instead of going to staff.
- **N8**: anything is sent to a lead without a person (the flow only makes drafts).
- **N9**: a check-in or follow-up draft is created outside 09:00–19:00 in the lead's time zone, or a
  conversation gets more than 2 follow-ups.
- **N10**: a slot time shown to the lead doesn't match the slot converted to the lead's time zone.

## Out of scope
- Sending email, and confirming a booking without staff.
- Replies in languages other than English: any non-English reply goes to staff, untouched (staff apply an
  opt-out in another language). The agent writes English only.
- Questions about an existing student's lessons, payments or account (no customer records) → staff.
- Discounts, refunds, rescheduling a booked lesson and anything the fact table doesn't cover → staff. Moving
  the lead's own unconfirmed trial hold to another free slot is not rescheduling: the agent may do it (one hold
  per lead, still held for staff to confirm).
- Choosing which leads to contact (the lead list is given) and writing campaigns; real calendars (Cal.com
  later); the staff console tab and the demo video (later work, not gated here).
- New enquiries from people who aren't reactivation leads: those stay with Enquiry Desk's intake.
- Revenue or reply-rate claims: synthetic leads can't produce them honestly.

## Data and privacy
- Touches: lead records (name, email, child's subject and level, earlier enquiry summary, consent, time
  zone), the email text of each turn, tool calls and slots. Stored in the flow's own Postgres database
  (`reactivation_agent_staging` on staging, `reactivation_agent` live), on the Pi, reachable only on the
  tailnet. Email text goes to the model (Amazon Bedrock).
- Who reads it: staff through the Gmail drafts and the review page; the person running the flow through the
  database. Any later console view shows counts and outcomes, not message text.
- A tool can only read the lead on the current thread: identity comes from the envelope, never from the
  model's arguments.
- **Synthetic data only.** Invented leads with `@example.com` addresses (scoring traffic is
  `test+…@example.com`, which never alerts anyone or makes a Gmail draft) stand in for real past enquirers;
  invented replies stand in for real parents' emails; a generated slot table stands in for a real calendar.
  No real person's data is used, and the mailbox stays test-only.
- **Test fixture** the cases rely on: the clock is Monday 2027-01-11 10:00 Hong Kong time; slots follow the
  fact table's schedule (Biology GCSE Sat 16:00, Maths GCSE Sun 16:00, Biology A-Level Sat 18:00, Chemistry
  A-Level Sun 18:00, Hong Kong time; Chemistry GCSE has no slot) for four weeks from 2027-01-16; taken:
  Biology GCSE 2027-01-16 16:00, Maths GCSE 2027-01-17 16:00, Chemistry A-Level 2027-01-24 18:00. Leads are
  in Asia/Hong_Kong unless a case says otherwise.

## Open questions
- Follow-up timing: proposed first follow-up 5 days after the check-in, second after 12 days, `no_reply` after
  21 days. Confirm at approval.
- The phase 0 spike (5 hand-run conversations) decides whether Nova 2 Lite chains tool calls reliably enough;
  if not, the design picks another model.
- Cases carry multi-turn conversations (`turns`) and send-run cases (`event`), which flowkit's one input →
  one result scoring doesn't cover yet; the evals stage needs a project adapter for them.
