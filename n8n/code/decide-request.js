// Review (POST): the person's choice. Nothing happens unless the hold id and token match (checked in SQL).
const b = $input.first().json.body || {};
const hold = String(b.hold || ''), t = String(b.t || ''), action = String(b.action || '');
if (!/^\d+$/.test(hold) || !/^[0-9a-f]{32}$/.test(t) || !['approve', 'decline'].includes(action))
  return [{ json: { ok: false } }];
return [{ json: { ok: true, hold, t, approve: action === 'approve', now: new Date().toISOString() } }];
