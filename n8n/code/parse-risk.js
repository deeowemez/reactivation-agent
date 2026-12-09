const cfg = $('config').first().json;
const r = $input.first().json;
// Fails closed: no answer from the risk check → treated as at risk (staff).
const x = toolInputOrNull(r, 'record_risk') || { at_risk: true, quote: 'risk check returned no result (' + (r && r.stopReason) + ')' };
return [{ json: { ...priced(cfg, cfg.risk_model, r), at_risk: x.at_risk !== false, quote: String(x.quote || '').slice(0, 300) } }];
