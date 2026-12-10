// ③ after the loop: a reply to check, an opt-out, or a person (hand_to_staff, step limit, cost cap).
const r = $input.first().json.r;
const reply = plainText(r.final_text).trim();   // checked and drafted as plain text
const messages = r.messages || [];
if (r.ended_by === 'reply' && reply) return [{ json: { route: 'agent', reply, ended_by: r.ended_by, messages } }];
if (r.ended_by === 'opt_out') return [{ json: { route: 'opted_out', reply: '', ended_by: r.ended_by } }];
return [{ json: { route: 'staff_agent', reply: '', ended_by: r.ended_by,
  staff_reason: r.ended_by === 'hand_to_staff' ? null : (r.ended_by === 'reply' ? 'empty reply' : 'limit') } }];
