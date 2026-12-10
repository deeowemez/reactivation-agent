#!/usr/bin/env python3
"""Builds the four n8n workflows (reply, send, review, errors) from the Code-node files in n8n/code/.

The JavaScript lives in files so it can be unit-tested (node --test n8n/test/*.test.mjs); this script inlines
the shared libraries a node needs and wires the nodes. Output: n8n/build/<role>.<env>.json, ready for
n8n/deploy.py. `flow export` then writes the exports in workflows/ from n8n itself.

  python3 n8n/build.py [--env staging]
"""
import argparse
import json
import pathlib
import uuid

HERE = pathlib.Path(__file__).resolve().parent
CODE = HERE / "code"

CREDS = {
    "staging": {
        "postgres": {"id": "RLTZJKwHFMBVywLI", "name": "Postgres - reactivation staging"},
        "facts": {"id": "17UcK35TXYgcMbEe", "name": "Postgres - reactivation facts staging"},
    },
    "live": {
        "postgres": {"id": "ALjuNjQjTacdgnQz", "name": "Postgres - reactivation live"},
        "facts": {"id": "NnuBC6AqPNttbAqy", "name": "Postgres - reactivation facts live"},   # enquiry fact_set, read only
    },
}
BEDROCK = {"httpHeaderAuth": {"id": "qFF4ammLMBPxCdpm", "name": "Bedrock - API key"}}
GMAIL = {"gmailOAuth2": {"id": "CJMeQj0HoOGHJp4E", "name": "Gmail - drafts"}}
TELEGRAM = {"telegramApi": {"id": "f0NSkRcTr0rBgguW", "name": "Telegram - alerts bot"}}
MODEL = "global.amazon.nova-2-lite-v1:0"
PRICES = {MODEL: {"in": 0.41, "out": 3.39}}
NAMES = {"reply": "02 reactivation-agent - reply", "send": "02 reactivation-agent - send",
         "review": "02 reactivation-agent - review", "errors": "02 reactivation-agent - errors"}


def js(*files):
    return "\n".join((CODE / f).read_text().rstrip() for f in files) + "\n"


