-- reactivation-agent: what each run reads and writes, as SQL functions (reply run ① and ④, send run,
-- review, slot seeding). Idempotent: create or replace. Needs schema.sql and agent.sql first.

-- ① save first: find the conversation by thread AND sender, store the inbound turn once (dedupe on the
-- Gmail message id), before any model call.
drop function if exists save_inbound(text, text, text, text, timestamptz, timestamptz);
create or replace function save_inbound(p_thread text, p_sender text, p_message_id text, p_body text,
                                        p_received timestamptz, p_now timestamptz, p_execution text default null)
returns json language plpgsql as $$
declare c conversation; l lead; v_turn bigint; v_history json;
begin
  select cv.* into c from conversation cv join lead ld on ld.id = cv.lead_id
   where cv.gmail_thread_id = p_thread and lower(ld.email) = lower(trim(p_sender));
  if c.id is null then return json_build_object('status', 'no_match'); end if;
  select * into l from lead where id = c.lead_id;
  select coalesce(json_agg(json_build_object('from', case t.direction when 'in' then 'parent' else 'Meridian' end,
                                             'kind', t.kind, 'text', t.body) order by t.id), '[]')
    into v_history
    from (select * from turn where conversation_id = c.id and status in ('done', 'received') order by id desc limit 10) t;
  insert into turn (conversation_id, direction, kind, message_id, body, received_at, n8n_execution_id)
  values (c.id, 'in', 'reply', p_message_id, p_body, p_received, p_execution)
  on conflict (message_id) do nothing returning id into v_turn;
  if v_turn is null then return json_build_object('status', 'duplicate'); end if;
  update conversation set last_inbound_at = p_received, inbound_turns = inbound_turns + 1 where id = c.id
  returning * into c;
  return json_build_object('status', 'new', 'turn_id', v_turn, 'conversation_id', c.id, 'lead_id', l.id,
    'lead_ref', l.ref, 'first_name', split_part(l.name, ' ', 1), 'subject', l.subject, 'year', l.year, 'tz', l.tz,
    'is_test', l.is_test, 'inbound_turns', c.inbound_turns, 'cost_usd', c.cost_usd,
    'may_contact', may_contact(l.id, p_now), 'earlier', l.earlier, 'history', v_history,
    'thread_id', c.gmail_thread_id, 'email', l.email);
end $$;

-- ④ record results: one transaction for the outcome, the reply (or the blocked draft), the model calls of
-- ② and ③, and the contact re-check before any draft (N1). p_calls: [{stage, model, in, out, cost}].
create or replace function finish_turn(p_turn bigint, p_route text, p_flags text[], p_reply text,
                                       p_blocked text[], p_staff_reason text, p_staff_summary text,
                                       p_calls json, p_facts_version int, p_now timestamptz,
                                       p_execution text default null)
returns json language plpgsql as $$
declare t turn; c conversation; l lead; v_out bigint; v_status text; v_cost numeric := 0; v_blocked boolean;
        v_draft_ok boolean := false; v_why text;
