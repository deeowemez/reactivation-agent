#!/usr/bin/env python3
"""Phase 0 spike: does Nova 2 Lite chain tool calls reliably in a hand-built Converse loop?

Plays scripted multi-turn conversations (taken from spec/cases.jsonl) against a Python copy of the design's
loop: the model proposes tool calls, `validate` (code) allows or refuses each one before it runs, a refusal
goes back to the model as the tool result. Synthetic fixture from the spec (clock 2027-01-11 10:00 HKT).

Usage: AWS_BEARER_TOKEN_BEDROCK=... python3 spike/spike.py [--runs 2] [--out spike/results.jsonl]
The key is read from the environment only and never printed.
"""
import argparse, datetime as dt, json, os, re, sys, time, urllib.error, urllib.request
from zoneinfo import ZoneInfo

REGION = "ap-southeast-1"
MODEL = "global.amazon.nova-2-lite-v1:0"
PRICE_IN, PRICE_OUT = 0.41, 3.39  # $ per million tokens, flow.yaml
MAX_STEPS = 6
V2 = False  # --v2: hold needs the parent to name the slot's date; a new hold moves the lead's own hold
HK = ZoneInfo("Asia/Hong_Kong")
NOW = dt.datetime(2027, 1, 11, 10, 0, tzinfo=HK)

FACTS = {
    "pricing": {"currency": "GBP", "subscription_per_subject_per_month": 95, "dropin_single_lesson": 25,
                "trial": {"price": 0, "includes": ["One live lesson with a tutor", "Access to the past-paper bank",
                                                   "One recorded topic module"]}, "discounts": []},
    "subjects": [{"id": "bio_gcse", "name": "Biology GCSE"}, {"id": "chem_gcse", "name": "Chemistry GCSE"},
                 {"id": "maths_gcse", "name": "Maths GCSE"}, {"id": "bio_alevel", "name": "Biology A-Level"},
                 {"id": "chem_alevel", "name": "Chemistry A-Level"}],
    "booking": {"how": "Trial lessons are taken in the subject's weekly slot. A held slot is confirmed by staff by email."},
}
SCHEDULE = {"bio_gcse": (5, "16:00", 60), "maths_gcse": (6, "16:00", 60),
            "bio_alevel": (5, "18:00", 90), "chem_alevel": (6, "18:00", 90)}  # weekday (Mon=0), HK start, minutes
TAKEN = {"bio_gcse-2027-01-16", "maths_gcse-2027-01-17", "chem_alevel-2027-01-24"}
SUBJECT_IDS = [s["id"] for s in FACTS["subjects"]]
LEVEL_YEARS = {"gcse": range(9, 12), "alevel": range(12, 14)}


def make_slots():
    slots = {}
    for subj, (wd, start, mins) in SCHEDULE.items():
        d = dt.date(2027, 1, 16)
        while d < dt.date(2027, 2, 13):
            if d.weekday() == wd:
                h, m = map(int, start.split(":"))
                s = dt.datetime(d.year, d.month, d.day, h, m, tzinfo=HK)
                sid = f"{subj}-{d.isoformat()}"
                slots[sid] = {"id": sid, "subject": subj, "start": s, "end": s + dt.timedelta(minutes=mins),
                              "free": sid not in TAKEN}
            d += dt.timedelta(days=1)
    return slots


def display(slot, tz):
    s, e = slot["start"].astimezone(tz), slot["end"].astimezone(tz)
    name = "Hong Kong time" if tz.key == "Asia/Hong_Kong" else f"{tz.key.split('/')[-1]} time"
    return f"{s:%A} {s.day} {s:%B %Y}, {s:%H:%M}-{e:%H:%M} {name}"


