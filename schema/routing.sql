-- Routing lookup for Enquiry Desk's Gmail adapter (decisions/008).
-- The adapter asks "is this email a reply in one of our threads?" before it posts to the intake. It gets a yes
-- or no and nothing else: no lead, no message text. The role below may run this function and nothing more.
-- Applied to each environment's database (staging: reactivation_agent_staging).

create or replace function is_reactivation_reply(p_thread text, p_sender text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from conversation c join lead l on l.id = c.lead_id
     where c.gmail_thread_id = p_thread and lower(l.email) = lower(trim(p_sender)));
$$;

revoke all on function is_reactivation_reply(text, text) from public;

-- The role: psql -v router=reactivation_router (staging) or reactivation_router_live (live). It must exist
-- (created with a password outside this file; the password lives only in the n8n credential).
\if :{?router}
\else
  \set router reactivation_router
\endif
select format('grant connect on database %I to %I', current_database(), :'router') \gexec
select format('grant usage on schema public to %I', :'router') \gexec
select format('grant execute on function is_reactivation_reply(text, text) to %I', :'router') \gexec
