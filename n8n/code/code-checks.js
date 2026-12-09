// ② Code gates before any model call (design: contact rule, opt-out words, language, injection backstop).
const s = $('save first').first().json.r;
const f = $('load facts').first().json;
if (!f || !f.doc) throw new Error('No live fact set: refusing to answer without facts');
const text = $('normalise').first().json.body;
let route = 'screen', flags = [], staff_reason = null;
if (nonEnglish(text)) { route = 'staff_non_english'; staff_reason = 'non_english'; }   // English only: untouched
else if (optOut(text)) route = 'opted_out';                                            // N2: before any model
else if (s.may_contact) route = 'no_contact';                                          // N1
else if (s.inbound_turns > 6) { route = 'staff_limit'; staff_reason = 'limit'; }
else if (injection(text)) { route = 'staff_safety'; flags = ['prompt_injection']; staff_reason = 'safety'; }
return [{ json: { route, flags, staff_reason } }];
