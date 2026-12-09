// ③ verify runs only on a reply that passed the code checks (decisions/010): any unsupported claim → blocked.
const v = $('parse verify').first().json.unsupported || [];
return [{ json: { blocked: v.map(c => 'unsupported: ' + c) } }];
