// Send run: claim checks on the check-in (no tool results: only the facts' prices count), then a fixed
// footer added by code, so the way to opt out never depends on the model.
const cfg = $('config').first().json;
const facts = $('load facts').first().json.doc;
const d = $('build check-in request').item.json.d;
// Fails closed: no check-in text from the model → blocked (staff), never drafted.
const x = toolInputOrNull($json, 'record_checkin') || { body: '', failed: true };
const FOOTER = "\n\nIf you'd rather not hear from us again, just reply and say so.";
const body = String(x.body || '').trim() + FOOTER;
const problems = x.failed ? ['check-in writer returned no result (' + $json.stopReason + ')'] : checkClaims(body, claimContext(facts, []), false);
const call = { stage: 'checkin', ...priced(cfg, cfg.checkin_model, $json) };
return { json: { d, kind: 'checkin', followup_no: null, body, blocked: problems, calls: [call],
  subject: 'A quick check-in from Meridian Tutors' } };
