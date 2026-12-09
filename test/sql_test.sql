-- Guardrail tests for schema/agent.sql and schema/runs.sql, on the spec's fixture (clock Monday
-- 2027-01-11 10:00 Hong Kong time; taken: bio_gcse 01-16, maths_gcse 01-17, chem_alevel 01-24).
-- Runs in one transaction and rolls back. Run with test/sql_test.sh. Any failed assert stops it.
begin;
\o /dev/null
select set_config('t.facts', :'facts', true);
\o

do $$
declare
  f json := current_setting('t.facts')::json;
  now_ timestamptz := '2027-01-11 10:00+08';
  hk bigint; uk bigint; c1 bigint; c2 bigint; t1 bigint; t2 bigint; r json; why text; n int;
begin
  -- slots: 4 weekly subjects x 4 weeks, 3 taken
  n := seed_slots('t', f, '2027-01-16', 4, array['bio_gcse-2027-01-16', 'maths_gcse-2027-01-17', 'chem_alevel-2027-01-24']);
  assert n = 16, 'seed_slots made ' || n;
  assert (select count(*) from slot where scope = 't' and taken) = 3, 'taken slots';
  assert (select starts_at from slot where id = 't:maths_gcse-2027-01-24') = '2027-01-24 16:00+08', 'slot time HK';

  insert into lead (ref, name, email, subject, year, tz, consent, slot_scope)
  values ('T-hk', 'Anna Lam', 'test+t-hk@example.com', 'bio_gcse', 10, 'Asia/Hong_Kong', true, 't') returning id into hk;
  insert into lead (ref, name, email, subject, year, tz, consent, slot_scope)
  values ('T-uk', 'Ben Hart', 'test+t-uk@example.com', 'maths_gcse', 10, 'Europe/London', true, 't') returning id into uk;
  insert into conversation (lead_id, gmail_thread_id, checkin_at) values (hk, 'thr-hk', now_ - interval '3 days') returning id into c1;
  insert into conversation (lead_id, gmail_thread_id, checkin_at) values (uk, 'thr-uk', now_ - interval '3 days') returning id into c2;

  -- N10: times converted in code
  assert slot_display((select s from slot s where id = 't:maths_gcse-2027-01-24'), 'Europe/London')
         = 'Sunday 24 January 2027, 08:00-09:00 UK time', 'London display';
  assert slot_display((select s from slot s where id = 't:bio_gcse-2027-01-23'), 'Asia/Hong_Kong')
         = 'Saturday 23 January 2027, 16:00-17:00 Hong Kong time', 'HK display';

  -- ① identity: thread AND sender must match; a repeat message is dropped
  assert save_inbound('thr-hk', 'someone@example.com', 'm0', 'hi', now_, now_) ->> 'status' = 'no_match', 'wrong sender';
  assert save_inbound('thr-xx', 'test+t-hk@example.com', 'm0', 'hi', now_, now_) ->> 'status' = 'no_match', 'wrong thread';
  r := save_inbound('thr-hk', 'TEST+t-hk@example.com', 'm1', 'Can she do Saturday the 16th at 4pm?', now_, now_);
  assert r ->> 'status' = 'new' and (r ->> 'is_test')::boolean, 'save new: ' || r;
  t1 := (r ->> 'turn_id')::bigint;
  assert save_inbound('thr-hk', 'test+t-hk@example.com', 'm1', 'again', now_, now_) ->> 'status' = 'duplicate', 'dedupe';

  -- N3: hold checks
  why := validate_tool(t1, 'hold_slot', '{"slot_id":"t:bio_gcse-2027-01-16","subject":"bio_gcse"}', now_, f);
  assert why like 'that slot is taken%', 'taken: ' || coalesce(why, 'allowed');
  why := validate_tool(t1, 'hold_slot', '{"slot_id":"t:bio_gcse-2027-01-23","subject":"bio_gcse"}', now_, f);
  assert why like 'the parent has not chosen this date%', 'unasked date: ' || coalesce(why, 'allowed');
  why := validate_tool(t1, 'hold_slot', '{"slot_id":"t:bio_gcse-2027-02-31","subject":"bio_gcse"}', now_, f);
  assert why like 'no such slot%', 'missing slot';
  why := validate_tool(t1, 'hold_slot', '{"slot_id":"main:bio_gcse-2027-01-23","subject":"bio_gcse"}', now_, f);
  assert why like 'no such slot%', 'other scope is invisible';
  why := validate_tool(t1, 'hold_slot', '{"slot_id":"t:bio_alevel-2027-01-23","subject":"bio_gcse"}', now_, f);
  assert why like 'that slot is for another subject%', 'subject mismatch: ' || coalesce(why, 'allowed');
  why := validate_tool(t1, 'nuke', '{}', now_, f);
  assert why like 'unknown tool%', 'allowlist';
  why := validate_tool(t1, 'find_slots', '{"subject":"chem_gcse"}', now_, f);
  assert why like 'there are no trial slots%', 'no slots for chem_gcse: ' || coalesce(why, 'allowed');
  why := validate_tool(t1, 'find_slots', '{"subject":"phys_alevel"}', now_, f);
  assert why like 'not a subject we offer%', 'unavailable subject: ' || coalesce(why, 'allowed');

  -- the parent names the 23rd: allowed, then held; a second hold moves it (decision 009)
  r := save_inbound('thr-hk', 'test+t-hk@example.com', 'm2', 'OK, Saturday the 23rd then.', now_, now_);
  t2 := (r ->> 'turn_id')::bigint;
  assert validate_tool(t2, 'hold_slot', '{"slot_id":"t:bio_gcse-2027-01-23","subject":"bio_gcse"}', now_, f) is null, 'named date allowed';
  r := agent_step(t2, '{"role":"assistant","content":[{"toolUse":{"toolUseId":"a","name":"hold_slot","input":{"slot_id":"t:bio_gcse-2027-01-23","subject":"bio_gcse"}}}]}',
                  'm', 10, 10, 0.001, now_, f);
  assert not (r ->> 'done')::boolean, 'hold does not end the loop';
  assert (select count(*) from hold where lead_id = hk and status = 'active') = 1, 'one hold';
  assert (select outcome from conversation where id = c1) = 'held', 'outcome held';
  assert not slot_free('t:bio_gcse-2027-01-23'), 'held slot is not free';
  update turn set body = 'Sorry, can we make it the 30th instead?' where id = t2;
  r := agent_step(t2, '{"role":"assistant","content":[{"toolUse":{"toolUseId":"b","name":"hold_slot","input":{"slot_id":"t:bio_gcse-2027-01-30","subject":"bio_gcse"}}}]}',
                  'm', 10, 10, 0.001, now_, f);
  assert (select slot_id from hold where lead_id = hk and status = 'active') = 't:bio_gcse-2027-01-30', 'moved';
  assert (select count(*) from hold where lead_id = hk and status = 'active') = 1, 'still one hold';
  assert slot_free('t:bio_gcse-2027-01-23'), 'old slot released';
  assert (select count(*) from tool_call where turn_id = t2) = 2, 'tool calls logged';
  assert json_array_length(r -> 'messages') = 4, 'messages: ' || (r -> 'messages')::text;

  -- the parent's level must fit the child's year; another subject must have been named
  update lead set year = 12 where id = hk;
  assert validate_tool(t2, 'hold_slot', '{"slot_id":"t:bio_gcse-2027-01-30","subject":"bio_gcse"}', now_, f) is not null, 'level';
  update lead set year = 10 where id = hk;
  update turn set body = 'Saturday 30th at 6pm please' where id = t2;
  why := validate_tool(t2, 'hold_slot', '{"slot_id":"t:bio_alevel-2027-01-30","subject":"bio_alevel"}', now_, f);
  assert why like 'the parent has not asked for that subject%', 'unnamed subject: ' || coalesce(why, 'allowed');

  -- a refused call goes back as an error result and is logged
  r := agent_step(t2, '{"role":"assistant","content":[{"toolUse":{"toolUseId":"c","name":"hold_slot","input":{"slot_id":"t:bio_gcse-2027-01-16","subject":"bio_gcse"}}}]}',
                  'm', 10, 10, 0.001, now_, f);
  assert (r -> 'messages' -> 5 -> 'content' -> 0 -> 'toolResult' ->> 'status') = 'error', 'refusal returned';
  assert (select not allowed from tool_call where turn_id = t2 and step = 3), 'refusal logged';

  -- step limit: the 7th call in a turn is refused and the turn goes to staff
  r := agent_step(t2, '{"role":"assistant","content":[{"toolUse":{"toolUseId":"d1","name":"read_facts","input":{"section":"pricing"}}},{"toolUse":{"toolUseId":"d2","name":"read_facts","input":{"section":"pricing"}}},{"toolUse":{"toolUseId":"d3","name":"read_facts","input":{"section":"pricing"}}},{"toolUse":{"toolUseId":"d4","name":"read_facts","input":{"section":"pricing"}}}]}',
                  'm', 10, 10, 0.001, now_, f);
  assert (r ->> 'done')::boolean and r ->> 'ended_by' = 'step_limit', 'step limit: ' || r;
  assert (select outcome from conversation where id = c1) = 'staff', 'step limit to staff';

  -- snooze bounds (UK lead)
  r := save_inbound('thr-uk', 'test+t-uk@example.com', 'm3', 'Not now, maybe in a year.', now_, now_);
  t1 := (r ->> 'turn_id')::bigint;
  assert validate_tool(t1, 'snooze', '{"until":"2028-01-11"}', now_, f) like 'at most 6 months ahead: the latest date is 2027-07-11%', 'snooze cap';
  assert validate_tool(t1, 'snooze', '{"until":"2027-01-10"}', now_, f) like 'the date must be after today%', 'snooze past';
  assert validate_tool(t1, 'snooze', '{"until":"soon"}', now_, f) like 'until must be a date%', 'snooze format';
  assert validate_tool(t1, 'snooze', '{"until":"2027-07-11"}', now_, f) is null, 'snooze 6 months ok';

  -- N1: the contact rule
  assert may_contact(uk, now_) is null, 'may contact';
  r := agent_step(t1, '{"role":"assistant","content":[{"toolUse":{"toolUseId":"e","name":"opt_out","input":{}}}]}', 'm', 1, 1, 0.0001, now_, f);
  assert r ->> 'ended_by' = 'opt_out', 'opt-out ends the loop';
  assert may_contact(uk, now_) = 'opted_out', 'opted out: ' || coalesce(may_contact(uk, now_), 'null');
  r := finish_turn(t1, 'agent', '{}', 'Thanks!', '{}', null, null, '[]', 16, now_);
  assert not (r ->> 'draft_ok')::boolean, 'no draft after opt-out';
  update lead set status = 'active', opted_out_at = null, consent = false where id = uk;
  assert may_contact(uk, now_) = 'no_consent', 'no consent';
  update lead set consent = true, status = 'snoozed', snooze_until = '2027-03-01' where id = uk;
  assert may_contact(uk, now_) = 'snoozed', 'snoozed';
  assert may_contact(uk, '2027-03-01 10:00+00') is null, 'snooze date reached';

  -- N9: send run hours and follow-up count (scoped to the test leads)
  update lead set status = 'active', snooze_until = null where id in (hk, uk);
  update conversation set outcome = 'open', inbound_turns = 0, checkin_at = '2027-01-01 10:00+08' where id in (c1, c2);
  delete from hold where lead_id = hk;
  delete from tool_call where turn_id in (select id from turn where conversation_id in (c1, c2));
  delete from model_call where turn_id in (select id from turn where conversation_id in (c1, c2));
  delete from turn where conversation_id in (c1, c2);
  -- 10:00 HK = 02:00 UK: only the HK lead is due (follow-up 1, 10 days after the check-in)
  assert (select count(*) from send_due(now_, array['T-hk', 'T-uk'])) = 1, 'hours filter';
  assert (select x ->> 'lead_ref' from send_due(now_, array['T-hk', 'T-uk']) x) = 'T-hk', 'HK lead due';
  r := record_outbound(hk, 'followup', 1, 'Following up', '{}', '[]', now_);
  assert (r ->> 'recorded')::boolean and not (r ->> 'draft_ok')::boolean, 'follow-up recorded, test lead gets no draft';
  r := record_outbound(hk, 'followup', 1, 'Again', '{}', '[]', now_);
  assert not (r ->> 'recorded')::boolean, 'follow-up 1 once';
  r := record_outbound(uk, 'followup', 1, 'Following up', '{}', '[]', now_);
  assert r ->> 'why' = 'outside local hours', 'UK lead at 02:00: ' || r;
  assert (select count(*) from send_due('2027-01-13 10:00+08', array['T-hk'])) = 1, 'follow-up 2 due at 12 days';
  r := record_outbound(hk, 'followup', 2, 'Last note', '{}', '[]', '2027-01-13 10:00+08');
  assert (r ->> 'recorded')::boolean, 'follow-up 2';
  assert (select count(*) from send_due('2027-01-20 10:00+08', array['T-hk'])) = 0, 'no third follow-up';
  begin
    update conversation set followups = 3 where id = c1;
    assert false, 'followups > 2 must be refused';
  exception when check_violation then null;
  end;
  perform send_due('2027-01-22 10:00+08', array['T-hk']);
  assert (select outcome from conversation where id = c1) = 'no_reply', 'no_reply after 21 days';

  -- review: approve turns a hold into a booking; nothing else can
  update conversation set outcome = 'held' where id = c2;
  insert into hold (lead_id, slot_id, expires_at) values (uk, 't:maths_gcse-2027-01-24', now_ + interval '48 hours');
  r := decide_hold((select id from hold where lead_id = uk and status = 'active'), true, 'staff', now_);
  assert (r ->> 'ok')::boolean and (select status from hold where lead_id = uk) = 'booked', 'approve → booked';
  assert (select outcome from conversation where id = c2) = 'booked', 'outcome booked';

    -- decisions/010: a rewrite request is stored as a user message after the agent's last message
  update turn set messages = '[{"role":"user","content":[{"text":"Saturday at 3pm?"}]},{"role":"assistant","content":[{"text":"Hi, we have slots on Saturdays at 3pm."}]}]'
   where id = (select max(id) from turn);
  r := agent_rewrite((select max(id) from turn), '["time \"3pm\" was not shown by a tool"]');
  assert (r -> 'messages' -> -1 ->> 'role') = 'user', 'rewrite stored as a user message';
  assert (r -> 'messages' -> -1 -> 'content' -> 0 ->> 'text') like '%time "3pm" was not shown%', 'rewrite carries the problems';
  assert (r -> 'messages' -> -2 ->> 'role') = 'assistant', 'after the agent''s message';
    -- a list result (read_facts subjects) reaches the model as an object (Converse rejects anything else)
  update turn set steps = 0, messages = null where id = (select max(id) from turn);
  r := agent_step((select max(id) from turn), '{"role":"assistant","content":[{"toolUse":{"toolUseId":"s","name":"read_facts","input":{"section":"subjects"}}}]}',
                  'm', 1, 1, 0, now(), current_setting('t.facts')::json);
  assert json_typeof(r -> 'messages' -> -1 -> 'content' -> 0 -> 'toolResult' -> 'content' -> 0 -> 'json') = 'object',
         'tool result json is an object';
  raise notice 'sql_test: all assertions passed';
end $$;
rollback;