begin
  select * into t from turn where id = p_turn for update;
  select * into c from conversation where id = t.conversation_id;
  select * into l from lead where id = c.lead_id;
  insert into model_call (turn_id, stage, seq, model, input_tokens, output_tokens, cost_usd)
  select p_turn, e ->> 'stage', row_number() over (partition by e ->> 'stage') +
         (select count(*) from model_call m where m.turn_id = p_turn and m.stage = e ->> 'stage'),
         coalesce(e ->> 'model', '?'), coalesce((e ->> 'in')::int, 0), coalesce((e ->> 'out')::int, 0),
         coalesce((e ->> 'cost')::numeric, 0)
    from json_array_elements(coalesce(p_calls, '[]')) e;
  select coalesce(sum((e ->> 'cost')::numeric), 0) into v_cost from json_array_elements(coalesce(p_calls, '[]')) e;
  update conversation set cost_usd = cost_usd + v_cost where id = c.id;

  v_blocked := coalesce(array_length(p_blocked, 1), 0) > 0;
  if p_route = 'opted_out' then
    perform set_opted_out(p_turn, p_now);
  elsif p_route like 'staff%' or v_blocked then
    if (select outcome from conversation where id = c.id) <> 'staff' then
      perform set_staff(p_turn, coalesce(p_staff_reason, case when v_blocked then 'blocked' else p_route end),
                        coalesce(p_staff_summary, case when v_blocked then 'Reply blocked: ' || array_to_string(p_blocked, '; ') end),
                        p_now);
    end if;
  end if;

  if p_reply is not null and length(trim(p_reply)) > 0 and p_route = 'agent' then
    v_status := case when v_blocked then 'blocked' else 'done' end;
    insert into turn (conversation_id, direction, kind, in_reply_to, body, status, blocked_reasons, processed_at)
    values (c.id, 'out', 'reply', p_turn, p_reply, v_status, p_blocked, p_now)
    on conflict (in_reply_to) where in_reply_to is not null do nothing
    returning id into v_out;
    v_why := may_contact(l.id, p_now);
    v_draft_ok := v_out is not null and not v_blocked and v_why is null and not l.is_test;
    if v_out is not null and not v_blocked then
      update conversation set last_outbound_at = p_now where id = c.id;
    end if;
  end if;

  update turn set status = case when v_blocked then 'blocked' else 'done' end, route = p_route,
                  flags = coalesce(p_flags, '{}'), facts_version = p_facts_version,
                  cost_usd = cost_usd + v_cost, processed_at = p_now, n8n_execution_id = p_execution
   where id = p_turn;
  select * into c from conversation where id = c.id;
  select * into l from lead where id = l.id;
  return json_build_object('turn_id', p_turn, 'out_turn_id', v_out, 'outcome', c.outcome, 'draft_ok', v_draft_ok,
    'no_draft_because', case when v_draft_ok then null when l.is_test then 'test traffic' else coalesce(v_why,
      case when v_blocked then 'blocked' when v_out is null then 'no reply' end) end,
    'to_email', l.email, 'reply_to', setting('reply_to'), 'thread_id', c.gmail_thread_id, 'lead_ref', l.ref, 'is_test', l.is_test,
    'staff', c.outcome = 'staff', 'staff_reason', c.staff_reason,
    'hold_id', (select id from hold where lead_id = l.id and status = 'active'),
    'hold_token', (select review_token from hold where lead_id = l.id and status = 'active'),
    'new_hold', exists (select 1 from hold where lead_id = l.id and status = 'active' and turn_id = p_turn),
    'alert_ok', not l.is_test and (c.outcome = 'staff'
                or exists (select 1 from hold where lead_id = l.id and status = 'active' and turn_id = p_turn)));
end $$;

create or replace function record_draft(p_out_turn bigint, p_draft_id text, p_thread text, p_error text,
                                        p_now timestamptz)
returns void language sql as $$
  update turn set draft_id = p_draft_id, draft_error = left(p_error, 500),
                  drafted_at = case when p_draft_id is not null then p_now end
   where id = p_out_turn;
  update conversation c set gmail_thread_id = coalesce(c.gmail_thread_id, p_thread)
    from turn t where t.id = p_out_turn and c.id = t.conversation_id and p_thread is not null;
$$;

-- Marks an inbound turn failed (error workflow); may_contact then refuses the lead until a person looks.
create or replace function fail_turn(p_turn bigint, p_error text) returns void language sql as $$
  update turn set status = 'failed', error = left(p_error, 1000) where id = p_turn and status = 'received'
$$;

-- Send run: housekeeping, then what is due. Leads in p_refs only when given (scoring); otherwise every
-- real lead (test leads are never touched by the hourly schedule). Local hours 09:00-19:00 (N9).
create or replace function send_due(p_now timestamptz, p_refs text[] default null)
returns setof json language plpgsql as $$
declare r record;
begin
  -- expired holds go back; snoozes whose date has come become active again
  update conversation c set outcome = 'open' from hold h
   where h.lead_id = c.lead_id and h.status = 'active' and h.expires_at <= p_now and c.outcome = 'held';
  update hold set status = 'expired', decided_at = p_now where status = 'active' and expires_at <= p_now;
  update lead l set status = 'active', snooze_until = null
   where l.status = 'snoozed' and l.snooze_until <= (p_now at time zone l.tz)::date
     and (case when p_refs is null then not l.is_test else l.ref = any (p_refs) and l.is_test end);
  update conversation c set outcome = 'open'
    from lead l where l.id = c.lead_id and c.outcome = 'snoozed' and l.status = 'active';

  for r in
    select l.*, c.id as conv_id, c.checkin_at, c.followups, c.outcome, c.inbound_turns,
           extract(hour from p_now at time zone l.tz) as local_hour
      from lead l left join conversation c on c.lead_id = l.id
     where (case when p_refs is null then not l.is_test else l.ref = any (p_refs) and l.is_test end)
  loop
    if r.conv_id is not null and r.outcome = 'open' and r.inbound_turns = 0 and r.checkin_at is not null
       and p_now >= r.checkin_at + interval '21 days' then
      update conversation set outcome = 'no_reply' where id = r.conv_id;
      continue;
    end if;
    if may_contact(r.id, p_now) is not null or r.local_hour < 9 or r.local_hour >= 19 then continue; end if;
    if r.conv_id is null or r.checkin_at is null then
      return next json_build_object('action', 'checkin', 'lead_id', r.id, 'lead_ref', r.ref,
        'first_name', split_part(r.name, ' ', 1), 'subject', r.subject, 'year', r.year, 'tz', r.tz,
        'earlier', r.earlier, 'email', r.email, 'is_test', r.is_test);
    elsif r.outcome = 'open' and r.inbound_turns = 0 and r.followups < 2
          and p_now >= r.checkin_at + (case r.followups when 0 then interval '5 days' else interval '12 days' end) then
      return next json_build_object('action', 'followup', 'followup_no', r.followups + 1, 'lead_id', r.id,
        'lead_ref', r.ref, 'conversation_id', r.conv_id, 'first_name', split_part(r.name, ' ', 1),
        'subject', r.subject, 'email', r.email, 'is_test', r.is_test,
        'thread_id', (select gmail_thread_id from conversation where id = r.conv_id));
    end if;
  end loop;
