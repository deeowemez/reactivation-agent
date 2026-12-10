#!/usr/bin/env python3
"""Puts the built workflows (n8n/build/<role>.staging.json) on STAGING n8n and publishes them.

  set -a; . ~/.secrets; set +a           # N8N_API_KEY
  ALERT_CHAT_ID=... /opt/flowkit/bin/python n8n/deploy.py [roles...]
  ALERT_CHAT_ID=... /opt/flowkit/bin/python n8n/deploy.py --live [roles...]

Staging: ids come from flow.yaml's environments.staging.workflows; a role without an id is created and its id
printed (add it to flow.yaml). --live only CREATES a live workflow that doesn't exist yet (from
n8n/build/<role>.live.json), switched off; it never changes an existing one: live changes go through
`flow promote <role>` (backup, rollback), and a person switches a new live workflow on. The Telegram chat id comes from ALERT_CHAT_ID in the environment and is
put back to its placeholder by `flow export`, so it never reaches git.
"""
import json
import os
import pathlib
import sys

import yaml
from flowkit.n8n import Client, SETTINGS_OK

ROOT = pathlib.Path(__file__).resolve().parent.parent
ORDER = ("errors", "reply", "send", "review")


def main(roles):
    env = "live" if "--live" in roles else "staging"
    roles = [r for r in roles if r != "--live"]
    ids = dict(yaml.safe_load((ROOT / "flow.yaml").read_text())["environments"][env].get("workflows") or {})
    chat = os.environ.get("ALERT_CHAT_ID")
    client = Client()
    for role in [r for r in ORDER if not roles or r in roles]:
        if env == "live" and ids.get(role):
            print(f"live {role} exists ({ids[role]}): not touched; change it with `flow promote {role}`")
            continue
        w = json.loads((ROOT / "n8n" / "build" / f"{role}.{env}.json").read_text())
        if "{{ERRORS}}" in json.dumps(w):
            if not ids.get("errors"):
                sys.exit("deploy errors first and add its id to flow.yaml")
            w["settings"]["errorWorkflow"] = ids["errors"]
        for n in w["nodes"]:
            if n["type"].endswith(".telegram") and chat:
                n["parameters"]["chatId"] = chat
        w["settings"] = {k: v for k, v in w["settings"].items() if k in SETTINGS_OK}
        if ids.get(role):
            client.put(ids[role], w)
            client.publish(ids[role])
            print(f"updated {role} ({ids[role]}): {len(w['nodes'])} nodes")
        else:
            made = client.create(w)
            if env == "staging":
                client.publish(made["id"])
            ids[role] = made["id"]
            print(f"created {env} {role} as {made['id']}{' (switched off)' if env == 'live' else ''}: "
                  f"add it to flow.yaml (environments.{env}.workflows.{role})")
    print(json.dumps(ids))


if __name__ == "__main__":
    main(sys.argv[1:])
