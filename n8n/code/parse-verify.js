const cfg = $('config').first().json;
const r = $input.first().json;
const x = toolInput(r, 'record_check');
// A question back to the parent asserts nothing (the verify prompt says to ignore them; the model sometimes
// doesn't). Code claim checks still run on the whole reply, so a price or date inside a question is caught.
const isQuestion = c => /\?\s*$/.test(String(c.claim || '').trim());
// A request to the parent, or a promise to act once they choose, with no number in it (the code claim
// checks see every number, price, date and link, so nothing checkable is dropped here).
const REQUEST = /\b(let (me|us) know|please (tell|reply|choose|pick|let|say)|tell (me|us) which|which (date|time|slot|one|of these)|would you like|if you('d| would) like|just reply|(I|we)('ll| will) (hold|reserve|check|look|be in touch|get in touch|contact|write|reach out)|touch base|check back|check in with)\b/i;
const isRequest = c => REQUEST.test(String(c.claim || '')) && !/\d/.test(String(c.claim || ''));
const unsupported = (x.claims || []).filter(c => c.supported !== true && !isQuestion(c) && !isRequest(c))
  .map(c => String(c.claim).slice(0, 200));
return [{ json: { ...priced(cfg, cfg.verify_model, r), unsupported, claims: x.claims || [] } }];
