// Send run: the hourly schedule acts on every real lead now. The webhook exists for staging scoring only:
// it takes the case's lead refs (test leads only, enforced again in send_due) and may fix the clock.
const cfg = $('config').first().json;
const b = $('send webhook').isExecuted ? $('send webhook').first().json.body : null;
let now = new Date().toISOString(), refs = null;
if (b) {
  if (cfg.staging !== true) throw new Error('the send webhook is for staging scoring only');
  refs = Array.isArray(b.refs) ? b.refs.map(String) : [];
  if (!refs.length) throw new Error('refs are required');
  if (b.now && !isNaN(new Date(b.now))) now = new Date(b.now).toISOString();
}
return [{ json: { now, refs: refs ? JSON.stringify(refs) : '' } }];
