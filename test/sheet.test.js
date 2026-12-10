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

/* ---------- column F follows the portal ---------- */
const G = new Function(GS + '\nreturn { dayBlocks_, matchCall_, nameScore_, samePerson_, wantF_ };')();

test('server: the sheet asks for the calls of its days with the key; a wrong key is refused', async () => {
  const asked = [];
  const rest = async (m, p) => {
    asked.push(p);
    if (p.startsWith('interviews?')) return [
      { candidate_id: 1, interview_date: '2026-12-10', interview_time: '19:45:00', interview_status: 'Scheduled', tool_drive: 'Dhruva Kumar', co_flags: [] },
      { candidate_id: 2, interview_date: '2026-12-10', interview_time: '00:30:00', interview_status: 'Scheduled', tool_drive: null, co_flags: ['support_needed'] }];
    return [{ id: 1, name: 'Tara Singh' }, { id: 2, name: 'Omar Khan' }];
  };
  const s = createSheetSync({ secret: 'k1', rest });
  await assert.rejects(s.calls({ secret: 'nope', days: ['2026-12-10'] }), e => e.status === 401);
  await assert.rejects(createSheetSync({ rest }).calls({ secret: '', days: [] }), e => e.status === 503);
  const r = await s.calls({ secret: 'k1', days: ['2026-12-10', 'bad', '2026-12-10'] });
  assert.match(asked[0], /interview_date=in\.\(2026-12-10\)/);
  assert.deepEqual(r.calls, [
    { date: '2026-12-10', name: 'Tara Singh', time: '19:45', td: 'Dhruva Kumar', status: 'Scheduled', support: false },
    { date: '2026-12-10', name: 'Omar Khan', time: '00:30', td: '', status: 'Scheduled', support: true }]);
  const srv = fs.readFileSync(path.join(__dirname, '..', 'server', 'index.js'), 'utf8');
  assert.ok(srv.indexOf('sub === "sheet-calls"') < srv.indexOf('const me = await auth.current(req)'), 'the sheet route needs no sign-in (it uses the key)');
});

test('Apps Script: day blocks, a Tool Drive line matched to its call, and what F should show', () => {
  const R = (a, b, d, f) => [a || '', b || '', '', d || '', '', f || ''];
  const cells = [R('', '12/9/2026 Wednesday'), R('1', 'x', 'Zed Quinn - 8:00 (Bala)', 'Bala'), R(), R('', '12/10/2026 Thursday'), R('1', 'y', 'Tara Singh (UK) - 7:45 (Dhruva)', 'Dhruva'), R('2', 'z'), R(), R('12/0920206', '', 'old')];
  assert.deepEqual(G.dayBlocks_(cells), [{ date: '2026-12-09', from: 1, to: 2 }, { date: '2026-12-10', from: 4, to: 6 }]);
  const calls = [
    { name: 'Tara Singh', time: '19:45', td: 'Dhruva Kumar', status: 'Scheduled' },
    { name: 'Tarun Rao', time: '19:45', td: 'Bala', status: 'Scheduled' },
    { name: 'Omar Khan', time: '00:30', td: '', status: 'Scheduled', support: true }];
  assert.equal(G.matchCall_('Tara Singh (UK) - 7:45 (Dhruva)', calls).name, 'Tara Singh');           // 7:45 is 19:45; the closer name wins
  assert.equal(G.matchCall_('Omar K - 12:30 (*Candidate 1st Interview*)', calls).name, 'Omar Khan');  // 12:30 is 00:30
  assert.equal(G.matchCall_('Somebody Else - 7:45', calls), null);                                    // same time, another person
  assert.equal(G.matchCall_('Tara Singh - 8:15', calls), null);                                       // another time
  assert.ok(G.samePerson_('Karthik N', 'Karthik Nimmala')); assert.ok(G.samePerson_('Pradeep Anna', 'Pradeep'));
  assert.ok(!G.samePerson_('Karthik N', 'Karthik Reddy')); assert.ok(!G.samePerson_('Dhruva', 'Bharat'));
  assert.equal(G.wantF_({ td: 'Dhruva Kumar', status: 'Scheduled' }, 'Dhruva'), null);                // same person: F stays
  assert.equal(G.wantF_({ td: 'Bharat', status: 'Scheduled' }, 'Dhruva'), 'Bharat');                  // reassigned
  assert.equal(G.wantF_({ td: 'Bharat', status: 'Cancelled' }, 'Bharat'), 'Cancelled');
  assert.equal(G.wantF_({ td: '', support: true, status: 'Scheduled' }, ''), 'Support needed');
  assert.equal(G.wantF_({ td: 'Bharat', status: 'Rescheduled' }, 'Dhruva'), null);
  assert.equal(G.wantF_({ td: '', status: 'Scheduled' }, 'Dhruva'), null);                            // nobody in the portal: F stays
});
