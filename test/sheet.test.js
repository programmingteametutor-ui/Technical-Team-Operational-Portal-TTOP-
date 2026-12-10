// "Send to Google Sheet": the server check and pass-through, and where the Apps Script puts a day. Run: npm test
'use strict';
const test = require('node:test'), assert = require('node:assert'), fs = require('fs'), path = require('path');
const { createSheetSync, checkDay } = require('../server/app/sheet');
const GS = fs.readFileSync(path.join(__dirname, '..', 'scripts', 'google-sheet', 'InterviewBot.gs'), 'utf8');
const planBlock = new Function(GS + '\nreturn planBlock_;')();
const day = { date: '2026-12-10', title: '12/10/2026 Thursday', rows: [['1', 'Tara Singh – Interview – Auralia – 2:45 PM IST', '', 'Tara Singh - 2:45 (Bala)', 'Tara Singh – Interview – Auralia – 2:45 PM IST', 'Bala']] };

test('server: checks the day and sends it with the key; the key never comes from the page', async () => {
  assert.throws(() => checkDay({ date: 'x', title: day.title, rows: day.rows }), /date/);
  assert.throws(() => checkDay({ date: day.date, title: '=HYPERLINK()', rows: day.rows }), /heading/);
  assert.throws(() => checkDay({ date: day.date, title: day.title, rows: [['1', 'only two']] }), /six cells/);
  let sent = null;
  const s = createSheetSync({ url: 'https://script.example/exec', secret: 'k1', fetchImpl: async (u, o) => { sent = { u, o }; return { status: 200, text: async () => '{"ok":true,"row":20800,"replaced":false}' }; } });
  const r = await s.send({ email: 'coord@x' }, Object.assign({ secret: 'from-page' }, day));
  assert.deepEqual(r, { ok: true, row: 20800, replaced: false, rows: 1 });
  const b = JSON.parse(sent.o.body);
  assert.equal(sent.u, 'https://script.example/exec'); assert.equal(b.secret, 'k1'); assert.equal(b.by, 'coord@x'); assert.equal(b.title, day.title);
});
test('server: not connected, an HTML answer and a refusal give clear errors', async () => {
  await assert.rejects(createSheetSync({}).send({}, day), e => e.status === 503 && /not connected/.test(e.message));
  const html = createSheetSync({ url: 'u', secret: 'k', fetchImpl: async () => ({ status: 200, text: async () => '<html>Sign in</html>' }) });
  await assert.rejects(html.send({}, day), /Anyone/);
  const no = createSheetSync({ url: 'u', secret: 'k', fetchImpl: async () => ({ status: 200, text: async () => '{"ok":false,"error":"Wrong key"}' }) });
  await assert.rejects(no.send({}, day), /Wrong key/);
});
test('page: the button posts to /app/api/sheet; the server allows Coordinator users only', () => {
  const page = fs.readFileSync(path.join(__dirname, '..', 'portals', 'coordinator', 'index.html'), 'utf8');
  const srv = fs.readFileSync(path.join(__dirname, '..', 'server', 'index.js'), 'utf8');
  assert.match(page, /id="p_sheet"/); assert.match(page, /fetch\("\/app\/api\/sheet"/);
  assert.match(srv, /sub === "sheet" && req\.method === "POST"\) \{\s*if \(!auth\.canOpen\(me, "coordinator"\)\)/);
});

test('Apps Script: a new day goes two empty rows after the last one; the same day is replaced where it is', () => {
  const R = (a, b, d) => [a || '', b || '', '', d || '', '', ''];
  const cells = [R(), R('', '', ''), R('', '12/7/2026 Monday'), R('1', 'x'), R('2', 'y', 'list'), R('', '', 'only D'), R(), R(), R('', '12/8/2026 Tuesday'), R('1', 'z'), R(), R(), R('12/0920206', '', 'old')];
  assert.deepEqual(planBlock(cells, '12/10/2026 Thursday', 2), { start: 16, oldEnd: 0 });           // after the last used row (13)
  assert.deepEqual(planBlock(cells, '12/7/2026 Monday', 2), { start: 3, oldEnd: 6 });                // rows 3-6: the D-only row counts, the empty rows stay
  assert.deepEqual(planBlock(cells, '12/8/2026 Tuesday', 2), { start: 9, oldEnd: 10 });              // stops before the "12/0920206" block
  assert.deepEqual(planBlock([], '12/7/2026 Monday', 2), { start: 1, oldEnd: 0 });
});
