// Doc sync: a 1st round is a technical call only when its Doc line says "technical". Run: npm test
'use strict';
const test = require('node:test'), assert = require('node:assert');
const { parseDoc } = require('../api/sync-doc');

const team = [{ name: 'Gopi Krishna', email: 'g@x' }];
const doc = [
  'November 20, 2026 (Friday)',
  'Ravi Kumar (UK)(Java Developer) – Interview – Initrode – 4:00 PM IST – Duration: 60 Mins (1st Round)-gopi',
  'Sita Rao (UK)(Data Engineer) – Interview – Globex – 5:00 PM IST – Duration: 45 Mins (1st Round) technical-gopi',
  'Arjun Das (UK)(QA Lead) – Interview – Acme – 6:00 PM IST – Duration: 60 Mins (2nd Round)-gopi',
  'Meena Iyer (UK)(SRE) – Interview – Umbrella – 7:00 PM IST – Duration: 30 Mins-gopi'
].join('\n');
const rows = parseDoc(doc, team, ['Initrode', 'Globex', 'Acme', 'Umbrella'], '2026-11-20');
const by = n => rows.find(r => r.cand.startsWith(n));

test('parses all four lines', () => assert.equal(rows.length, 4));
test('plain 1st round is not technical', () => { assert.equal(by('Ravi').round, 'Round 1'); assert.equal(by('Ravi').tech, false) });
test('1st round that says "technical" is technical', () => { assert.equal(by('Sita').round, 'Round 1'); assert.equal(by('Sita').tech, true) });
test('2nd round is never flagged (it is technical by rank)', () => { assert.equal(by('Arjun').round, 'Round 2'); assert.equal(by('Arjun').tech, false) });
test('line with no round defaults to Round 1, not technical', () => { assert.equal(by('Meena').round, 'Round 1'); assert.equal(by('Meena').tech, false) });
test('no helper field leaks into the row', () => rows.forEach(r => assert.ok(!('t1' in r))));

// Only Round 2 and above, and 1st rounds that say technical (or coding ...) AND are 60 min or longer, are imported
const doc2 = [
  'November 21, 2026',
  'Nila Varma (UK)(Java Developer) – Interview – Initrode – 4:00 PM IST – Duration: 60 Mins (1st Round) technical needed-gopi',
  'Omar Shah (UK)(Data Engineer) – Interview – Globex – 5:00 PM IST – Duration: 1 hr (1st Round) coding-gopi',
  'Priya Nair (UK)(QA Lead) – Interview – Acme – 6:00 PM IST – Duration: 45 Mins (1st Round) technical-gopi',
  'Rahul Sen (UK)(SRE) – Interview – Umbrella – 7:00 PM IST – Duration: 90 Mins (1st Round)-gopi',
  'Tara Bose (UK)(SRE) – Interview – Umbrella – 8:00 PM IST (1st Round) technical-gopi',
  'Uma Pillai (UK)(SRE) – Interview – Acme – 9:00 PM IST – Duration: 30 Mins (2nd Round)-gopi',
  'Vikram Rao (UK)(SRE) – Interview – Globex – 9:30 PM IST – Duration: 30 Mins (Final Round)-gopi'
].join('\n');
const rows2 = parseDoc(doc2, team, ['Initrode', 'Globex', 'Acme', 'Umbrella'], '2026-11-21'), k = n => rows2.find(r => r.cand.startsWith(n)).keep;
test('1st round technical needed, 60 min: imported', () => assert.equal(k('Nila'), true));
test('1st round coding, 1 hr: imported', () => assert.equal(k('Omar'), true));
test('1st round technical, 45 min: left out', () => assert.equal(k('Priya'), false));
test('1st round 90 min, not technical: left out', () => assert.equal(k('Rahul'), false));
test('1st round technical, no duration written: left out', () => assert.equal(k('Tara'), false));
test('2nd round and Final: always imported', () => { assert.equal(k('Uma'), true); assert.equal(k('Vikram'), true) });
test('no mins helper leaks into the row', () => rows2.forEach(r => assert.ok(!('mins' in r))));
