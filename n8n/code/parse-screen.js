const cfg = $('config').first().json;
const r = $input.first().json;
// Fails closed: no answer from screen → staff, with that as the reason.
const x = toolInputOrNull(r, 'record_screen') || { safety_flags: ['screen_failed'], opt_out: false, about_other_person: false,
  summary: 'screen returned no result (' + (r && r.stopReason) + ')' };
return [{ json: { ...priced(cfg, cfg.screen_model, r),
  safety_flags: Array.isArray(x.safety_flags) ? x.safety_flags : [], opt_out: x.opt_out === true,
  about_other_person: x.about_other_person === true,   // not a safety flag (decisions/010)
  summary: String(x.summary || '').slice(0, 200) } }];