class W:
    def __init__(self, name):
        self.name, self.nodes, self.conns = name, [], {}

    def add(self, name, typ, ver, params, pos, **extra):
        n = {"parameters": params, "name": name, "type": "n8n-nodes-base." + typ, "typeVersion": ver,
             "position": list(pos), "id": str(uuid.uuid5(uuid.NAMESPACE_URL, self.name + "/" + name))}
        n.update(extra)
        self.nodes.append(n)
        return name

    def code(self, name, files, pos, each=False, **extra):
        p = {"jsCode": js(*files)}
        if each:
            p["mode"] = "runOnceForEachItem"
        libs = [f for f in files if f.startswith("lib-")]
        if libs and len(p["jsCode"].splitlines()) > 80:
            extra["notes"] = ("flowkit-allow: long-code: inlines the shared " + ", ".join(libs) +
                              " from n8n/code/, unit-tested in n8n/test/")
        return self.add(name, "code", 2, p, pos, **extra)

    def pg(self, name, query, params, pos, cred, each=False, always=False, **extra):
        opts = {"queryReplacement": "={{ [ " + ", ".join(params) + " ] }}"} if params else {}
        if each:
            opts["queryBatching"] = "independently"
        p = {"operation": "executeQuery", "query": query, "options": opts}
        if always:
            extra["alwaysOutputData"] = True
        return self.add(name, "postgres", 2.5, p, pos, credentials={"postgres": cred}, **extra)

    def bedrock(self, name, model_key, pos):
        return self.add(name, "httpRequest", 4.2, {
            "method": "POST",
            "url": "={{ $('config').first().json.bedrock_base + '/model/' + $('config').first().json." + model_key + " + '/converse' }}",
            "authentication": "genericCredentialType", "genericAuthType": "httpHeaderAuth",
            "sendBody": True, "specifyBody": "json", "jsonBody": "={{ JSON.stringify($json.requestBody) }}",
            "options": {"timeout": 30000}}, pos, credentials=BEDROCK,
            retryOnFail=True, maxTries=4, waitBetweenTries=5000)   # Bedrock throttles (HTTP 429): retry

    def iff(self, name, expr, pos):
        return self.add(name, "if", 2.2, {"conditions": {
            "options": {"caseSensitive": True, "leftValue": "", "typeValidation": "loose", "version": 2},
            "conditions": [{"id": "c1", "leftValue": "={{ " + expr + " }}", "rightValue": "",
                            "operator": {"type": "boolean", "operation": "true", "singleValue": True}}],
            "combinator": "and"}, "options": {}}, pos)

    def respond(self, name, code, body, pos, html=False):
        if html:
            p = {"respondWith": "text", "responseBody": "={{ $json.html }}", "options": {"responseCode": code,
                 "responseHeaders": {"entries": [{"name": "Content-Type", "value": "text/html; charset=utf-8"}]}}}
        else:
            p = {"respondWith": "json", "responseBody": body, "options": {"responseCode": code}}
        return self.add(name, "respondToWebhook", 1.5, p, pos)

    def sticky(self, text, pos, w, h, color=7):
        self.nodes.append({"parameters": {"content": text, "height": h, "width": w, "color": color},
                           "name": "note " + str(sum(1 for n in self.nodes if n["type"].endswith("stickyNote")) + 1),
                           "type": "n8n-nodes-base.stickyNote", "typeVersion": 1, "position": list(pos),
                           "id": str(uuid.uuid5(uuid.NAMESPACE_URL, self.name + "/note" + str(len(self.nodes))))})

    def link(self, a, b, out=0):
        outs = self.conns.setdefault(a, {"main": []})["main"]
        while len(outs) <= out:
            outs.append([])
        outs[out].append({"node": b, "type": "main", "index": 0})

    def chain(self, *names):
        for a, b in zip(names, names[1:]):
            self.link(a, b)

    def json(self, settings):
        return {"name": self.name, "nodes": self.nodes, "connections": self.conns, "settings": settings}


def config(w, env, pos, extra=()):
    a = [("bedrock_base", "https://bedrock-runtime.ap-southeast-1.amazonaws.com", "string"),
         ("screen_model", MODEL, "string"), ("risk_model", MODEL, "string"), ("agent_model", MODEL, "string"),
         ("verify_model", MODEL, "string"), ("checkin_model", MODEL, "string"),
         ("model_prices", json.dumps(PRICES), "string"),
         ("max_steps", 6, "number"), ("cost_cap_usd", 0.05, "number"),
         ("staging", env == "staging", "boolean")] + list(extra)
    return w.add("config", "set", 3.4, {"assignments": {"assignments": [
        {"id": "cfg-" + k, "name": k, "value": v, "type": t} for k, v, t in a]}, "options": {}}, pos)


def gmail_draft(w, name, subject, message, to, thread, pos):
    return w.add(name, "gmail", 2.2, {"resource": "draft", "subject": subject, "message": message,
                                      "options": {"threadId": thread, "sendTo": to,
                                                  "replyTo": "={{ $json.r.reply_to || '' }}",
                                                  # Gmail's web UI drops an API-set Reply-To when a person sends the
                                                  # draft, but keeps the From: staging sends from the +staging alias
                                                  # (a Send-mail-as address on the mailbox), so replies come back to it.
                                                  "fromAlias": "={{ $json.r.reply_to || '' }}"}}, pos,
                 credentials=GMAIL, onError="continueRegularOutput")


def telegram(w, name, text, pos):
    return w.add(name, "telegram", 1.2, {"chatId": "{{ALERT_CHAT_ID}}", "text": text,
                                         "additionalFields": {"parse_mode": "HTML", "appendAttribution": False}},
                 pos, credentials=TELEGRAM)


SUFFIX = {"staging": "-staging", "live": ""}


