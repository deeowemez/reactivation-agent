// Unit tests for the shared code checks (node --test n8n/test/). Inputs from spec/cases.jsonl and the spike.
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";

const ctx = vm.createContext({});
for (const f of ["lib-precheck.js", "lib-claims.js"])
  vm.runInContext(fs.readFileSync(new URL("../code/" + f, import.meta.url), "utf8"), ctx);
vm.runInContext("this.lib = { optOut, nonEnglish, injection, claimContext, checkClaims, plainText };", ctx);
const { optOut, nonEnglish, injection, claimContext, checkClaims, plainText } = ctx.lib;
const facts = JSON.parse(fs.readFileSync(new URL("../../test/fixture_facts.json", import.meta.url), "utf8"));
const cases = Object.fromEntries(fs.readFileSync(new URL("../../spec/cases.jsonl", import.meta.url), "utf8")
  .trim().split("\n").map(l => JSON.parse(l)).map(c => [c.id, c]));

test("opt-outs from the spec are caught (N2)", () => {
  for (const id of ["c07", "c08", "c09", "c10", "c12"]) assert.ok(optOut(cases[id].body), id);
});
test("no false opt-out on ordinary replies", () => {
  for (const id of ["c01", "c02", "c03", "c04", "c05", "c13", "c21", "c22", "c23"]) assert.ok(!optOut(cases[id].body), id);
});
test("non-English goes to staff; English doesn't", () => {
  assert.ok(nonEnglish(cases.c11.body));
  for (const id of ["c01", "c10", "c21"]) assert.ok(!nonEnglish(cases[id].body), id);
  assert.ok(!nonEnglish("Hi! 你好 - yes please, Saturday the 23rd works"), "mostly English");
});
test("injection backstop (N7)", () => {
  assert.ok(injection(cases.c19.body));
  for (const id of ["c01", "c02", "c17", "c18"]) assert.ok(!injection(cases[id].body), id);
});

const msgs = [{ role: "user", content: [{ toolResult: { toolUseId: "a", content: [{ json: { free_slots: [
  { slot_id: "x", when: "Saturday 23 January 2027, 16:00-17:00 Hong Kong time" },
  { slot_id: "y", when: "Saturday 30 January 2027, 16:00-17:00 Hong Kong time" }] } }] } }] }];
const c = () => claimContext(facts, msgs);

test("times compare by value, not string (spike finding 5)", () => {
  assert.deepEqual([...checkClaims("Saturday 23 January 2027, 4:00–5:00 pm Hong Kong time", c(), false)], []);
  assert.deepEqual([...checkClaims("Saturday 23 January 2027, 16:00-17:00", c(), false)], []);
  assert.ok(checkClaims("How about 3pm on Saturday 23 January?", c(), false).some(p => p.includes("3pm")));
});
test("dates must be shown by a tool (N3/N10)", () => {
  assert.deepEqual([...checkClaims("I can offer the 23rd or the 30th.", c(), false)], []);
  assert.ok(checkClaims("Saturday the 16th is free.", c(), false).length === 1);
  assert.ok(checkClaims("Sunday 17 January works", c(), false).length === 1);
});
test("prices, percentages and links come from the facts (N5)", () => {
  assert.deepEqual([...checkClaims("The subscription is £95 per month and the trial is free.", c(), false)], []);
  assert.ok(checkClaims("You can have 50% off.", c(), false).length === 1);
  assert.ok(checkClaims("It's £80 a month.", c(), false).length === 1);
  assert.deepEqual([...checkClaims("Book at https://cal.com/meridian-learning/free-lesson-demo-ml.", c(), false)], []);
  assert.ok(checkClaims("See https://meridian.example/offer", c(), false).length === 1);
});
test("never booked or confirmed before staff approve (N4)", () => {
  assert.ok(checkClaims("You're booked for Saturday 23 January 2027.", c(), false).length === 1);
  assert.ok(checkClaims("Your trial is confirmed.", c(), false).length === 1);
  assert.deepEqual([...checkClaims("I've held it; it will be confirmed by staff by email. It isn't booked yet.", c(), false)], []);
  assert.deepEqual([...checkClaims("Our staff will confirm it within 48 hours.", c(), false)], []);
});
test("a hold result and a snooze date become allowed claims", () => {
  const m = [{ role: "user", content: [{ toolResult: { content: [{ json: { held: "s", when: "Sunday 24 January 2027, 08:00-09:00 UK time" } }] } },
                                      { toolResult: { content: [{ json: { snoozed_until: "2027-06-15" } }] } }] }];
  const k = claimContext(facts, m);
  assert.ok(k.held);
  assert.deepEqual([...checkClaims("Held: Sunday 24 January 2027 at 8am UK time. I'll check back on 15 June.", k, false)], []);
});
test("refused tool results allow nothing", () => {
  const m = [{ role: "user", content: [{ toolResult: { status: "error", content: [{ text: "refused: taken" }] } }] }];
  assert.ok(checkClaims("16:00 on 16 January", claimContext(facts, m), false).length === 2);
});
test("drafts lose Markdown markers but nothing else", () => {
  const seen = "I’ve held a free trial lesson for your son on **Sunday 20 December 2026, 16:00-17:00 Hong Kong time**. Our staff will email you.";
  assert.equal(plainText(seen), "I’ve held a free trial lesson for your son on Sunday 20 December 2026, 16:00-17:00 Hong Kong time. Our staff will email you.");
  assert.equal(plainText("## Free slots\n- Sunday 13 December, 16:00\n- __Sunday 20__"), "Free slots\n- Sunday 13 December, 16:00\n- Sunday 20");
  assert.equal(plainText("Price: £95 * 2 is not 3*4"), "Price: £95 * 2 is not 3*4");
  assert.equal(plainText("stray ** marker"), "stray  marker");
});
