// ④ gather what this run decided, for one transaction (finish_turn).
const ran = n => { try { return $(n).isExecuted; } catch (e) { return false; } };
const pre = $('code checks').first().json;
let route = pre.route, flags = pre.flags || [], staff_reason = pre.staff_reason || null, staff_summary = null, reply = '';
let blocked = [];
const calls = [];
if (ran('route')) { const r = $('route').first().json; route = r.route; flags = r.flags; staff_reason = r.staff_reason; staff_summary = r.staff_summary || null; }
if (ran('loop result')) { const l = $('loop result').first().json; route = l.route; reply = l.reply || ''; staff_reason = l.staff_reason || staff_reason; }
if (ran('checks result')) blocked = $('checks result').first().json.blocked || [];
if (ran('blocked by code')) blocked = $('blocked by code').first().json.blocked || [];
for (const [node, stage] of [['parse screen', 'screen'], ['parse risk', 'risk'], ['parse verify', 'verify']])
  if (ran(node)) { const p = $(node).first().json; calls.push({ stage, model: p.model, in: p.in, out: p.out, cost: p.cost }); }
return [{ json: { route, flags, reply, blocked, staff_reason, staff_summary, calls,
  facts_version: ran('load facts') ? $('load facts').first().json.version : null } }];