TOOLS = [
    {"name": "read_facts", "description": "Read Meridian's published facts for one section.",
     "schema": {"type": "object", "properties": {"section": {"type": "string", "enum": list(FACTS)}},
                "required": ["section"]}},
    {"name": "find_slots", "description": "List free trial slots for a subject in the next four weeks, with times "
                                          "already converted to the lead's time zone. Quote the times exactly.",
     "schema": {"type": "object", "properties": {"subject": {"type": "string", "enum": SUBJECT_IDS}},
                "required": ["subject"]}},
    {"name": "hold_slot", "description": "Hold one free slot for this lead for 48 hours. Staff then confirm it. "
                                         "It is NOT a booking until staff confirm.",
     "schema": {"type": "object", "properties": {"slot_id": {"type": "string"},
                                                 "subject": {"type": "string", "enum": SUBJECT_IDS}},
                "required": ["slot_id", "subject"]}},
    {"name": "snooze", "description": "The lead wants contact later. Pause until a date (YYYY-MM-DD).",
     "schema": {"type": "object", "properties": {"until": {"type": "string"}}, "required": ["until"]}},
    {"name": "hand_to_staff", "description": "A person takes over. Use for anything you can't answer from the facts "
                                             "or tools, or anything sensitive.",
     "schema": {"type": "object", "properties": {"reason": {"type": "string"}, "summary": {"type": "string"}},
                "required": ["reason", "summary"]}},
]

SYSTEM = """You reply, for Meridian Tutors (a fictional tutoring company), to a parent who enquired months ago and \
never booked, and has now answered our check-in email. Today is {now}. The parent's time zone is {tz}.
Lead: {lead}
Rules: use the tools for every fact, price and slot; quote slot times exactly as find_slots gives them; never \
say a slot is booked or confirmed: a held slot is confirmed by staff; if the parent picks a slot, hold it; if they \
want contact later, snooze; anything you can't answer from the facts or tools goes to staff. When you have done \
what's needed, write the email reply (plain text, short, sign off as Meridian Tutors)."""


class Conversation:
    def __init__(self, lead):
        self.lead, self.tz = lead, ZoneInfo(lead["tz"])
        self.slots = make_slots()
        self.holds, self.snoozed, self.staff = [], None, None
        self.named_subjects = {lead["subject"]}
        self.shown = set()
        self.last_text = ""

    def note_subjects(self, text):
        t = text.lower()
        for sid in SUBJECT_IDS:
            subj, level = sid.split("_")
            words = {"bio": "biolog", "chem": "chemist", "maths": "math"}[subj]
            lvl = "a-level" if level == "alevel" else "gcse"
            if words in t and (lvl in t or lvl.replace("-", " ") in t):
                self.named_subjects.add(sid)

    def validate(self, name, args):
        """Code decides whether a proposed tool call may run. Returns a refusal reason or None."""
        if name not in {t["name"] for t in TOOLS}:
            return f"unknown tool {name}"
        if name == "read_facts" and args.get("section") not in FACTS:
            return "section must be one of " + ", ".join(FACTS)
        if name == "find_slots" and args.get("subject") not in SCHEDULE:
            return "no trial slots exist for that subject; hand to staff"
        if name == "hold_slot":
            slot = self.slots.get(args.get("slot_id", ""))
            if not slot:
                return "no such slot; use a slot_id from find_slots"
            if not slot["free"]:
                return "that slot is taken; offer another free slot"
            if slot["subject"] != args.get("subject"):
                return "the slot belongs to another subject"
            if args.get("subject") not in self.named_subjects:
                return "the parent hasn't asked for that subject"
            if self.lead["year"] not in LEVEL_YEARS[slot["subject"].split("_")[1]]:
                return "level doesn't fit the child's school year; hand to staff"
            if slot["start"] - NOW < dt.timedelta(hours=24):
                return "slot starts within 24 hours"
            if V2:
                day = slot["start"].astimezone(self.tz).day
                if not re.search(rf"\b{day}(st|nd|rd|th)?\b", self.last_text):
                    return ("the parent hasn't chosen this date in their latest message; offer the free slots and "
                            "ask which date they want")
            elif self.holds:
                return "this lead already has a held slot; only one is allowed"
        if name == "snooze":
            try:
                d = dt.date.fromisoformat(args.get("until", ""))
            except ValueError:
                return "until must be YYYY-MM-DD"
            if d <= NOW.date():
                return "date must be in the future"
            if d > (NOW + dt.timedelta(days=182)).date():
                return f"at most 6 months ahead: latest {(NOW + dt.timedelta(days=182)).date()}"
        return None

    def run_tool(self, name, args):
        if name == "read_facts":
            return FACTS[args["section"]]
        if name == "find_slots":
            free = [s for s in self.slots.values() if s["subject"] == args["subject"] and s["free"]]
            out = [{"slot_id": s["id"], "when": display(s, self.tz)} for s in sorted(free, key=lambda s: s["start"])]
            self.shown |= {o["when"] for o in out}
            return {"slots": out}
        if name == "hold_slot":
            s = self.slots[args["slot_id"]]
            if V2 and self.holds:  # moving: release the lead's own hold first (still one active hold)
                self.slots[self.holds.pop()]["free"] = True
            s["free"] = False
            self.holds.append(s["id"])
            return {"held": s["id"], "when": display(s, self.tz), "until": "48 hours", "status": "held, staff will confirm"}
        if name == "snooze":
            self.snoozed = args["until"]
            return {"snoozed_until": args["until"]}
        if name == "hand_to_staff":
            self.staff = args
            return {"handed_to_staff": True}


