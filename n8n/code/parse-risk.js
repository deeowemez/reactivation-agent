const cfg = $('config').first().json;
const r = $input.first().json;
const x = toolInput(r, 'record_risk');
return [{ json: { ...priced(cfg, cfg.risk_model, r), at_risk: x.at_risk !== false, quote: String(x.quote || '').slice(0, 300) } }];
