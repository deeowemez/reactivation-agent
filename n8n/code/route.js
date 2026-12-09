// ② route (code decides): any flag from screen or risk check → staff before the agent runs (N7);
// a screened opt-out wish → opt-out (the model can add an opt-out, never remove one).
const sc = $('parse screen').first().json, rk = $('parse risk').first().json;
const flags = [...new Set([...(sc.safety_flags || []), ...(rk.at_risk ? ['child_wellbeing'] : [])])];
if (flags.length) return [{ json: { route: 'staff_safety', flags, staff_reason: 'safety',
  staff_summary: 'Safety: ' + flags.join(', ') + (rk.at_risk && rk.quote ? ' (risk check quoted: "' + rk.quote + '")' : '') } }];
if (sc.opt_out) return [{ json: { route: 'opted_out', flags: [], staff_reason: null } }];
return [{ json: { route: 'agent', flags: [], staff_reason: null } }];