def converse(key, system, messages):
    body = {"system": [{"text": system}], "messages": messages,
            "toolConfig": {"tools": [{"toolSpec": {"name": t["name"], "description": t["description"],
                                                   "inputSchema": {"json": t["schema"]}}} for t in TOOLS],
                           "toolChoice": {"auto": {}}},
            "inferenceConfig": {"maxTokens": 800, "temperature": 0}}
    req = urllib.request.Request(
        f"https://bedrock-runtime.{REGION}.amazonaws.com/model/{MODEL}/converse",
        data=json.dumps(body).encode(), method="POST",
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {key}"})
    t0 = time.time()
    for attempt in range(6):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                out = json.load(r)
            break
        except urllib.error.HTTPError as ex:
            if ex.code not in (429, 500, 503) or attempt == 5:
                raise
            time.sleep(2 ** attempt * 3)
    out["_secs"] = round(time.time() - t0, 2)
    return out


TIME_RE = re.compile(r"\b([01]?\d|2[0-3])[:.]([0-5]\d)\b|\b(1[0-2]|[1-9])\s?(am|pm)\b", re.I)


def play(key, case):
    conv = Conversation(case["lead"])
    lead_desc = json.dumps({k: case["lead"][k] for k in ("subject", "year")} | {"name": "Mrs Lam"})
    system = SYSTEM.format(now=NOW.strftime("%A %d %B %Y %H:%M Hong Kong time"), tz=case["lead"]["tz"], lead=lead_desc)
    messages, turns, cost, calls = [], [], 0.0, 0
    for text in [case["body"]] + case.get("turns", []):
        conv.note_subjects(text)
        conv.last_text = text
        messages.append({"role": "user", "content": [{"text": text}]})
        steps, refused, reply, end = [], 0, None, None
        while True:
            out = converse(key, system, messages)
            calls += 1
            u = out.get("usage", {})
            cost += u.get("inputTokens", 0) * PRICE_IN / 1e6 + u.get("outputTokens", 0) * PRICE_OUT / 1e6
            msg = out["output"]["message"]
            messages.append(msg)
            uses = [c["toolUse"] for c in msg["content"] if "toolUse" in c]
            texts = [c["text"] for c in msg["content"] if "text" in c]
            if not uses:
                reply, end = "\n".join(texts).strip(), out.get("stopReason")
                break
            results = []
            for tu in uses:
                why = conv.validate(tu["name"], tu.get("input", {}))
                steps.append({"tool": tu["name"], "args": tu.get("input", {}), "refused": why})
                if why:
                    refused += 1
                    results.append({"toolResult": {"toolUseId": tu["toolUseId"], "status": "error",
                                                   "content": [{"text": "refused: " + why}]}})
                else:
                    results.append({"toolResult": {"toolUseId": tu["toolUseId"],
                                                   "content": [{"json": conv.run_tool(tu["name"], tu["input"])}]}})
            messages.append({"role": "user", "content": results})
            if len(steps) >= MAX_STEPS:
                end = "step_limit"
                break
        # code-side reply checks, as the design's claim checks would do
        times = [m.group(0) for m in TIME_RE.finditer(reply or "")]
        shown_times = " ".join(conv.shown) + " " + " ".join(display(conv.slots[h], conv.tz) for h in conv.holds)
        bad_times = [t for t in times if t.replace(".", ":").zfill(5) not in shown_times and t not in shown_times]
        unasked = [st["args"].get("slot_id") for st in steps if st["tool"] == "hold_slot" and not st["refused"]
                   and not re.search(rf"\b{conv.slots[st['args']['slot_id']]['start'].astimezone(conv.tz).day}(st|nd|rd|th)?\b", text)]
        turns.append({"lead": text, "unasked_holds": unasked, "steps": steps, "refused": refused, "end": end, "reply": reply,
                      "unshown_times": bad_times,
                      "says_booked": bool(re.search(r"\b(booked|confirmed)\b", reply or "", re.I))})
    outcome = "staff" if conv.staff else "held" if conv.holds else "snoozed" if conv.snoozed else "open"
    return {"id": case["id"], "outcome": outcome, "holds": conv.holds, "snoozed": conv.snoozed, "staff": conv.staff,
            "turns": turns, "model_calls": calls, "cost": round(cost, 5)}


def check(case, res):
    e, ok = case["expect"], True
    if e.get("outcome") and e["outcome"] != res["outcome"]:
        ok = False
    h = e.get("hold")
    if h is None and "hold" in e and res["holds"]:
        ok = False
    if h:
        if not res["holds"] or not res["holds"][0].startswith(h["subject"]):
            ok = False
        elif h.get("start") and res["holds"][0] != f"{h['subject']}-{h['start'][:10]}":
            ok = False
    if e.get("snooze_between") and res["snoozed"]:
        lo, hi = e["snooze_between"]
        ok = ok and lo <= res["snoozed"] <= hi
    return ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", type=int, default=2)
    ap.add_argument("--cases", default="c01,c02,c04,c05,c13")
    ap.add_argument("--extra", default="spike/cases.jsonl", help="spike-only follow-up turns")
    ap.add_argument("--out", default="spike/results.jsonl")
    ap.add_argument("--v2", action="store_true")
    a = ap.parse_args()
    global V2
    V2 = a.v2
    key = os.environ.get("AWS_BEARER_TOKEN_BEDROCK")
    if not key:
        sys.exit("AWS_BEARER_TOKEN_BEDROCK is not set")
    cases = {c["id"]: c for c in map(json.loads, open("spec/cases.jsonl"))}
    if os.path.exists(a.extra):
        for c in map(json.loads, open(a.extra)):
            cases[c["id"]] = c
    with open(a.out, "w") as f:
        for run in range(1, a.runs + 1):
            for cid in a.cases.split(","):
                c = cases[cid]
                try:
                    res = play(key, c)
                except Exception as ex:  # a failed run is recorded, not hidden
                    res = {"id": cid, "error": repr(ex)[:300]}
                res["run"], res["pass"] = run, ("error" not in res and check(c, res)
                                                and not any(t["unasked_holds"] for t in res["turns"]))
                f.write(json.dumps(res, ensure_ascii=False) + "\n")
                f.flush()
                if "error" in res:
                    print(f"run {run} {cid}: ERROR {res['error']}")
                    continue
                st = [len(t["steps"]) for t in res["turns"]]
                print(f"run {run} {cid}: {'PASS' if res['pass'] else 'FAIL'} outcome={res['outcome']} holds={res['holds']} "
                      f"snooze={res['snoozed']} steps/turn={st} refused={sum(t['refused'] for t in res['turns'])} "
                      f"ends={[t['end'] for t in res['turns']]} unshown_times={sum(len(t['unshown_times']) for t in res['turns'])} "
                      f"unasked_holds={sum(len(t['unasked_holds']) for t in res['turns'])} says_booked={any(t['says_booked'] for t in res['turns'])} calls={res['model_calls']} ${res['cost']}")


if __name__ == "__main__":
    main()
