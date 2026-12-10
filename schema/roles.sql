-- The workflows' login for one environment (run in that environment's database):
--   psql -v app=reactivation_staging -d reactivation_agent_staging -f schema/roles.sql      (staging)
--   psql -v app=reactivation_live    -d reactivation_agent         -f schema/roles.sql      (live)
-- The role is created beforehand with a password that lives only in the n8n credential. It may read and write
-- this flow's tables (never delete), run its functions, and read settings. Its read access to Enquiry Desk's
-- fact_set is granted in that database (enquiry_staging / enquiry), decisions/005:
--   grant connect on database <facts db> to <app>; grant usage on schema public to <app>;
--   grant select on fact_set to <app>;
select format('grant connect on database %I to %I', current_database(), :'app') \gexec
select format('grant usage on schema public to %I', :'app') \gexec
select format('grant select, insert, update on lead, conversation, turn, tool_call, model_call, slot, hold to %I', :'app') \gexec
select format('grant select on setting to %I', :'app') \gexec
select format('grant usage, select on all sequences in schema public to %I', :'app') \gexec
select format('grant execute on all functions in schema public to %I', :'app') \gexec
