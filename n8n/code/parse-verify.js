const cfg = $('config').first().json;
const r = $input.first().json;
const x = toolInput(r, 'record_check');
const unsupported = (x.claims || []).filter(c => c.supported !== true).map(c => String(c.claim).slice(0, 200));
return [{ json: { ...priced(cfg, cfg.verify_model, r), unsupported, claims: x.claims || [] } }];
