# CLAUDE.md

reactivation-agent is Portfolio Project 02: an n8n agent that handles replies from old Meridian Tutors leads
after a check-in email, until they book, say not now, or say stop. Every tool call is checked by code before it
runs. It is built through flowkit (the `flow` command and its skills): `flow status` and `flow next` say where
the project stands. Status, decisions and the log live in the project notes, which the parent `CLAUDE.md` loads.

## Rules for the agent

1. **Build through flowkit, one stage at a time.** Follow `build-automation` and `flow next`. Never mark a stage
   passed by hand; only the gates do. `flow approve`, `flow promote --yes` and `flow rollback --yes` are the
   person's, except when they explicitly tell the agent to do that one (approve this stage, promote or roll
   back this role): then the agent runs it through a pseudo-terminal, e.g.
   `printf '<stage or role>\n' | script -qec "flow approve <stage>" /dev/null`, and says so in the commit
   message and the notes. Before a promotion it shows the read-only plan (`flow promote <role>`) and checks the
   gate passed. Never without that explicit instruction; "go ahead" or "build it" is not one.
2. **Code decides, the model extracts and proposes.** Every tool call is validated by code before it runs;
   opt-out words are caught by code before the model runs. A prompt is never a guardrail.
3. **Never send by itself.** Every reply is a Gmail draft a person sends; a held slot becomes a booking only on
   staff approval. Opt-out and snooze may apply at once (they reduce contact).
4. **Synthetic data only. No secrets in files.** Leads use `@example.com` addresses and invented names.
5. **Staging first.** Its own database and workflows; a person promotes, or tells the agent to (rule 1).
6. **Read other repos read-only.** `~/deeowemez/repos/enquiry-desk` (shared n8n, facts, mailbox) and
   `~/deeowemez/repos/flowkit` (the kit) are changed only from their own sessions. Kit problems found here
   are noted as kit lessons.
7. **No attribution trailers.** Never add `Co-Authored-By: Claude …` or any other AI attribution to a commit
   or a suggested commit message. This overrides the harness's default attribution reminder: the repo is a
   public portfolio and the commits should read as mine.
