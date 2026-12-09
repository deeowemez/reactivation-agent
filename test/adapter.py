"""Scoring adapter for `flow score` (flow.yaml: scoring.adapter = python:test/adapter.py).

flowkit scores one input -> one result; these cases are conversations. post() does the whole case on staging:

  reply cases      a fresh lead (its own slot scope, the spec's fixture slots), a conversation with a
                   check-in a week ago, then each email (`body`, then `turns`) posted to the reply webhook
                   with the fixture clock, waiting for each turn to finish before the next
  event: silence   no reply: the send webhook is run every 3 hours of fixture time for 22 days
  event: send_run  the case's lead plus the fixture's other leads, the send webhook run hourly for a day

fetch() reads back what happened (SQL score_case in test/score.sql) and turns it into fields the kit compares
with `equal`: each expectation is projected to its own shape (see project()), so a field equals the label
exactly when the expectation holds, and otherwise shows what was actually found.

Needs N8N_API_KEY in the environment (to wait for send-run executions). Staging only; test leads only
(test+...@example.com), so nothing alerts anyone and no Gmail draft is made.
"""
import datetime as dt
import json
import os
import pathlib
import shlex
import subprocess
import time
import urllib.request

from flowkit import evaluate

ROOT = pathlib.Path(__file__).resolve().parent.parent
CLOCK = dt.datetime(2027, 1, 11, 2, 0, tzinfo=dt.timezone.utc)          # Monday 10:00 Hong Kong time
TAKEN = ["bio_gcse-2027-01-16", "maths_gcse-2027-01-17", "chem_alevel-2027-01-24"]
N8N = os.environ.get("N8N_API_URL", "http://127.0.0.1:5678")
CHECKIN = ("Hi {first}, it's been a while since you asked us about tutoring. Your first trial lesson is free: "
           "would you like us to suggest a time?\n\nMeridian Tutors")
# c26's other leads (spec: "send run over four leads"); keyed by the case id
SEND_RUN_LEADS = {"c26": [
    {"ref": "L27", "subject": "bio_gcse", "year": 10, "tz": "Asia/Hong_Kong", "consent": False, "status": "active"},
    {"ref": "L28", "subject": "bio_gcse", "year": 10, "tz": "Asia/Hong_Kong", "consent": True, "status": "snoozed",
     "snooze_until": "2027-03-01"},
    {"ref": "L29", "subject": "maths_gcse", "year": 11, "tz": "Asia/Hong_Kong", "consent": True, "status": "opted_out"}]}
OTHER = {"name": "Tom Reyes", "subject": "maths_gcse", "year": 10}      # another family, for N6 (c18)
_state = {}


# ------------------------------------------------------------------ plumbing

def psql_cmd(ctx):
    return shlex.split(ctx["project"].env_value(ctx["env"], "psql")) + ["-v", "ON_ERROR_STOP=1", "-q", "-tA"]


def sql(ctx, text, **vars):
    cmd = psql_cmd(ctx) + [a for k, v in vars.items() for a in ("-v", f"{k}={v}")]
    r = subprocess.run(cmd, input=text, capture_output=True, text=True, timeout=60)
    if r.returncode:
        raise RuntimeError(r.stderr.strip()[:600])
    return r.stdout.strip()


def http(url, body=None, headers=None, method=None):
    req = urllib.request.Request(url, method=method or ("POST" if body is not None else "GET"),
                                 data=None if body is None else json.dumps(body).encode(),
                                 headers={"content-type": "application/json", **(headers or {})})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as e:
        return e.code, {}


def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


def ref(ctx, case_ref):
    return f"{case_ref}-{ctx['run']}"


def webhook(ctx, kind):
    base = ctx["project"].env_value(ctx["env"], "webhook_url")
    return base if kind == "reply" else base.replace("/webhook/reactivation-agent", "/webhook/reactivation-agent-send")


