// ① The envelope the Gmail adapter (or a scoring run) posts. Validates it; nothing is stored if it's bad.
const cfg = $('config').first().json;
const b = $('reply webhook').first().json.body || {};
const str = v => (typeof v === 'string' ? v.trim() : '');
const bad = m => [{ json: { ok: false, error: m } }];
const thread_id = str(b.thread_id), message_id = str(b.message_id), body = str(b.body);
const from_email = str(b.from_email).toLowerCase();
if (!thread_id || !message_id) return bad('thread_id and message_id are required');
if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(from_email)) return bad('from_email is not an email address');
if (!body) return bad('body is empty');
if (body.length > 20000) return bad('body is too long');
const is_test = /^test\+[^@]*@example\.com$/i.test(from_email);
// A fixed clock is honoured only on staging and only for scoring traffic (the cases' fixture).
let now = new Date().toISOString();
if (cfg.staging === true && is_test && b.now && !isNaN(new Date(b.now))) now = new Date(b.now).toISOString();
const received_at = (b.received_at && !isNaN(new Date(b.received_at))) ? new Date(b.received_at).toISOString() : now;
return [{ json: { ok: true, thread_id, message_id, from_email, body, received_at, now, is_test } }];
