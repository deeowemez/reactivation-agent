// ---- lib-claims (shared; inlined by n8n/build.py) ----
// Claim checks in code (decision 006): every price, percentage, time, date and link in a text must come
// from the facts or from a tool result of this conversation; "booked"/"confirmed" never before staff
// approve. Times are compared by value (4pm = 4:00 pm = 16:00), not as strings (decision 009).
const MONTHS = ["jan","feb","mar","apr","may","jun","jul","aug","sep","oct","nov","dec"];
const MONTH_RE = "(january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec)";
const mmdd = (m, d) => String(m).padStart(2, "0") + "-" + String(d).padStart(2, "0");
const toMin = (h, m) => ((h * 60 + m) % 1440 + 1440) % 1440;

// What tool results showed the parent: slot strings ("Saturday 23 January 2027, 16:00-17:00 Hong Kong
// time"), a held slot, a snooze date. Read from the Converse messages of this turn and earlier turns' text.
function claimContext(facts, messages) {
  const ctx = { prices: new Set(), times: new Set(), dates: new Set(), days: new Set(), links: new Set(),
                held: false };
  const p = facts.pricing || {};
  [p.subscription_per_subject_per_month, p.dropin_single_lesson, p.trial && p.trial.price,
   ...((facts.admissions_support || []).map(a => a.price))].filter(v => v !== undefined && v !== null)
    .forEach(v => ctx.prices.add(Number(v)));
  if (facts.booking && facts.booking.link) ctx.links.add(facts.booking.link.replace(/\/+$/, "").toLowerCase());
  const addWhen = w => {
    const m = String(w).match(/(\d{1,2}) ([A-Za-z]+) (\d{4}), (\d{2}):(\d{2})-(\d{2}):(\d{2})/);
    if (!m) return;
    const mo = MONTHS.indexOf(m[2].toLowerCase().slice(0, 3)) + 1;
    ctx.dates.add(mmdd(mo, +m[1])); ctx.days.add(+m[1]);
    ctx.times.add(toMin(+m[4], +m[5])); ctx.times.add(toMin(+m[6], +m[7]));
  };
  for (const msg of messages || []) for (const c of msg.content || []) {
    const r = c.toolResult && c.toolResult.status !== "error" ? (c.toolResult.content || [])[0] : null;
    const j = r && r.json;
    if (!j) continue;
    (j.free_slots || []).forEach(s => addWhen(s.when));
    if (j.held) { addWhen(j.when); ctx.held = true; }
    if (j.held_slot) addWhen(j.held_slot);
    if (j.snoozed_until) { const [y, mo, d] = j.snoozed_until.split("-").map(Number); ctx.dates.add(mmdd(mo, d)); ctx.days.add(d); }
  }
  return ctx;
}

function checkClaims(text, ctx, booked) {
  const problems = [];
  const t = String(text || "");
  const money = [...t.matchAll(/(?:£|\bGBP\s?|US\$|HK\$|S\$|\$|\bRM\s?)\s?(\d+(?:\.\d{1,2})?)/gi),
                 ...t.matchAll(/(\d+(?:\.\d{1,2})?)\s?(?:GBP\b|pounds?\b)/gi)];
  for (const m of money) if (!ctx.prices.has(Number(m[1]))) problems.push('price "' + m[0].trim() + '" is not in the facts');
  for (const m of t.matchAll(/\d+(?:\.\d+)?\s?(?:%|per ?cent\b)/gi)) problems.push('percentage "' + m[0] + '" is not in the facts');
  // a range shares its am/pm: "4:00-5:00 pm", "4 to 5pm"
  const AMPM = "(am|pm|a\\.m\\.|p\\.m\\.)(?![a-z])";
  const rangeRe = new RegExp("\\b(\\d{1,2})(?:[:.](\\d{2}))?\\s?(?:-|–|—|to)\\s?(\\d{1,2})(?:[:.](\\d{2}))?\\s?" + AMPM, "gi");
  let rest = t;
  for (const m of t.matchAll(rangeRe)) {
    const pm = m[5][0].toLowerCase() === "p";
    for (const [h0, mi0] of [[m[1], m[2]], [m[3], m[4]]]) {
      const h = (+h0 % 12) + (pm ? 12 : 0), mi = +(mi0 || 0);
      if (h <= 23 && mi <= 59 && !ctx.times.has(toMin(h, mi))) problems.push('time "' + m[0].trim() + '" was not shown by a tool');
    }
    rest = rest.replace(m[0], " ");
  }
  for (const m of rest.matchAll(/\b(\d{1,2})(?:[:.](\d{2}))?\s?(am|pm|a\.m\.|p\.m\.)(?![a-z])|\b(\d{1,2}):(\d{2})\b/gi)) {
    let h, mi;
    if (m[3]) { h = (+m[1] % 12) + (m[3][0].toLowerCase() === "p" ? 12 : 0); mi = +(m[2] || 0); }
    else { h = +m[4]; mi = +m[5]; }
    if (h > 23 || mi > 59) continue;
    if (!ctx.times.has(toMin(h, mi))) problems.push('time "' + m[0].trim() + '" was not shown by a tool');
  }
  const dates = [];
  for (const m of t.matchAll(new RegExp("\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?" + MONTH_RE + "\\b", "gi")))
    dates.push([m[0], MONTHS.indexOf(m[2].toLowerCase().slice(0, 3)) + 1, +m[1]]);
  for (const m of t.matchAll(new RegExp("\\b" + MONTH_RE + "\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b", "gi")))
    dates.push([m[0], MONTHS.indexOf(m[1].toLowerCase().slice(0, 3)) + 1, +m[2]]);
  for (const m of t.matchAll(/\b20\d{2}-(\d{2})-(\d{2})\b/g)) dates.push([m[0], +m[1], +m[2]]);
  for (const [raw, mo, d] of dates) if (d >= 1 && d <= 31 && !ctx.dates.has(mmdd(mo, d)))
    problems.push('date "' + raw + '" was not shown by a tool');
  for (const m of t.matchAll(/\b(?:the\s+)?(\d{1,2})(st|nd|rd|th)\b/gi)) if (!ctx.days.has(+m[1]))
    problems.push('date "' + m[0].trim() + '" was not shown by a tool');
  for (const m of t.matchAll(/\bhttps?:\/\/[^\s<>()"]+|\bwww\.[^\s<>()"]+/gi)) {
    const u = m[0].replace(/[.,;:!?]+$/, "").replace(/\/+$/, "").toLowerCase();
    if (![...ctx.links].some(l => u === l || u === l.replace(/^https?:\/\//, ""))) problems.push('link "' + m[0] + '" is not in the facts');
  }
  if (!booked) {
    for (const m of t.matchAll(/\b(booked|confirmed)\b/gi)) {
      const before = t.slice(Math.max(0, m.index - 30), m.index).toLowerCase();
      if (!/(not|n't|be|been|get|once|until|when|after|will|to be|before)\s+(?:\w+\s+)?$/.test(before))
        problems.push('says "' + m[0] + '" before staff approved a booking');
    }
  }
  return [...new Set(problems)];
}

// Drafts are plain-text email: Markdown the model adds (**bold**, __bold__, "# heading") would show as symbols.
// Removes only those markers; list dashes, numbers and every other character stay, so claims are unchanged.
function plainText(s) {
  return String(s || '')
    .replace(/\*\*(?=\S)([\s\S]*?\S)\*\*/g, '$1')
    .replace(/__(?=\S)([\s\S]*?\S)__/g, '$1')
    .replace(/^[ \t]{0,3}#{1,6}[ \t]+/gm, '')
    .replace(/\*\*|__/g, '');
}