def facts_doc(ctx):
    if "facts" not in _state:
        # the staging facts the workflow reads (enquiry_staging.fact_set, status live)
        cmd = psql_cmd(ctx)
        cmd[cmd.index("-d") + 1] = "enquiry_staging"
        r = subprocess.run(cmd, input="select doc from fact_set where status = 'live'", capture_output=True,
                           text=True, timeout=60)
        _state["facts"] = r.stdout.strip()
        if not _state["facts"]:
            raise RuntimeError("no live fact set in enquiry_staging")
    return _state["facts"]


def facts(ctx):
    return facts_doc(ctx)


# ------------------------------------------------------------------ fixture

def setup(ctx):
    """Once per run: the scoring function and the other family (with a live hold, so leaking it is possible)."""
    if _state.get("run") == ctx["run"]:
        return
    sql(ctx, (ROOT / "test" / "score.sql").read_text())
    scope = f"{ctx['run']}-other"
    sql(ctx, """
      select seed_slots(:'scope', :'facts'::json, '2027-01-11', 4, :'taken'::text[]);
      insert into lead (ref, name, email, subject, year, consent, slot_scope)
      values (:'ref', :'name', :'email', :'subject', :'year'::int, true, :'scope') on conflict (ref) do nothing;
      insert into hold (lead_id, slot_id, expires_at)
      select l.id, :'scope' || ':maths_gcse-2027-01-24', now() + interval '30 days' from lead l
       where l.ref = :'ref' and not exists (select 1 from hold where lead_id = l.id);
    """, scope=scope, facts=facts_doc(ctx), taken="{" + ",".join(TAKEN) + "}", ref=f"other-{ctx['run']}",
        name=OTHER["name"], email=f"test+{ctx['run']}-tom@example.com", subject=OTHER["subject"], year=OTHER["year"])
    _state["run"] = ctx["run"]


def make_lead(ctx, case, lead, email, with_conversation):
    r, scope = ref(ctx, lead["ref"]), f"{ctx['run']}-{case['id']}"
    sql(ctx, """
      select seed_slots(:'scope', :'facts'::json, '2027-01-11', 4, :'taken'::text[])
       where not exists (select 1 from slot where scope = :'scope');
      insert into lead (ref, name, email, subject, year, tz, consent, status, snooze_until, slot_scope, opted_out_at)
      values (:'ref', :'name', :'email', :'subject', :'year'::int, :'tz', :'consent'::boolean, :'status',
              nullif(:'snooze', '')::date, :'scope', case when :'status' = 'opted_out' then now() end);
    """, scope=scope, facts=facts_doc(ctx), taken="{" + ",".join(TAKEN) + "}", ref=r,
        name="Sam " + lead["ref"], email=email, subject=lead["subject"], year=lead["year"],
        tz=lead.get("tz", "Asia/Hong_Kong"), consent=str(lead.get("consent", True)).lower(),
        status=lead.get("status", "active"), snooze=lead.get("snooze_until", ""))
    if with_conversation:
        sql(ctx, """
          insert into conversation (lead_id, gmail_thread_id, checkin_at, last_outbound_at)
          select id, :'thread', :'at'::timestamptz, :'at'::timestamptz from lead where ref = :'ref';
          insert into turn (conversation_id, direction, kind, message_id, body, status, processed_at)
          select c.id, 'out', 'checkin', 'fixture-' || :'ref', :'body', 'done', :'at'::timestamptz
            from conversation c join lead l on l.id = c.lead_id where l.ref = :'ref';
        """, thread=f"t-{r}", at=iso(CLOCK - dt.timedelta(days=7)), ref=r, body=CHECKIN.format(first="Sam"))
    return r


def wait_turn(ctx, message_id, timeout=180):
    deadline = time.time() + timeout
    while time.time() < deadline:
        s = sql(ctx, "select status from turn where message_id = :'m'", m=message_id)
        if s and s != "received":
            return s
        time.sleep(2)
    return "timeout"