def reply(env):
    pg = CREDS[env]["postgres"]
    w = W(NAMES["reply"] + (" (STAGING)" if env == "staging" else ""))
    X = lambda i: 240 + 220 * i
    R1, R2, R3, R4 = 300, 760, 1220, 2100
    w.sticky("## ① Receive and save first\nThe envelope is checked, then the reply is saved (dedupe on the Gmail "
             "message id) before anything else. Duplicates and unknown threads are answered and stop here.",
             (180, R1 - 200), 2000, 420)
    w.add("reply webhook", "webhook", 2, {"httpMethod": "POST", "path": "reactivation-agent" + SUFFIX[env],
                                          "responseMode": "responseNode", "options": {}}, (X(0), R1),
          webhookId="ra-reply" + SUFFIX[env])
    config(w, env, (X(1), R1), [("review_url", "https://raspberrypi.tailf7a7bf.ts.net/webhook/reactivation-agent-review"
                                 + SUFFIX[env], "string")])
    w.code("normalise", ["normalise.js"], (X(2), R1))
    w.iff("envelope ok?", "$json.ok", (X(3), R1))
    w.respond("respond 400", 400, "={{ JSON.stringify({ ok: false, error: $json.error }) }}", (X(4), R1 + 160))
    w.pg("save first", "-- dedupe: turn.message_id is unique, so a reply is saved once\n"
         "select save_inbound($1, $2, $3, $4, $5::timestamptz, $6::timestamptz, $7) as r",
         ["$json.thread_id", "$json.from_email", "$json.message_id", "$json.body", "$json.received_at", "$json.now",
          "$execution.id"], (X(4), R1), pg)
    w.iff("new reply?", "$json.r.status === 'new'", (X(5), R1))
    w.respond("respond 200", 200, "={{ JSON.stringify({ ok: true, status: $json.r.status }) }}", (X(6), R1 + 160))
    w.respond("respond 202", 202, "={{ JSON.stringify({ ok: true, status: 'received', turn_id: $json.r.turn_id }) }}",
              (X(6), R1))
    w.chain("reply webhook", "config", "normalise", "envelope ok?")
    w.link("envelope ok?", "save first", 0)
    w.link("envelope ok?", "respond 400", 1)
    w.chain("save first", "new reply?")
    w.link("new reply?", "respond 202", 0)
    w.link("new reply?", "respond 200", 1)

    w.sticky("## ② Understand (code first, then two narrow model calls)\nCode: non-English → staff untouched; "
             "opt-out words → opt out before any model (N2); contact rule (N1); turn cap; injection backstop. "
             "Then `screen` (flags, opt-out wish) and `risk check` (indirect signs of harm). Any flag → staff "
             "before the agent runs (N7).", (180, R2 - 220), 3100, 440, 4)
    w.pg("load facts", "select version, doc from fact_set where status = 'live'", [], (X(0), R2),
         CREDS[env]["facts"], always=True)
    w.code("code checks", ["lib-precheck.js", "code-checks.js"], (X(1), R2))
    w.iff("run models?", "$json.route === 'screen'", (X(2), R2))
    w.code("build screen request", ["build-screen.js"], (X(3), R2))
    w.bedrock("screen", "screen_model", (X(4), R2))
    w.code("parse screen", ["lib-model.js", "parse-screen.js"], (X(5), R2))
    w.code("build risk request", ["build-risk.js"], (X(6), R2))
    w.bedrock("risk check", "risk_model", (X(7), R2))
    w.code("parse risk", ["lib-model.js", "parse-risk.js"], (X(8), R2))
    w.code("route", ["route.js"], (X(9), R2))
    w.iff("agent?", "$json.route === 'agent'", (X(10), R2))
    w.chain("respond 202", "load facts", "code checks", "run models?")
    w.link("run models?", "build screen request", 0)
    w.chain("build screen request", "screen", "parse screen", "build risk request", "risk check", "parse risk",
            "route", "agent?")

    w.sticky("## ③ The agent loop, boxed in by code\nThe model proposes tool calls; `validate tool call` "
             "(SQL `agent_step`) checks each one in code before it runs (identity, slot free and fits, hold "
             "rules, snooze limit) and records it. At most 6 tool calls and $0.05 per conversation. Then claim "
             "checks in code (times by value, dates, prices, links, 'booked', other leads): a problem goes back to the "
             "agent once (decision 010), then `verify`.",
             (180, R3 - 220), 3400, 820, 5)
    w.code("build agent request", ["lib-model.js", "build-agent.js"], (X(0), R3))
    w.add("agent turn", "httpRequest", 4.2, {
        "method": "POST",
        "url": "={{ $('config').first().json.bedrock_base + '/model/' + $('config').first().json.agent_model + '/converse' }}",
        "authentication": "genericCredentialType", "genericAuthType": "httpHeaderAuth",
        "sendBody": True, "specifyBody": "json", "jsonBody": "={{ JSON.stringify($json.requestBody) }}",
        "options": {"timeout": 60000}}, (X(1), R3), credentials=BEDROCK, retryOnFail=True, maxTries=4,
        waitBetweenTries=5000,
        notes="flowkit-allow: bedrock-tool-choice: the agent chooses its tools (toolChoice auto); every call is "
              "validated in code by `validate tool call` (design decision 002)")
    w.code("parse agent turn", ["lib-model.js", "parse-agent.js"], (X(2), R3))
    cfg = "$('config').first().json"
    w.pg("validate tool call",
         "-- every tool call is checked in code (validate_tool) before it runs; refusals go back to the model\n"
         "select agent_step($1::bigint, $2::json, $3, $4::int, $5::int, $6::numeric, $7::timestamptz, $8::json, "
         "$9::int, $10::numeric, $11::json) as r",
         ["$('save first').first().json.r.turn_id", "JSON.stringify($json.message)", "$json.model", "$json.in",
          "$json.out", "$json.cost", "$('normalise').first().json.now",
          "JSON.stringify($('load facts').first().json.doc)", cfg + ".max_steps", cfg + ".cost_cap_usd",
          "JSON.stringify($json.opening)"], (X(3), R3), pg)
    w.iff("loop done?", "$json.r.done", (X(4), R3))
    w.code("loop result", ["lib-claims.js", "loop-result.js"], (X(5), R3))
    w.iff("reply to check?", "$json.route === 'agent'", (X(6), R3))
    w.pg("evidence", "select reply_evidence($1::bigint, $2) as r",
         ["$('save first').first().json.r.turn_id", "$json.reply"], (X(7), R3), pg)
    w.code("claim checks", ["lib-claims.js", "claim-checks.js"], (X(8), R3))
    w.iff("code checks ok?", "$json.problems.length === 0", (X(9), R3))
    w.code("build verify request", ["lib-model.js", "build-verify.js"], (X(10), R3))
    w.bedrock("verify", "verify_model", (X(11), R3))
    w.code("parse verify", ["lib-model.js", "parse-verify.js"], (X(12), R3))
    w.code("checks result", ["checks-result.js"], (X(13), R3))
    # decisions/010: one rewrite after a code claim-check block, then the same checks again
    w.iff("rewrite once?", "!$('ask for rewrite').isExecuted", (X(10), R3 + 200))
    w.code("rewrite request", ["rewrite-request.js"], (X(11), R3 + 200))
    w.pg("ask for rewrite", "-- decisions/010: the problems go back to the agent once, stored with the turn's messages\n"
         "select agent_rewrite($1::bigint, $2::json) as r",
         ["$('save first').first().json.r.turn_id", "$json.problems"], (X(12), R3 + 200), pg)
    w.code("blocked by code", ["blocked-by-code.js"], (X(11), R3 + 380))
    w.link("agent?", "build agent request", 0)
    w.chain("build agent request", "agent turn", "parse agent turn", "validate tool call", "loop done?")
    w.link("loop done?", "loop result", 0)
    w.link("loop done?", "build agent request", 1)
    w.chain("loop result", "reply to check?")
    w.link("reply to check?", "evidence", 0)
    w.chain("evidence", "claim checks", "code checks ok?")
    w.link("code checks ok?", "build verify request", 0)
    w.link("code checks ok?", "rewrite once?", 1)
    w.chain("build verify request", "verify", "parse verify", "checks result")
    w.link("rewrite once?", "rewrite request", 0)
    w.link("rewrite once?", "blocked by code", 1)
    w.chain("rewrite request", "ask for rewrite", "build agent request")
    w.chain("blocked by code", "prepare record")

    w.sticky("## ④ Record in one transaction, then hand over\n`record results` (SQL `finish_turn`) sets the "
             "outcome from what the tools did, never from the reply text. A checked reply becomes a Gmail draft in "
             "the thread (a person sends it); staff and new holds get a Telegram alert. Test leads: neither.",
             (180, R4 - 220), 2000, 560, 6)
    w.code("prepare record", ["prepare-record.js"], (X(0), R4))
    w.pg("record results",
         "select finish_turn($1::bigint, $2, (select coalesce(array_agg(x), '{}') from json_array_elements_text($3::json) x), "
         "$4, (select coalesce(array_agg(x), '{}') from json_array_elements_text($5::json) x), $6, $7, $8::json, "
         "$9::int, $10::timestamptz, $11) as r",
         ["$('save first').first().json.r.turn_id", "$json.route", "JSON.stringify($json.flags)", "$json.reply",
          "JSON.stringify($json.blocked)", "$json.staff_reason", "$json.staff_summary", "JSON.stringify($json.calls)",
          "$json.facts_version", "$('normalise').first().json.now", "$execution.id"], (X(1), R4), pg)
    w.iff("draft?", "$json.r.draft_ok", (X(2), R4))
    gmail_draft(w, "reply draft", "Re: A quick check-in from Meridian Tutors",
                "={{ $('prepare record').first().json.reply }}", "={{ $json.r.to_email }}",
                "={{ $json.r.thread_id || '' }}", (X(3), R4))
    w.pg("record draft", "select record_draft($1::bigint, $2, $3, $4, $5::timestamptz)",
         ["$('record results').first().json.r.out_turn_id", "$json.id || null",
          "($json.message && $json.message.threadId) || null",
          "$json.error ? String($json.error.message || $json.error).slice(0, 400) : null",
          "new Date().toISOString()"], (X(4), R4), pg)
    w.iff("alert?", "$json.r.alert_ok", (X(2), R4 + 200))
    telegram(w, "staff alert",
             "={{ (() => { const r = $json.r; const c = $('config').first().json; "
             "const esc = s => String(s || '').replace(/[&<>]/g, x => ({'&':'&amp;','<':'&lt;','>':'&gt;'}[x])); "
             "return '<b>Reactivation: ' + (r.staff ? 'a person is needed' : 'trial slot held') + '</b>\\n'"
             " + 'Lead ' + esc(r.lead_ref) + (r.staff ? ' · ' + esc(r.staff_reason) : '')"
             " + (r.new_hold ? '\\nReview: ' + c.review_url + '?hold=' + r.hold_id + '&t=' + r.hold_token : ''); })() }}",
             (X(3), R4 + 200))
    w.link("run models?", "prepare record", 1)
    w.link("agent?", "prepare record", 1)
    w.link("reply to check?", "prepare record", 1)
    w.chain("checks result", "prepare record")
    w.chain("prepare record", "record results", "draft?")
    w.link("record results", "alert?")
    w.chain("draft?", "reply draft", "record draft")
    w.link("alert?", "staff alert", 0)
    return w


