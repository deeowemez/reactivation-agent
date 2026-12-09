// ③ claim checks in code (N4, N5, N6, N10): facts + this conversation's tool results are the only sources.
const facts = $('load facts').first().json.doc;
const reply = $('loop result').first().json.reply;
const messages = $('loop result').first().json.messages || [];
const ev = $input.first().json.r || {};
const others = ev.refs || [];
// earlier turns' tool results count as shown too
const earlier = (ev.earlier_results || []).map(j => ({ role: 'user', content: [{ toolResult: { content: [{ json: j }] } }] }));
const ctx = claimContext(facts, [...earlier, ...messages]);
const problems = checkClaims(reply, ctx, false);
if (others.length) problems.push('mentions another lead (' + others.length + ')');
return [{ json: { reply, problems, evidence: [...earlier, ...messages].flatMap(m => (m.content || []))
  .filter(c => c.toolResult && c.toolResult.status !== 'error')
  .map(c => JSON.stringify((c.toolResult.content || [])[0].json)) } }];
