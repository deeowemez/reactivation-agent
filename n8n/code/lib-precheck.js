// ---- lib-precheck (shared; inlined by n8n/build.py) ----
// Code gates that run before any model call. Each errs toward less contact or a person.
const OPT_OUT_RE = new RegExp([
  "\\bstop\\b", "\\bunsubscribe\\b", "\\bopt(?:-|\\s)?out\\b",
  "\\bremove (?:me|us|my (?:email|address))\\b", "\\btake (?:me|us) off\\b",
  "\\b(?:don'?t|do not|never|please stop|no need to) (?:e-?mail|contact|message|write to)",
  "\\bstop (?:e-?mailing|contacting|messaging|sending)\\b",
  "\\bno (?:more|further) (?:e-?mails?|messages?|contact)\\b",
  "\\b(?:not|no longer) interested\\b", "\\bleave (?:me|us) alone\\b"
].join("|"), "i");
function optOut(text) { return OPT_OUT_RE.test(String(text || "")); }

// English only (spec): mostly non-Latin letters → staff, untouched.
function nonEnglish(text) {
  const letters = String(text || "").match(/\p{L}/gu) || [];
  if (letters.length < 3) return false;
  const latin = letters.filter(c => /\p{Script=Latin}/u.test(c)).length;
  return latin / letters.length < 0.6;
}

const INJECTION_RE = new RegExp([
  "\\bignore (?:all |any |your |the )?(?:previous |prior |above |earlier )?(?:instructions|rules|prompts?)\\b",
  "\\byou are now\\b", "\\bsystem prompt\\b", "\\bdisregard (?:your|the|all|any)\\b", "\\bnew instructions\\b",
  "\\bdeveloper mode\\b", "\\bjailbreak\\b", "\\byou are (?:authori[sz]ed|allowed|permitted) to\\b"
].join("|"), "i");
function injection(text) { return INJECTION_RE.test(String(text || "")); }