def send(env):
    pg = CREDS[env]["postgres"]
    w = W(NAMES["send"] + (" (STAGING)" if env == "staging" else ""))
    X = lambda i: 240 + 220 * i
    w.sticky("## Send run (plain workflow, no agent)\nHourly: holds past 48 h expire, snoozes end, `no_reply` "
             "after 21 days, then a check-in (model-written, claim-checked, fixed opt-out footer) or a fixed "
             "follow-up at 5 and 12 days, only 09:00-19:00 in the lead's time zone and only if the contact rule "
             "allows (re-checked when recording). Drafts only. The webhook is for staging scoring: test leads only.",
             (180, 60), 3000, 620)
    w.add("hourly", "scheduleTrigger", 1.2, {"rule": {"interval": [{"field": "hours", "hoursInterval": 1}]}},
          (X(0), 300))
    w.add("send webhook", "webhook", 2, {"httpMethod": "POST", "path": "reactivation-agent-send" + SUFFIX[env],
                                         "responseMode": "onReceived", "options": {"responseCode": 202}}, (X(0), 480),
          webhookId="ra-send" + SUFFIX[env])
    config(w, env, (X(1), 380))
    w.code("send params", ["send-params.js"], (X(2), 380))
    w.pg("load facts", "select version, doc from fact_set where status = 'live'", [], (X(3), 380),
         CREDS[env]["facts"])
    w.pg("due leads", "-- dedupe: record_outbound's unique indexes stop a second check-in or a third follow-up\n"
         "select send_due($1::timestamptz, (select array_agg(x) from json_array_elements_text(nullif($2, '')::json) x)) as d",
         ["$('send params').first().json.now", "$('send params').first().json.refs"], (X(4), 380), pg)
    w.iff("check-in?", "$json.d.action === 'checkin'", (X(5), 380))
    w.code("build check-in request", ["lib-model.js", "build-checkin.js"], (X(6), 300), each=True)
    w.bedrock("write check-in", "checkin_model", (X(7), 300))
    w.code("parse check-in", ["lib-model.js", "lib-claims.js", "parse-checkin.js"], (X(8), 300), each=True)
    w.code("follow-up text", ["lib-model.js", "followup-text.js"], (X(7), 480), each=True)
    w.pg("record outbound",
         "select record_outbound($1::bigint, $2, $3::int, $4, (select coalesce(array_agg(x), '{}') from "
         "json_array_elements_text($5::json) x), $6::json, $7::timestamptz) as r",
         ["$json.d.lead_id", "$json.kind", "$json.followup_no", "$json.body", "JSON.stringify($json.blocked)",
          "JSON.stringify($json.calls)", "$('send params').first().json.now"], (X(9), 380), pg, each=True)
    w.iff("draft?", "$json.r.draft_ok", (X(10), 380))
    gmail_draft(w, "outbound draft",
                "={{ $json.r.kind === 'checkin' ? 'A quick check-in from Meridian Tutors' : 'Re: A quick check-in from Meridian Tutors' }}",
                "={{ $json.r.body }}", "={{ $json.r.to_email }}", "={{ $json.r.thread_id || '' }}", (X(11), 380))
    w.pg("record draft", "select record_draft($1::bigint, $2, $3, $4, $5::timestamptz)",
         ["$('record outbound').item.json.r.out_turn_id", "$json.id || null",
          "($json.message && $json.message.threadId) || null",
          "$json.error ? String($json.error.message || $json.error).slice(0, 400) : null",
          "new Date().toISOString()"], (X(12), 380), pg, each=True)
    w.link("hourly", "config")
    w.link("send webhook", "config")
    w.chain("config", "send params", "load facts", "due leads", "check-in?")
    w.link("check-in?", "build check-in request", 0)
    w.link("check-in?", "follow-up text", 1)
    w.chain("build check-in request", "write check-in", "parse check-in", "record outbound")
    w.chain("follow-up text", "record outbound")
    w.chain("record outbound", "draft?")
    w.link("draft?", "outbound draft", 0)
    w.chain("outbound draft", "record draft")
    return w


