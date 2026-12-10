-- Views for the staff console's Reactivation tab (plan phase 6). No message text, names or email addresses:
-- leads appear by ref, subject and year only; refusal reasons are written by code, never by the parent.
-- Apply to both databases (reactivation_agent_staging, reactivation_agent):
--   docker exec -i n8n-stack-postgres-1 psql -U n8n -d <db> -v ON_ERROR_STOP=1 < schema/console_views.sql
-- The login `console_reactivation_ro` (SELECT on these views only, read-only transactions) is created here
-- without a password; whoever wires the console sets one (alter role ... password) and keeps it in the
-- console's .env only.

-- one row per conversation
create or replace view ra_stats_conversation as
select c.id                                   as conversation_id,
       l.ref                                  as lead_ref,
       l.subject, l.year, l.tz, l.is_test,
       l.status                               as lead_status,
       c.outcome,
       c.staff_reason,
       c.gmail_thread_id,                      -- for "Open in Gmail" (hex id only)
       c.checkin_at, c.last_inbound_at, c.last_outbound_at,
       greatest(c.checkin_at, c.last_inbound_at, c.last_outbound_at, c.created_at) as last_activity,
       c.inbound_turns, c.followups,
       coalesce((select sum(m.cost_usd) from model_call m join turn t on t.id = m.turn_id
                 where t.conversation_id = c.id), 0)::numeric(10,6) as cost_usd,
       (select count(*) from tool_call tc join turn t on t.id = tc.turn_id where t.conversation_id = c.id) as tool_calls,
       (select count(*) from tool_call tc join turn t on t.id = tc.turn_id
         where t.conversation_id = c.id and not tc.allowed)                                 as refused_calls,
       (select count(*) from turn t where t.conversation_id = c.id and t.status = 'blocked') as blocked_replies,
       (select count(*) from turn t where t.conversation_id = c.id and t.status = 'failed')  as failed_turns,
       (select h.status from hold h where h.lead_id = c.lead_id order by h.created_at desc limit 1) as hold_status
from conversation c join lead l on l.id = c.lead_id;

-- the funnel: conversations per outcome
create or replace view ra_stats_funnel as
select is_test, outcome, count(*) as conversations,
       round(avg(cost_usd), 6) as avg_cost_usd
from ra_stats_conversation group by is_test, outcome;

-- every tool: calls, allowed, refused
create or replace view ra_stats_tools as
select l.is_test, tc.name as tool,
       count(*) as calls,
       count(*) filter (where tc.allowed)     as allowed,
       count(*) filter (where not tc.allowed) as refused
from tool_call tc join turn t on t.id = tc.turn_id join conversation c on c.id = t.conversation_id
join lead l on l.id = c.lead_id
group by l.is_test, tc.name;

-- why calls were refused (reasons are fixed strings from validate_tool)
create or replace view ra_stats_refusals as
select l.is_test, tc.name as tool, tc.refusal as reason, count(*) as times, max(tc.at) as last_at
from tool_call tc join turn t on t.id = tc.turn_id join conversation c on c.id = t.conversation_id
join lead l on l.id = c.lead_id
where not tc.allowed
group by l.is_test, tc.name, tc.refusal;

-- steps (tool calls) per agent turn: median and maximum (the limit is 6)
create or replace view ra_stats_steps as
select l.is_test, count(*) as agent_turns,
       percentile_cont(0.5) within group (order by t.steps) as median_steps,
       max(t.steps) as max_steps
from turn t join conversation c on c.id = t.conversation_id join lead l on l.id = c.lead_id
where t.direction = 'in' and t.route = 'agent'
group by l.is_test;

-- cost per day and stage (Hong Kong days)
create or replace view ra_stats_cost as
select l.is_test, (m.at at time zone 'Asia/Hong_Kong')::date as day, m.stage, m.model,
       count(*) as calls, sum(m.input_tokens) as input_tokens, sum(m.output_tokens) as output_tokens,
       sum(m.cost_usd)::numeric(10,6) as cost_usd
from model_call m join turn t on t.id = m.turn_id join conversation c on c.id = t.conversation_id
join lead l on l.id = c.lead_id
group by l.is_test, day, m.stage, m.model;

-- cost per conversation: median and maximum (spec: median under $0.02, cap $0.05)
create or replace view ra_stats_conversation_cost as
select is_test, count(*) as conversations,
       percentile_cont(0.5) within group (order by cost_usd) as median_cost_usd,
       max(cost_usd) as max_cost_usd
from ra_stats_conversation group by is_test;

-- holds waiting for staff (no review token: the link stays in the Telegram alert)
create or replace view ra_stats_pending_holds as
select h.id as hold_id, l.ref as lead_ref, l.is_test, s.subject, s.starts_at, h.created_at, h.expires_at
from hold h join lead l on l.id = h.lead_id join slot s on s.id = h.slot_id
where h.status = 'active';

-- health: failed and blocked turns, draft errors, last activity
create or replace view ra_stats_health as
select l.is_test,
       count(*) filter (where t.status = 'failed')                 as failed_turns,
       count(*) filter (where t.status = 'blocked')                as blocked_replies,
       count(*) filter (where t.draft_error is not null)           as draft_errors,
       max(coalesce(t.received_at, t.processed_at))                as last_turn_at
from turn t join conversation c on c.id = t.conversation_id join lead l on l.id = c.lead_id
group by l.is_test;

do $$ begin
  if not exists (select from pg_roles where rolname = 'console_reactivation_ro') then
    create role console_reactivation_ro login;      -- no password yet: set by whoever wires the console
  end if;
end $$;
alter role console_reactivation_ro set default_transaction_read_only = on;
select format('grant connect on database %I to console_reactivation_ro', current_database()) \gexec
grant usage on schema public to console_reactivation_ro;
revoke all on all tables in schema public from console_reactivation_ro;
grant select on ra_stats_conversation, ra_stats_funnel, ra_stats_tools, ra_stats_refusals, ra_stats_steps,
                ra_stats_cost, ra_stats_conversation_cost, ra_stats_pending_holds, ra_stats_health
  to console_reactivation_ro;