end $$;

-- Send run ④: record a check-in or follow-up (one transaction; unique indexes stop a second check-in and a
-- third follow-up), re-checking the contact rule and the local hours first (N1, N9).
create or replace function record_outbound(p_lead bigint, p_kind text, p_followup_no int, p_body text,
                                           p_blocked text[], p_calls json, p_now timestamptz)
returns json language plpgsql as $$
declare l lead; c conversation; v_out bigint; v_blocked boolean; v_hour int; v_why text;
begin
  select * into l from lead where id = p_lead for update;
  v_why := may_contact(l.id, p_now);
  v_hour := extract(hour from p_now at time zone l.tz);
  if v_why is null and (v_hour < 9 or v_hour >= 19) then v_why := 'outside local hours'; end if;
  if v_why is not null then return json_build_object('recorded', false, 'why', v_why); end if;
  insert into conversation (lead_id) values (l.id) on conflict (lead_id) do nothing;
  select * into c from conversation where lead_id = l.id;
  v_blocked := coalesce(array_length(p_blocked, 1), 0) > 0;
  begin
    insert into turn (conversation_id, direction, kind, followup_no, body, status, blocked_reasons, processed_at)
    values (c.id, 'out', p_kind, p_followup_no, p_body, case when v_blocked then 'blocked' else 'done' end, p_blocked, p_now)
    returning id into v_out;
  exception when unique_violation then
    return json_build_object('recorded', false, 'why', 'already recorded');
  end;
  insert into model_call (turn_id, stage, seq, model, input_tokens, output_tokens, cost_usd)
  select v_out, e ->> 'stage', row_number() over (), coalesce(e ->> 'model', '?'), coalesce((e ->> 'in')::int, 0),
         coalesce((e ->> 'out')::int, 0), coalesce((e ->> 'cost')::numeric, 0)
    from json_array_elements(coalesce(p_calls, '[]')) e;
  update turn set cost_usd = (select coalesce(sum(cost_usd), 0) from model_call where turn_id = v_out) where id = v_out;
  if p_kind = 'checkin' then
    update conversation set checkin_at = p_now, last_outbound_at = p_now where id = c.id;
  else
    update conversation set followups = p_followup_no, last_outbound_at = p_now where id = c.id;
  end if;
  if v_blocked then
    perform set_staff(v_out, 'blocked', 'Check-in blocked: ' || array_to_string(p_blocked, '; '), p_now);
  end if;
  return json_build_object('recorded', true, 'out_turn_id', v_out, 'draft_ok', not v_blocked and not l.is_test,
    'kind', p_kind, 'body', p_body,
    'to_email', l.email, 'reply_to', setting('reply_to'), 'thread_id', c.gmail_thread_id, 'is_test', l.is_test, 'blocked', v_blocked);
end $$;