def review(env):
    pg = CREDS[env]["postgres"]
    w = W(NAMES["review"] + (" (STAGING)" if env == "staging" else ""))
    X = lambda i: 240 + 220 * i
    path = "reactivation-agent-review" + SUFFIX[env]
    w.sticky("## Review: a held slot becomes a booking only when a person approves\nThe link from the Telegram "
             "alert opens the page (hold id + random token). Approve → booked, slot taken, a confirmation draft in "
             "Gmail for the person to send. Decline → released, the lead goes to staff.", (180, 60), 1800, 640)
    w.add("review page webhook", "webhook", 2, {"httpMethod": "GET", "path": path, "responseMode": "responseNode",
                                                "options": {}}, (X(0), 300), webhookId="ra-review-get" + SUFFIX[env])
    w.pg("find hold", "select hold_for_review($1::bigint, $2) as r",
         ["/^\\d+$/.test(String($json.query.hold || '')) ? $json.query.hold : '0'", "String($json.query.t || '')"],
         (X(1), 300), pg, always=True)
    w.code("review page", ["review-page.js"], (X(2), 300))
    w.respond("respond page", 200, None, (X(3), 300), html=True)
    w.chain("review page webhook", "find hold", "review page", "respond page")
    w.add("decision webhook", "webhook", 2, {"httpMethod": "POST", "path": path, "responseMode": "responseNode",
                                             "options": {}}, (X(0), 520), webhookId="ra-review-post" + SUFFIX[env])
    w.code("decide request", ["decide-request.js"], (X(1), 520))
    w.iff("valid?", "$json.ok", (X(2), 520))
    w.pg("decide hold", "-- idempotent: only an active hold changes (status guard in decide_hold), and only with its token\n"
         "select case when exists (select 1 from hold where id = $1::bigint and review_token = $2) "
         "then decide_hold($1::bigint, $3::boolean, 'staff', $4::timestamptz) "
         "else json_build_object('ok', false, 'why', 'the link is not valid') end as r",
         ["$json.hold", "$json.t", "$json.approve", "$json.now"], (X(3), 520), pg)
    w.iff("confirmation?", "$json.r.ok && $json.r.approved && !$json.r.is_test", (X(4), 520))
    gmail_draft(w, "confirmation draft", "Re: A quick check-in from Meridian Tutors",
                "={{ 'Hi ' + $json.r.first_name + ',\\n\\nYour free trial lesson is booked for ' + $json.r.when + "
                "'. We look forward to meeting you.\\n\\nMeridian Tutors' }}",
                "={{ $json.r.to_email }}", "={{ $json.r.thread_id || '' }}", (X(5), 440))
    w.code("decision page", ["decision-page.js"], (X(6), 520))
    w.respond("respond decided", 200, None, (X(7), 520), html=True)
    w.chain("decision webhook", "decide request", "valid?")
    w.link("valid?", "decide hold", 0)
    w.link("valid?", "decision page", 1)
    w.chain("decide hold", "confirmation?")
    w.link("confirmation?", "confirmation draft", 0)
    w.link("confirmation?", "decision page", 1)
    w.chain("confirmation draft", "decision page", "respond decided")
    return w


