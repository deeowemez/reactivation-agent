// ③ the model's message (tool calls and/or the final text) and its cost; agent_step records both.
const cfg = $('config').first().json;
const r = $input.first().json;
const message = r && r.output && r.output.message;
if (!message || !Array.isArray(message.content)) throw new Error('Agent turn returned no message (stopReason ' + (r && r.stopReason) + ')');
// opening: the first request's messages; agent_step stores them only on the turn's first step
const opening = $('build agent request').first().json.requestBody.messages;
return [{ json: { message: { role: 'assistant', content: message.content }, opening, ...priced(cfg, cfg.agent_model, r) } }];
