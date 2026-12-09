// ③ any code problem or unsupported claim → the reply is blocked and goes to staff with the draft.
const code = $('claim checks').first().json.problems || [];
const v = $('parse verify').first().json.unsupported || [];
return [{ json: { blocked: [...code, ...v.map(c => 'unsupported: ' + c)] } }];