def errors(env):
    pg = CREDS[env]["postgres"]
    w = W(NAMES["errors"] + (" (STAGING)" if env == "staging" else ""))
    w.add("error trigger", "errorTrigger", 1, {}, (240, 300))
    w.pg("mark failed", "-- marks the failed run's reply failed; may_contact then holds the lead for a person\n"
         "select fail_execution($1, $2) as r",
         ["String($json.execution.id)", "String(($json.execution.error && $json.execution.error.message) || 'unknown error')"],
         (460, 300), pg, always=True)
    telegram(w, "failure alert",
             "={{ '<b>Reactivation: a run failed</b>\\n' + $('error trigger').first().json.workflow.name + ' · node ' + "
             "String($('error trigger').first().json.execution.lastNodeExecuted || '?') + '\\nExecution ' + "
             "$('error trigger').first().json.execution.id }}", (680, 300))
    w.chain("error trigger", "mark failed", "failure alert")
    return w


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--env", default="staging", choices=["staging", "live"])
    a = ap.parse_args()
    out = HERE / "build"
    out.mkdir(exist_ok=True)
    for role, fn in (("errors", errors), ("reply", reply), ("send", send), ("review", review)):
        w = fn(a.env).json({"executionOrder": "v1", "saveDataSuccessExecution": "all",
                            "errorWorkflow": "{{ERRORS}}" if role != "errors" else None})
        if role == "errors":
            del w["settings"]["errorWorkflow"]
        (out / f"{role}.{a.env}.json").write_text(json.dumps(w, indent=2) + "\n")
        print(f"{role}: {sum(1 for n in w['nodes'] if not n['type'].endswith('stickyNote'))} nodes")


if __name__ == "__main__":
    main()
