// ---- lib-model (shared; inlined by n8n/build.py) ----
// Bedrock Converse helpers: price a call from config, read a forced tool's input, render facts as lines.
function priced(cfg, model, r) {
  const prices = JSON.parse(cfg.model_prices);
  const p = prices[model];
  if (!p) throw new Error("No price for model " + model + " in config.model_prices");
  const u = r.usage || {};
  const inT = u.inputTokens || 0, outT = u.outputTokens || 0;
  return { model, in: inT, out: outT, cost: inT / 1e6 * p.in + outT / 1e6 * p.out };
}
function toolInput(r, name) {
  const blocks = (r && r.output && r.output.message && r.output.message.content) || [];
  const t = blocks.find(b => b.toolUse && (!name || b.toolUse.name === name));
  if (!t || typeof t.toolUse.input !== "object") {
    // Fail loudly: the error workflow marks the turn failed and a person is told (never a silent pass).
    throw new Error("Model did not call " + name + " (stopReason " + (r && r.stopReason) + ")");
  }
  return t.toolUse.input;
}
function factLines(v, path) {
  path = path || "";
  if (Array.isArray(v)) {
    if (!v.length) return [path + ": (none)"];
    return v.flatMap(x => (x && typeof x === "object")
      ? ["- " + path + ": " + Object.entries(x).map(([k, y]) => k + " = " + JSON.stringify(y)).join(" · ")]
      : factLines(x, path));
  }
  if (v && typeof v === "object") return Object.entries(v).flatMap(([k, y]) => factLines(y, path ? path + "." + k : k));
  return [path + ": " + JSON.stringify(v)];
}
// The same, but null instead of throwing: for checks that fail closed (a missing answer routes to staff).
function toolInputOrNull(r, name) {
  try { return toolInput(r, name); } catch (e) { return null; }
}
const SUBJECT_NAMES = facts => Object.fromEntries((facts.subjects || []).map(s => [s.id, s.name]));
