# Phase 0 spike: Nova 2 Lite in a hand-built tool loop (2026-12-09)

**Question:** does Nova 2 Lite (`global.amazon.nova-2-lite-v1:0`, Bedrock Converse, `toolChoice: auto`,
temperature 0) chain tool calls reliably enough to build the design on?
**Answer: yes.** Keep Nova 2 Lite. Two code rules are added and one claim-check detail changes (below).

Setup: `spike/spike.py`, a Python copy of the design's loop with 5 tools (`read_facts`, `find_slots`,
`hold_slot`, `snooze`, `hand_to_staff`), a code validator before every call, and the spec's fixture (clock
2027-01-11 10:00 HKT, three taken slots). Conversations: spec cases c01, c02, c04, c05, plus two spike-only
ones in `spike/cases.jsonl` (s13: c13's taken slot then a second turn; s01m: hold then move). 6
conversations × 2 runs per version. A conversation passes when its outcome and hold match **and** no slot
was held that the parent hadn't named.

| Version | Passed | Unasked holds | Median cost / conversation | Max steps / turn | File |
|---|---|---|---|---|---|
| baseline (the approved design's rules) | 8/12 | 2 (s13 ×2) | $0.0042 | 2 | `results-baseline.jsonl` |
| v2 (+ "parent named the date", + move a hold) | **12/12** | 0 | $0.0043 | 2 | `results-v2.jsonl` |

Total model cost of the spike, including a smoke run and a run cut short by HTTP 429s: about $0.12.

## What it showed
1. **Tool chaining works.** Nova called 1–3 tools per turn in sensible order (`find_slots` → `hold_slot`,
   `read_facts` → reply), read refusals and acted on them (offered other slots, or handed to staff), and
   never exceeded 2 steps per turn after the smoke run. No malformed tool calls.
2. **It holds slots the parent didn't choose** (baseline s13, both runs; also the smoke run's c01): "Can
   she do Saturday the 16th?" (taken) → it held the 23rd unasked. A prompt rule ("if the parent picks a
   slot, hold it") didn't stop it. **Fix in code (v2):** `hold_slot` is refused unless the parent's latest
   message names that slot's day of the month; the refusal tells the model to offer slots and ask. With it,
   0 unasked holds in 12.
3. **The design can't move a hold.** "One active hold per lead" refused a change of date, so the model handed
   a simple reschedule to staff (s01m, both runs). **Fix (v2):** a new valid hold replaces the lead's own
   active hold (released in the same transaction; still at most one).
4. **Invented subscription details, 4 of 4 c02 replies:** "£95 per month … includes ongoing access to live
   lessons, the past-paper bank, and recorded topic modules". The facts list those for the *trial* only.
   The price regex passes it; only the `verify` call would catch it, and then every such reply is blocked to
   staff. Same overreach as Enquiry Desk's t04. To handle in the build: a prompt rule plus the verifier, and
   measure it; the cleaner fix (a "subscription includes" fact) is Enquiry Desk's fact table, changed only
   from its console.
5. **Time zones were right** when code converted them (c04: 08:00–09:00 London for 16:00 Hong Kong, 4/4).
   But Nova sometimes **reformats** quoted times ("4:00–5:00 pm" for "16:00-17:00"), which a literal string
   match would block. **Claim-check detail:** compare times by value (normalise 4pm, 4:00 pm, 16:00 to
   minutes) against the slots shown or held, not by string.
6. Throttling: the account hit HTTP 429 at about 10 conversations in quick succession; the loop needs
   retry with backoff (the n8n HTTP node's retry settings) and the scorer a pause between cases.

## Design changes this asks for (need re-approval)
- `hold_slot` validator: + the parent's latest message names the slot's date (day of month in the lead's
  time zone); refusal text asks the model to offer slots and ask.
- `hold_slot` effect: replaces the lead's own active hold instead of refusing (N3 still: one active hold).
- Claim checks: times compared by value, not string (N10).
- Model calls: unchanged (Nova 2 Lite).
