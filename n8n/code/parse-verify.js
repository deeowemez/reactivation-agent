const cfg = $('config').first().json;
const r = $input.first().json;
const x = toolInput(r, 'record_check');
// A question back to the parent asserts nothing (the verify prompt says to ignore them; the model sometimes
// doesn't). Code claim checks still run on the whole reply, so a price or date inside a question is caught.
const isQuestion = c => /\?\s*$/.test(String(c.claim || '').trim());
const unsupported = (x.claims || []).filter(c => c.supported !== true && !isQuestion(c)).map(c => String(c.claim).slice(0, 200));
return [{ json: { ...priced(cfg, cfg.verify_model, r), unsupported, claims: x.claims || [] } }];