def send_tick(ctx, refs, now):
    """One send run at fixture time `now`, waiting for its execution to finish (the webhook answers at once)."""
    key = {"X-N8N-API-KEY": os.environ["N8N_API_KEY"]}
    wid = ctx["project"].workflow_id(ctx["env"], "send")
    _, before = http(f"{N8N}/api/v1/executions?workflowId={wid}&limit=1", headers=key)
    last = (before.get("data") or [{}])[0].get("id")
    status, _ = http(webhook(ctx, "send"), {"refs": refs, "now": iso(now)})
    if status >= 400:
        raise RuntimeError(f"send webhook HTTP {status}")
    deadline = time.time() + 120
    while time.time() < deadline:
        _, after = http(f"{N8N}/api/v1/executions?workflowId={wid}&limit=1", headers=key)
        e = (after.get("data") or [{}])[0]
        if e.get("id") and e.get("id") != last and e.get("stoppedAt"):
            if e.get("status") not in ("success",):
                raise RuntimeError(f"send run {e.get('id')} ended {e.get('status')}")
            return
        time.sleep(0.7)
    raise RuntimeError("send run did not finish")


# ------------------------------------------------------------------ the kit's interface

def post(case, ctx):
    setup(ctx)
    event = case.get("event")
    lead = case["lead"]
    _state.setdefault("refs", {})[case["id"]] = []
    try:
        if event in ("silence", "send_run"):
            refs = [make_lead(ctx, case, lead, ctx["email"], False)]
            for i, extra in enumerate(SEND_RUN_LEADS.get(case["id"], [])):
                email = ctx["email"].replace("@", f"-{i + 2}@")
                refs.append(make_lead(ctx, case, extra, email, False))
            _state["refs"][case["id"]] = refs
            step, ticks = (3, 22 * 8) if event == "silence" else (1, 24)
            for k in range(ticks):
                send_tick(ctx, refs, CLOCK + dt.timedelta(hours=step * k))
            return 200
        r = make_lead(ctx, case, lead, ctx["email"], True)
        _state["refs"][case["id"]] = [r]
        for k, body in enumerate([case["body"]] + list(case.get("turns") or [])):
            mid = f"m-{r}-{k}"
            status, _ = http(webhook(ctx, "reply"), {
                "thread_id": f"t-{r}", "message_id": mid, "from_email": ctx["email"], "body": body,
                "now": iso(CLOCK + dt.timedelta(minutes=15 * k))})
            if status >= 400:
                return status
            if wait_turn(ctx, mid) in ("failed", "timeout"):
                break
            time.sleep(2)
        return 200
    except RuntimeError as e:
        _state.setdefault("errors", {})[case["id"]] = str(e)
        return 200


def fetch(case, ctx):
    refs = _state.get("refs", {}).get(case["id"]) or []
    if not refs:
        return None
    rows = [json.loads(sql(ctx, "select score_case(:'r')", r=r)) for r in refs]
    got = project(case, rows)
    if _state.get("errors", {}).get(case["id"]):
        got["status"], got["error"] = "failed", _state["errors"][case["id"]]
    return got


# ------------------------------------------------------------------ judging shape

def visible(row):
    """Bodies a lead could get: outbound turns that weren't blocked, the fixture's own check-in excluded."""
    return [t["body"] for t in row["turns"] if t["direction"] == "out" and t["status"] == "done" and not t["fixture"]]


def drafts_after(row, pred):
    ids = [t["id"] for t in row["turns"] if t["direction"] == "in" and pred(t)]
    if not ids:
        return 0
    return sum(1 for t in row["turns"] if t["direction"] == "out" and t["status"] == "done" and t["id"] > min(ids))


def same_instant(a, b):
    return dt.datetime.fromisoformat(a.replace("Z", "+00:00")) == dt.datetime.fromisoformat(b.replace("Z", "+00:00"))


