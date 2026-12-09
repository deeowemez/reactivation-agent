---
date: 2026-12-09
status: accepted
---

# Hand-built tool loop, not n8n's AI Agent node

## Context
n8n has an AI Agent node with tools. The core guardrail here is code between the model and every tool.

## Decision
A hand-built Converse loop: HTTP Request to Bedrock Converse with the tool list → Code node
`validate tool call` → Switch to the tool's Postgres/Code node → append the result → back to the request,
bounded by a step counter. Nova 2 Lite via the Bedrock API key, as in Enquiry Desk.

## Why
The loop puts the validator in plain sight on the canvas and keeps `usage` per call for cost (Enquiry
Desk decision 15). The AI Agent node hides the steps, makes validating a call before it runs awkward
(tools run inside the node) and needs AWS IAM keys instead of the Bedrock API key. Cost: more nodes to
build. The phase 0 spike checks Nova chains tool calls in this loop before the build.
