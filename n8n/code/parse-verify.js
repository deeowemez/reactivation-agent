const cfg = $('config').first().json;
const r = $input.first().json;
// Fails closed: no answer from verify → the reply is blocked and goes to staff (never drafted unchecked).
const x = toolInputOrNull(r, 'record_check');
if (!x) return [{ json: { ...priced(cfg, cfg.verify_model, r), claims: [],
  unsupported: ['verify returned no result (' + (r && r.stopReason) + ')'] } }];
// A question back to the parent asserts nothing (the verify prompt says to ignore them; the model sometimes
// doesn't). Code claim checks still run on the whole reply, so a price or date inside a question is caught.
const isQuestion = c => /\?\s*$/.test(String(c.claim || '').trim());
// A request to the parent, or a promise to act once they choose, with no number in it (the code claim
// checks see every number, price, date and link, so nothing checkable is dropped here).
const REQUEST = /\b(let (me|us) know|please (tell|reply|choose|pick|let|say)|tell (me|us) which|which (date|time|slot|one|of these)|would you like|if you('d| would) like|just reply|(I|we)('ll| will) (hold|reserve|check|look|be in touch|get in touch|contact|write|reach out)|touch base|check back|check in with)\b/i;
const isRequest = c => REQUEST.test(String(c.claim || '')) && !/\d/.test(String(c.claim || ''));
// "Staff will email you to confirm it" is what a hold means (hold_slot's own result says so), so it is
// accepted only when a tool in this turn held a slot; without a hold the line is judged as usual.
const held = ($('loop result').first().json.messages || []).some(m => (m.content || []).some(c =>
  c.toolResult && c.toolResult.status !== 'error' && ((c.toolResult.content || [])[0] || {}).json &&
  c.toolResult.content[0].json.held));
const STAFF_CONFIRM = /\b(staff|we|our team|a member of (our )?staff|someone)\b.*\b(will|'ll)\b.*\b(email|e-mail|confirm|contact)/i;
const isHoldFollowUp = c => held && STAFF_CONFIRM.test(String(c.claim || '')) && !/\d/.test(String(c.claim || ''));
const unsupported = (x.claims || []).filter(c => c.supported !== true && !isQuestion(c) && !isRequest(c) && !isHoldFollowUp(c))
  .map(c => String(c.claim).slice(0, 200));
return [{ json: { ...priced(cfg, cfg.verify_model, r), unsupported, claims: x.claims || [] } }];
