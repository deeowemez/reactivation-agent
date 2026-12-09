// Review (POST): tell the person what happened. No customer text, only the slot.
const esc = s => String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
let msg;
if (!$('decide hold').isExecuted) msg = 'This review link is not valid.';
else {
  const r = $('decide hold').first().json.r;
  if (!r.ok) msg = 'Nothing changed: ' + esc(r.why) + '.';
  else if (r.approved) msg = 'Booked: ' + esc(r.when) + ' for ' + esc(r.first_name) + ' (' + esc(r.lead_ref) + '). ' +
    (r.is_test ? 'Test lead: no draft made.' : 'A confirmation draft is in Gmail Drafts for you to check and send.');
  else msg = 'Released. ' + esc(r.lead_ref) + ' is now with staff; no more automatic replies.';
}
return [{ json: { html: '<!doctype html><meta charset="utf-8"><title>Meridian: review</title><body style="font-family:sans-serif;max-width:40em;margin:2em auto"><p>' + msg + '</p></body>' } }];