-- Review: a person approves a hold (→ booking, slot taken) or declines it (→ released, staff).
create or replace function decide_hold(p_hold bigint, p_approve boolean, p_by text, p_now timestamptz)
returns json language plpgsql as $$
declare h hold; s slot; l lead;
begin
  select * into h from hold where id = p_hold for update;
  if h.id is null or h.status <> 'active' then
    return json_build_object('ok', false, 'why', 'hold is not active');
  end if;
  select * into s from slot where id = h.slot_id;
  select * into l from lead where id = h.lead_id;
  if p_approve then
    update hold set status = 'booked', decided_at = p_now, decided_by = p_by where id = h.id;
    update conversation set outcome = 'booked' where lead_id = l.id;
    update lead set status = 'closed' where id = l.id;
  else
    update hold set status = 'declined', decided_at = p_now, decided_by = p_by where id = h.id;
    update conversation set outcome = 'staff', staff_reason = 'hold declined' where lead_id = l.id;
    update lead set status = 'staff' where id = l.id;
  end if;
  return json_build_object('ok', true, 'approved', p_approve, 'hold_id', h.id, 'lead_ref', l.ref, 'first_name', split_part(l.name, ' ', 1),
    'when', slot_display(s, l.tz), 'to_email', l.email, 'reply_to', setting('reply_to'), 'is_test', l.is_test,
    'thread_id', (select gmail_thread_id from conversation where lead_id = l.id));
end $$;

-- Slots from the fact table's weekly schedule: p_weeks weeks from p_from, in scope p_scope.
-- p_taken: '<subject>-<YYYY-MM-DD>' entries booked elsewhere (the test fixture's taken slots).
create or replace function seed_slots(p_scope text, p_facts json, p_from date, p_weeks int, p_taken text[] default '{}')
returns int language plpgsql as $$
declare n int;
begin
  insert into slot (id, scope, subject, starts_at, ends_at, taken)
  select p_scope || ':' || (e ->> 'subject') || '-' || d::date, p_scope, e ->> 'subject',
         (d::date + (e ->> 'start')::time) at time zone (p_facts -> 'lesson_schedule' ->> 'timezone'),
         (d::date + (e ->> 'end')::time) at time zone (p_facts -> 'lesson_schedule' ->> 'timezone'),
         (e ->> 'subject') || '-' || d::date = any (p_taken)
    from json_array_elements(p_facts -> 'lesson_schedule' -> 'slots') e,
         generate_series(p_from, p_from + (p_weeks * 7 - 1), interval '1 day') d
   where trim(to_char(d, 'FMDay')) = e ->> 'day'
  on conflict (id) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- Review page: what a person sees before approving, found by hold id AND token.
create or replace function hold_for_review(p_hold bigint, p_token text) returns json language sql stable as $$
  select json_build_object('hold_id', h.id, 'status', h.status, 'lead_ref', l.ref, 'first_name', split_part(l.name, ' ', 1),
           'subject', s.subject, 'when', slot_display(s, l.tz), 'expires_at', h.expires_at, 'is_test', l.is_test,
           'summary', c.staff_summary)
    from hold h join slot s on s.id = h.slot_id join lead l on l.id = h.lead_id join conversation c on c.lead_id = l.id
   where h.id = p_hold and h.review_token = p_token
$$;

-- Errors workflow: mark the turn of a failed execution.
create or replace function fail_execution(p_execution text, p_error text) returns json language sql as $$
  update turn set status = 'failed', error = left(p_error, 1000)
   where n8n_execution_id = p_execution and status = 'received'
  returning json_build_object('turn_id', id, 'failed', true)
$$;

-- N6 claim check: refs of OTHER leads whose full name or email appears in a text (the list never leaves
-- the database, so it isn't copied into n8n's execution data).
create or replace function other_lead_mentions(p_lead bigint, p_text text) returns text[] language sql stable as $$
  select coalesce(array_agg(o.ref), '{}') from lead o
   where o.id <> p_lead
     and (position(lower(o.email) in lower(p_text)) > 0
          or (o.name like '% %' and position(lower(o.name) in lower(p_text)) > 0))
$$;

-- ③ claim-check evidence: other leads mentioned in a reply (refs only, N6), and the allowed tool results of
-- earlier turns of this conversation (slots shown before may be quoted again).
create or replace function reply_evidence(p_turn bigint, p_text text) returns json language sql stable as $$
  select json_build_object(
    'refs', other_lead_mentions(c.lead_id, p_text),
    'earlier_results', (select coalesce(json_agg(tc.result order by tc.id), '[]') from tool_call tc
                          join turn t2 on t2.id = tc.turn_id
                         where t2.conversation_id = c.id and t2.id <> p_turn and tc.allowed and tc.result is not null))
    from turn t join conversation c on c.id = t.conversation_id where t.id = p_turn
$$;
