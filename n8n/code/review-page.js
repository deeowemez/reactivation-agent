// Review page (GET): what a person checks before turning a hold into a booking. The link's key is the
// hold id AND its random token. No customer email text is shown, only the slot and the summary.
const h = $json.r;
const q = $('review page webhook').first().json.query || {};
const esc = s => String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
let html;
if (!h) html = '<p>This review link is not valid.</p>';
else if (h.status !== 'active') html = '<p>This hold is already <b>' + esc(h.status) + '</b>. Nothing to do.</p>';
else html = '<h2>Trial slot held for ' + esc(h.first_name) + ' (' + esc(h.lead_ref) + ')</h2>' +
  '<p><b>' + esc(h.when) + '</b> · ' + esc(h.subject) + '</p><p>Held until ' + esc(h.expires_at) + '.</p>' +
  (h.is_test ? '<p><i>Test lead: no confirmation draft will be made.</i></p>' : '') +
  '<form method="post"><input type="hidden" name="hold" value="' + esc(q.hold) + '"><input type="hidden" name="t" value="' + esc(q.t) + '">' +
  '<button name="action" value="approve">Approve: book it and draft the confirmation</button> ' +
  '<button name="action" value="decline">Decline: release it, I\'ll handle this lead</button></form>';
return [{ json: { html: '<!doctype html><meta charset="utf-8"><title>Meridian: review a held slot</title><body style="font-family:sans-serif;max-width:40em;margin:2em auto">' + html + '</body>' } }];
