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

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'reactivation_router') then
    create role reactivation_router login;      -- password set outside this file (n8n credential only)
  end if;
end $$;
grant connect on database reactivation_agent_staging to reactivation_router;
grant usage on schema public to reactivation_router;
grant execute on function is_reactivation_reply(text, text) to reactivation_router;
