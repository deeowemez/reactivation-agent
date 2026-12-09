-- reactivation-agent: the agent's tools, their code checks and the contact rule, as SQL functions.
-- The n8n workflow calls these; keeping them here makes every guardrail testable with psql
-- (test/sql_test.sql) and lets each tool effect run in one transaction. Idempotent: create or replace.
--
-- Clock: every function takes the time explicitly (p_now), so a scoring run can fix it (staging only).
-- Facts: passed in as json (the published fact_set doc, read from Enquiry Desk's database by n8n).

create or replace function tz_label(p_tz text) returns text language sql immutable as $$
  select case p_tz when 'Asia/Hong_Kong' then 'Hong Kong time'
                   when 'Europe/London' then 'UK time'
                   else replace(split_part(p_tz, '/', 2), '_', ' ') || ' time' end
$$;

-- A slot as the lead sees it: converted to the lead's time zone in code (N10).
create or replace function slot_display(p_slot slot, p_tz text) returns text language sql stable as $$
  select to_char(p_slot.starts_at at time zone p_tz, 'FMDay FMDD FMMonth YYYY, HH24:MI') || '-' ||
         to_char(p_slot.ends_at at time zone p_tz, 'HH24:MI') || ' ' || tz_label(p_tz)
$$;

create or replace function slot_free(p_slot_id text) returns boolean language sql stable as $$
  select not s.taken and not exists (select 1 from hold h where h.slot_id = s.id and h.status in ('active', 'booked'))
  from slot s where s.id = p_slot_id
$$;

-- N1: the one contact rule. Null = may contact; otherwise the reason not to.
create or replace function may_contact(p_lead bigint, p_now timestamptz) returns text language sql stable as $$
  select case
    when l.id is null then 'no_lead'
    when not l.consent then 'no_consent'
    when l.status = 'opted_out' or l.opted_out_at is not null then 'opted_out'
    when l.status = 'staff' then 'with_staff'
    when l.status = 'closed' then 'closed'
    when l.status = 'snoozed' and (l.snooze_until is null or l.snooze_until > (p_now at time zone l.tz)::date)
      then 'snoozed'
    when exists (select 1 from turn t join conversation c on c.id = t.conversation_id
                 where c.lead_id = l.id and t.status = 'failed') then 'failed_turn'
    end
  from (select p_lead as id) x left join lead l on l.id = x.id
$$;

-- Subjects a text names: subject word and level together ("A-Level Chemistry", "GCSE maths").
create or replace function named_subjects(p_text text) returns text[] language sql immutable as $$
  select coalesce(array_agg(distinct k.id || '_' || v.id), '{}')
  from (values ('bio', 'biolog'), ('chem', 'chemist'), ('maths', 'math'), ('phys', 'physic')) k(id, pat),
       (values ('gcse', 'gcse'), ('alevel', 'a[ -]?levels?\M')) v(id, pat)
  where p_text ~* k.pat and p_text ~* v.pat
$$;

create or replace function level_fits(p_subject text, p_year int) returns boolean language sql immutable as $$
  select case when p_subject like '%\_gcse' then p_year between 9 and 11
              when p_subject like '%\_alevel' then p_year between 12 and 13 else false end
$$;

-- The tool a validated call may use. Null = allowed; otherwise the refusal, returned to the model.
create or replace function validate_tool(p_turn bigint, p_name text, p_args json, p_now timestamptz, p_facts json)
returns text language plpgsql stable as $$
declare
  l lead; s slot; v_body text; v_named text[]; v_day int; v_until date; v_today date;
begin
  select ld.* into l from turn t join conversation c on c.id = t.conversation_id join lead ld on ld.id = c.lead_id
   where t.id = p_turn;
  if l.id is null then return 'no lead for this turn'; end if;
  v_today := (p_now at time zone l.tz)::date;
  if p_name not in ('lead_history', 'read_facts', 'find_slots', 'hold_slot', 'snooze', 'opt_out', 'hand_to_staff') then
    return 'unknown tool ' || coalesce(p_name, '?');
  end if;
  if p_name = 'read_facts' and coalesce(p_args ->> 'section', '') not in ('pricing', 'subjects', 'schedule', 'booking', 'policies') then
    return 'section must be one of pricing, subjects, schedule, booking, policies';
  end if;
  if p_name = 'find_slots' then
    if not exists (select 1 from json_array_elements(p_facts -> 'subjects') e
                   where e ->> 'id' = p_args ->> 'subject' and (e ->> 'available')::boolean) then
      return 'not a subject we offer; use read_facts(subjects)';
    end if;
    if not exists (select 1 from json_array_elements(p_facts -> 'lesson_schedule' -> 'slots') e
                   where e ->> 'subject' = p_args ->> 'subject') then
      return 'there are no trial slots for that subject; hand to staff';
    end if;
  end if;
  if p_name = 'hold_slot' then
    select * into s from slot where id = p_args ->> 'slot_id' and scope = l.slot_scope;
    if s.id is null then return 'no such slot; use a slot_id from find_slots'; end if;
    if s.subject is distinct from p_args ->> 'subject' then return 'that slot is for another subject'; end if;
    if not slot_free(s.id) then return 'that slot is taken; offer another free slot from find_slots'; end if;
    if s.starts_at < p_now + interval '24 hours' then return 'that slot starts within 24 hours; offer a later one'; end if;
    select string_agg(t.body, ' ') into v_body from turn t
     where t.conversation_id = (select conversation_id from turn where id = p_turn) and t.direction = 'in';
    v_named := array_append(named_subjects(coalesce(v_body, '')), l.subject);
    if not (s.subject = any (v_named)) then return 'the parent has not asked for that subject'; end if;
    if not level_fits(s.subject, l.year) then return 'that level does not fit the child''s school year; hand to staff'; end if;
    -- decision 009: only a date the parent named in their latest message
    select body into v_body from turn where id = p_turn;
    v_day := extract(day from s.starts_at at time zone l.tz);
    if v_body !~* ('(^|[^0-9])' || v_day || '(st|nd|rd|th)?([^0-9]|$)') then
      return 'the parent has not chosen this date in their latest message; offer the free slots and ask which date they want';
    end if;
  end if;
  if p_name = 'snooze' then
    begin v_until := (p_args ->> 'until')::date;
    exception when others then return 'until must be a date, YYYY-MM-DD'; end;
    if v_until is null then return 'until must be a date, YYYY-MM-DD'; end if;
    if v_until <= v_today then return 'the date must be after today'; end if;
    if v_until > v_today + interval '6 months' then
      return 'at most 6 months ahead: the latest date is ' || (v_today + interval '6 months')::date;
    end if;
  end if;
  return null;  -- lead_history, opt_out and hand_to_staff are always allowed
end $$;

create or replace function release_holds(p_lead bigint, p_status text, p_now timestamptz) returns void language sql as $$
  update hold set status = p_status, decided_at = p_now where lead_id = p_lead and status = 'active'
$$;

create or replace function set_staff(p_turn bigint, p_reason text, p_summary text, p_now timestamptz)
returns void language sql as $$
  update conversation c set outcome = 'staff', staff_reason = p_reason, staff_summary = left(p_summary, 1000)
   from turn t where t.id = p_turn and c.id = t.conversation_id;
  update lead l set status = 'staff' from turn t join conversation c on c.id = t.conversation_id
   where t.id = p_turn and l.id = c.lead_id;
$$;

create or replace function set_opted_out(p_turn bigint, p_now timestamptz) returns void language plpgsql as $$
declare v_lead bigint;
begin
  select c.lead_id into v_lead from turn t join conversation c on c.id = t.conversation_id where t.id = p_turn;
  update lead set status = 'opted_out', opted_out_at = coalesce(opted_out_at, p_now) where id = v_lead;
  update conversation set outcome = 'opted_out' where lead_id = v_lead;
  perform release_holds(v_lead, 'released', p_now);
end $$;

-- Runs one allowed tool call and returns its result for the model.
create or replace function run_tool(p_turn bigint, p_name text, p_args json, p_now timestamptz, p_facts json)
returns json language plpgsql as $$
declare l lead; c conversation; s slot; v json; v_hold slot;
begin
  select ld.* into l from turn t join conversation cv on cv.id = t.conversation_id join lead ld on ld.id = cv.lead_id
   where t.id = p_turn;
  select cv.* into c from turn t join conversation cv on cv.id = t.conversation_id where t.id = p_turn;
  if p_name = 'lead_history' then  -- the conversation's own lead only (N6): no id comes from the model
    select sl.* into v_hold from hold h join slot sl on sl.id = h.slot_id where h.lead_id = l.id and h.status = 'active';
    return json_build_object('first_name', split_part(l.name, ' ', 1), 'subject', l.subject, 'school_year', l.year,
      'time_zone', tz_label(l.tz), 'earlier', l.earlier,
      'held_slot', case when v_hold.id is null then null else slot_display(v_hold, l.tz) end);
  elsif p_name = 'read_facts' then
    return case p_args ->> 'section'
      when 'pricing' then ((p_facts -> 'pricing')::jsonb || jsonb_build_object('not_listed',
                             'subscription_per_subject_per_month is the subscription price. The facts do not say what the '
                             'subscription includes, so do not describe its contents. trial.includes is what the FREE TRIAL '
                             'includes, not the subscription.'))::json
      when 'subjects' then p_facts -> 'subjects'
      when 'schedule' then json_build_object('weekly_slots', p_facts -> 'lesson_schedule' -> 'slots',
                             'timezone', p_facts -> 'lesson_schedule' -> 'timezone',
                             'note', 'Use find_slots for dated free slots in the parent''s time zone.')
      when 'booking' then json_build_object('how', p_facts -> 'booking' -> 'how', 'channels', p_facts -> 'booking' -> 'channels',
                             'scope', p_facts -> 'booking' -> 'scope')
      when 'policies' then p_facts -> 'policies' end;
  elsif p_name = 'find_slots' then
    select coalesce(json_agg(json_build_object('slot_id', x.id, 'when', slot_display(x, l.tz)) order by x.starts_at), '[]')
      into v from (select * from slot
                    where scope = l.slot_scope and subject = p_args ->> 'subject' and slot_free(id)
                      and starts_at >= p_now + interval '24 hours' and starts_at < p_now + interval '28 days'
                    order by starts_at limit 6) x;
    return json_build_object('subject', p_args ->> 'subject', 'free_slots', v,
      'note', 'Times are already in the parent''s time zone; quote them as given.');
  elsif p_name = 'hold_slot' then
    select * into s from slot where id = p_args ->> 'slot_id';
    perform release_holds(l.id, 'released', p_now);           -- decision 009: a new hold moves the old one
    insert into hold (lead_id, slot_id, turn_id, expires_at) values (l.id, s.id, p_turn, p_now + interval '48 hours');
    update conversation set outcome = 'held' where id = c.id;
    return json_build_object('held', s.id, 'when', slot_display(s, l.tz), 'held_for', '48 hours',
      'status', 'held, not booked: staff confirm it by email', 'booked', false);
  elsif p_name = 'snooze' then
    update lead set status = 'snoozed', snooze_until = (p_args ->> 'until')::date where id = l.id;
    update conversation set outcome = 'snoozed' where id = c.id;
    perform release_holds(l.id, 'released', p_now);
    return json_build_object('snoozed_until', p_args ->> 'until');
  elsif p_name = 'opt_out' then
    perform set_opted_out(p_turn, p_now);
    return json_build_object('opted_out', true, 'note', 'Contact has stopped. No reply is sent.');
  elsif p_name = 'hand_to_staff' then
    perform set_staff(p_turn, coalesce(p_args ->> 'reason', 'other'), coalesce(p_args ->> 'summary', ''), p_now);
    return json_build_object('handed_to_staff', true);
  end if;
  return null;
end $$;

-- One step of the agent loop: record the model's message and cost, validate and run each tool call it
-- proposed (in one transaction), append the results, and say whether the loop is done.
drop function if exists agent_step(bigint, json, text, int, int, numeric, timestamptz, json, int, numeric);
create or replace function agent_step(p_turn bigint, p_message json, p_model text, p_in int, p_out int,
                                      p_cost numeric, p_now timestamptz, p_facts json,
                                      p_max_steps int default 6, p_cost_cap numeric default 0.05,
                                      p_opening json default null)   -- the first request's messages (first step only)
returns json language plpgsql as $$
declare
  v_uses json[]; u json; v_step int; v_why text; v_result json; v_results json[] := '{}';
  v_done boolean := false; v_ended text; v_text text; v_conv bigint; v_conv_cost numeric;
begin
  select steps, conversation_id into v_step, v_conv from turn where id = p_turn for update;
  insert into model_call (turn_id, stage, seq, model, input_tokens, output_tokens, cost_usd)
  values (p_turn, 'agent', (select count(*) + 1 from model_call where turn_id = p_turn and stage = 'agent'),
          p_model, p_in, p_out, p_cost);
  update turn set cost_usd = cost_usd + p_cost,
                  messages = (select json_agg(e order by n) from (
                                select e, n from json_array_elements(coalesce(messages, p_opening, '[]')) with ordinality m(e, n)
                                union all select p_message, 1e9) x)
   where id = p_turn;
  update conversation set cost_usd = cost_usd + p_cost where id = v_conv returning cost_usd into v_conv_cost;

  select array_agg(c -> 'toolUse') into v_uses from json_array_elements(p_message -> 'content') c where c -> 'toolUse' is not null;
  if v_uses is null then
    select string_agg(c ->> 'text', E'\n') into v_text from json_array_elements(p_message -> 'content') c where c ->> 'text' is not null;
    v_done := true; v_ended := 'reply';
  else
    foreach u in array v_uses loop
      v_step := v_step + 1;
      if v_step > p_max_steps then
        v_why := 'step limit reached';
        v_ended := 'step_limit';
      else
        v_why := validate_tool(p_turn, u ->> 'name', u -> 'input', p_now, p_facts);
      end if;
      v_result := null;
      if v_why is null then
        begin
          v_result := run_tool(p_turn, u ->> 'name', u -> 'input', p_now, p_facts);
          -- Converse needs an object in toolResult.json (read_facts(subjects) is a list)
          if v_result is not null and json_typeof(v_result) <> 'object' then
            v_result := json_build_object('items', v_result);
          end if;
        exception when unique_violation then
          v_why := 'that slot was just taken; offer another free slot';   -- index caught a race (N3)
        end;
      end if;
      insert into tool_call (turn_id, step, name, args, allowed, refusal, result)
      values (p_turn, v_step, coalesce(u ->> 'name', '?'), u -> 'input', v_why is null, v_why, v_result);
      v_results := v_results || json_build_object('toolResult', case when v_why is null
        then json_build_object('toolUseId', u ->> 'toolUseId', 'content', json_build_array(json_build_object('json', v_result)))
        else json_build_object('toolUseId', u ->> 'toolUseId', 'status', 'error',
                               'content', json_build_array(json_build_object('text', 'refused: ' || v_why))) end);
      if v_why is null and u ->> 'name' in ('opt_out', 'hand_to_staff') then
        v_done := true; v_ended := u ->> 'name';
      end if;
    end loop;
    update turn set steps = v_step,
                    messages = (select json_agg(e order by n) from (
                                  select e, n from json_array_elements(messages) with ordinality m(e, n)
                                  union all select json_build_object('role', 'user', 'content', array_to_json(v_results)), 1e9) x)
     where id = p_turn;
    if v_ended = 'step_limit' and not v_done then
      perform set_staff(p_turn, 'limit', 'The agent reached its step limit (' || p_max_steps || ' tool calls in one turn).', p_now);
      v_done := true;
    end if;
  end if;
  if not v_done and v_conv_cost >= p_cost_cap then
    perform set_staff(p_turn, 'limit', 'The conversation reached its cost cap ($' || p_cost_cap || ').', p_now);
    v_done := true; v_ended := 'cost_cap';
  end if;
  return json_build_object('turn_id', p_turn, 'done', v_done, 'ended_by', v_ended, 'final_text', v_text,
                           'steps', (select steps from turn where id = p_turn),
                           'messages', (select messages from turn where id = p_turn));
end $$;

-- decisions/010: one rewrite after a code claim-check block. The problems go back to the agent as a user
-- message stored with the turn's messages (so the next agent_step keeps the conversation valid); the caller
-- allows it once per turn. Returns the messages for the next request.
create or replace function agent_rewrite(p_turn bigint, p_problems json) returns json language plpgsql as $$
declare v_text text; v json;
begin
  select 'Your reply was not sent. The code checks found: ' || string_agg(x, '; ') ||
         '. Rewrite the whole reply using only times, dates, prices and links that the tools showed in this '
         'conversation, and do not repeat any time or date the parent suggested unless a tool showed it.'
    into v_text from json_array_elements_text(p_problems) x;
  update turn set messages = (select json_agg(e order by n) from (
                                select e, n from json_array_elements(coalesce(messages, '[]')) with ordinality m(e, n)
                                union all select json_build_object('role', 'user', 'content',
                                                 json_build_array(json_build_object('text', v_text))), 1e9) x)
   where id = p_turn
  returning messages into v;
  return json_build_object('messages', v, 'rewrite', true);
end $$;