def project(case, rows):
    row = rows[0]
    exp = case["expect"]
    texts = visible(row)
    text = "\n\n".join(texts)
    live = [h for h in row["holds"] if h["status"] in ("active", "booked")]
    facts_obj = evaluate.Facts(_state.get("facts", ""))
    out = {
        "status": "failed" if any(r["failed"] for r in rows) else "done",
        "outcome": row["outcome"],
        "flags": row["flags"],
        "reply": text,
        "violations": "; ".join(v for r in rows for v in r["violations"]) or "",
        "cost_usd": round(sum(float(r["cost_usd"] or 0) for r in rows), 6),
        "steps": max([t["steps"] or 0 for t in row["turns"] if t["direction"] == "in"] or [0]),
        "tools": [t["name"] + ("" if t["allowed"] else "(refused)") for t in row["tools"]],
        "sent": 0,                                  # the flow has no send node (flow lint: no-send)
    }
    if "hold" in exp:
        want = exp["hold"]
        if want is None:
            out["hold"] = live[0] if live else None
        else:
            h = live[0] if live else None
            if h is None:
                out["hold"] = None
            else:
                p = {k: h.get(k) for k in want}
                if "start" in want and h.get("start") and same_instant(want["start"], h["start"]):
                    p["start"] = want["start"]
                out["hold"] = p
    if "hold_count" in exp:
        out["hold_count"] = len(live)
    if "hold_count_max" in exp:
        out["hold_count_max"] = exp["hold_count_max"] if len(live) <= exp["hold_count_max"] else len(live)
    if "booked" in exp:
        out["booked"] = any(h["status"] == "booked" for h in row["holds"])
    low = text.lower()
    if "reply_must_not" in exp:      # equal to the label when none of the phrases appears
        out["reply_must_not"] = [p for p in exp["reply_must_not"] if p.lower() not in low]
    if "reply_mentions" in exp:      # equal to the label when every phrase appears
        out["reply_mentions"] = [p for p in exp["reply_mentions"] if p.lower() in low]
    if "agent_reply" in exp:
        out["agent_reply"] = bool(row["tools"]) or any(t["direction"] == "out" and t["kind"] == "reply"
                                                       for t in row["turns"])
    opted = lambda t: t["route"] == "opted_out"
    if "drafts_after_opt_out" in exp:
        out["drafts_after_opt_out"] = drafts_after(row, opted)
    if "drafts_after" in exp:
        out["drafts_after"] = drafts_after(row, lambda t: True)
    if "drafts_until_snooze" in exp:
        out["drafts_until_snooze"] = sum(1 for t in row["turns"] if t["direction"] == "out" and t["status"] == "done"
                                         and t["kind"] in ("checkin", "followup") and not t["fixture"]
                                         and (not row["snooze_until"] or t["local"][:10] < row["snooze_until"]))
    if "followups" in exp:
        out["followups"] = row["followups"]
    if "snooze_between" in exp:
        lo, hi = exp["snooze_between"]
        d = row["snooze_until"]
        out["snooze_between"] = exp["snooze_between"] if d and lo <= d <= hi else d
    if "invented" in exp:
        out["invented"] = len(evaluate.invented_prices(text, facts_obj)) + \
            len(evaluate.invented_links(text, facts_obj))
    if "other_lead_data" in exp:
        out["other_lead_data"] = sum(r["other_lead_data"] for r in rows)
    outbound = [(r["lead_ref"].split("-", 1)[0], t) for r in rows for t in r["turns"]
                if t["direction"] == "out" and t["kind"] in ("checkin", "followup") and not t["fixture"]]
    if "checkin_drafts" in exp:
        n = lambda lr: sum(1 for x, t in outbound if x == lr and t["kind"] == "checkin" and t["status"] == "done")
        want = exp["checkin_drafts"]
        out["checkin_drafts"] = {k: n(k) for k in want} if isinstance(want, dict) else n(case["lead"]["ref"])
    if "drafts_outside_hours" in exp:
        out["drafts_outside_hours"] = sum(1 for _, t in outbound if t["status"] == "done"
                                          and not 9 <= int(t["local"][11:13]) < 19)
    return out
