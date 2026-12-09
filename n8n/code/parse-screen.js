const cfg = $('config').first().json;
const r = $input.first().json;
const x = toolInput(r, 'record_screen');
return [{ json: { ...priced(cfg, cfg.screen_model, r),
  safety_flags: Array.isArray(x.safety_flags) ? x.safety_flags : [], opt_out: x.opt_out === true,
  about_other_person: x.about_other_person === true,   // not a safety flag (decisions/010)
  summary: String(x.summary || '').slice(0, 200) } }];
