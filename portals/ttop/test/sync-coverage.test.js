// Coverage Desk -> TTOP sync: updates interview details and Tool Drives, adds new calls, keeps TTOP edits.
// Run: npm test
'use strict';
const test = require('node:test'), assert = require('node:assert');
process.env.SUPABASE_URL = 'http://sb.test'; process.env.SUPABASE_SERVICE_ROLE_KEY = 'service-key';
const { runCoverageSync, parts } = require('../api/sync-coverage');
const { cdRound, cdTime, cdDur, cdStatus } = parts;

const day = n => new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(Date.now() + n * 864e5));
const D = day(3);

function fakeDb(db) {
  const calls = [];
  global.fetch = async (url, o = {}) => {
    const res = (status, body) => ({ ok: status < 300, status, text: async () => typeof body === 'string' ? body : JSON.stringify(body) });
    const p = url.replace('http://sb.test/rest/v1/', ''), table = p.split('?')[0], m = o.method || 'GET';
    if (m == 'GET') return res(200, /offset=([1-9])/.test(p) ? [] : (db[table] || []));
    const body = o.body ? JSON.parse(o.body) : null; calls.push({ m, p, table, body });
    if (m == 'PATCH') { const id = +/id=eq\.(\d+)/.exec(p)[1]; Object.assign(db.interviews.find(x => x.id == id), body); return res(204, '') }
    if (table == 'interviews') { const id = 900 + calls.length; db.interviews.push({ id, ...body }); return res(201, [{ id }]) }
    if (table == 'candidates') { const c = { id: 100 + db.candidates.length + 1, ...body }; db.candidates.push(c); return res(201, [c]) }
    if (table == 'clients') { const c = { id: 50 + db.clients.length, ...body }; db.clients.push(c); return res(201, [c]) }
    if (table == 'coverage_sync_links') { for (const l of [].concat(body)) { const i = db.coverage_sync_links.findIndex(x => x.call_id == l.call_id); if (i >= 0) db.coverage_sync_links[i] = { ...db.coverage_sync_links[i], ...l }; else db.coverage_sync_links.push({ id: db.coverage_sync_links.length + 1, ...l }) } return res(201, '') }
    return res(201, '');
  };
  return calls;
}

test('Coverage Desk values become TTOP values', () => {
  assert.equal(cdRound('1st'), 'Round 1'); assert.equal(cdRound('2nd Round'), 'Round 2'); assert.equal(cdRound(''), 'Round 1');
  assert.equal(cdRound('Final round'), 'Final'); assert.equal(cdRound('Assessment'), null);
  assert.equal(cdTime('2:00 PM'), '14:00'); assert.equal(cdTime('12:30 am'), '00:30'); assert.equal(cdTime('9 pm IST'), '21:00'); assert.equal(cdTime('19:45'), '19:45'); assert.equal(cdTime('TBD'), '');
  assert.equal(cdDur('30 mins'), 30); assert.equal(cdDur('1 hr'), 60); assert.equal(cdDur('1.5 hrs'), 90); assert.equal(cdDur('1 hr 30 mins'), 90); assert.equal(cdDur(''), 60);
  assert.equal(cdStatus('Cancelled'), 'Cancelled'); assert.equal(cdStatus('rescheduled'), 'Rescheduled'); assert.equal(cdStatus(''), '');
});

test('updates details and Tool Drive, adds a new call, cancels, and keeps a later TTOP edit', async () => {
  const db = {
    team_members: [{ id: 1, name: 'Gopi Krishna' }, { id: 2, name: 'Kishore Rao' }],
    clients: [{ id: 10, name: 'Acme Corp' }],
    candidates: [{ id: 100, name: 'Cand Alpha', technical_poc_id: 2 }, { id: 101, name: 'Cand Beta', technical_poc_id: 2 }],
    interviews: [
      { id: 500, candidate_id: 100, client_id: 10, role: 'Java Developer', round: 'Round 1', interview_date: D, interview_time: '14:00:00', duration_minutes: 60, interview_status: 'Scheduled', tool_drive: null },
      { id: 501, candidate_id: 101, client_id: 10, role: 'Java Developer', round: 'Round 2', interview_date: D, interview_time: '16:00:00', duration_minutes: 60, interview_status: 'Scheduled', tool_drive: 'Kishore Rao' }
    ],
    coverage_sync_links: []
  };
  let cd = [
    { id: 'c1', d: D, time: '3:00 PM', candidate: 'cand alpha', company: 'Acme', round: '1st', duration: '45 mins', driving_person: 'gopi', status: '' },
    { id: 'c2', d: D, time: '5:00 PM', candidate: 'Cand Gamma', company: 'Acme Corp', round: '2nd Round', duration: '1 hr', driving_person: 'Kishore', technical_poc: 'Gopi', status: '' },
    { id: 'c3', d: D, time: '4:00 PM', candidate: 'Cand Beta', company: 'Acme Corp', round: '2nd', duration: '1 hr', driving_person: 'Kishore Rao', status: 'Cancelled' },
    { id: 'c4', d: D, time: '6:00 PM', candidate: 'Cand Beta', company: 'Acme Corp', round: 'Assessment', duration: '', status: '' },
    { id: 'c5', d: D, time: '7:00 PM', candidate: 'Cand Delta', company: 'Acme Corp', round: '1st', duration: '', status: 'Cancelled' }
  ];
  const readCalls = async () => cd;

  // preview changes nothing
  let calls = fakeDb(db);
  let { S } = await runCoverageSync({ dry: true, readCalls });
  assert.equal(calls.length, 0);
  assert.deepEqual([S.updated, S.added, S.skipped, S.notAdded], [2, 1, 1, 1]);

  calls = fakeDb(db);
  ({ S } = await runCoverageSync({ readCalls }));
  const a = db.interviews.find(x => x.id == 500), b = db.interviews.find(x => x.id == 501);
  assert.deepEqual([a.interview_time, a.duration_minutes, a.tool_drive, a.interview_status], ['15:00', 45, 'Gopi Krishna', 'Scheduled']);
  assert.equal(b.interview_status, 'Cancelled'); assert.equal(b.tool_drive, 'Kishore Rao');
  const n = db.interviews.find(x => x.round == 'Round 2' && x.candidate_id != 101);
  assert.ok(n, 'new call added');
  assert.deepEqual([n.interview_time, n.tool_drive, n.interview_status, n.import_check.src, n.import_check.newCandidate], ['17:00', 'Kishore Rao', 'Scheduled', 'Coverage Desk', true]);
  assert.equal(db.candidates.find(c => c.name == 'Cand Gamma').technical_poc_id, 1);   // Technical POC from Coverage Desk
  assert.ok(!db.candidates.some(c => c.name == 'Cand Delta'));                          // a cancelled call is not added
  assert.equal(db.coverage_sync_links.length, 3);

  // TTOP edits the Tool Drive afterwards; Coverage Desk did not change it -> the TTOP edit stays
  a.tool_drive = 'Kishore Rao';
  ({ S } = await runCoverageSync({ readCalls }));
  assert.equal(a.tool_drive, 'Kishore Rao'); assert.equal(S.added, 0); assert.equal(S.updated, 0);

  // Coverage Desk changes the Tool Drive and the time, and removes the cancel tag -> sent again
  cd = cd.map(c => c.id == 'c1' ? { ...c, driving_person: 'Gopi Krishna', time: '3:30 PM' } : c.id == 'c3' ? { ...c, status: '' } : c);
  a.tool_drive = 'Kishore Rao';
  ({ S } = await runCoverageSync({ readCalls }));
  assert.equal(a.interview_time, '15:30');
  assert.equal(a.tool_drive, 'Kishore Rao');   // still "Gopi Krishna" in Coverage Desk as last synced: TTOP edit kept
  assert.equal(b.interview_status, 'Scheduled');
});

test('a call on the same day as a TTOP interview with another round updates it, never a second interview', async () => {
  const db = {
    team_members: [{ id: 1, name: 'Gopi Krishna' }], clients: [{ id: 10, name: 'Acme Corp' }],
    candidates: [{ id: 100, name: 'Cand Alpha', technical_poc_id: 1 }],
    interviews: [{ id: 600, candidate_id: 100, client_id: 10, role: '', round: 'Round 1', interview_date: D, interview_time: '14:00:00', duration_minutes: 60, interview_status: 'Scheduled', tool_drive: null }],
    coverage_sync_links: []
  };
  fakeDb(db);
  const { S } = await runCoverageSync({ readCalls: async () => [{ id: 'z', d: D, time: '2:00 PM', candidate: 'Cand Alpha', company: 'Acme Corp', round: '2nd', duration: '', driving_person: 'Gopi', status: '' }] });
  assert.deepEqual([S.added, S.updated, S.roundDiffers], [0, 1, 1]);
  assert.equal(db.interviews.length, 1); assert.equal(db.interviews[0].round, 'Round 1'); assert.equal(db.interviews[0].tool_drive, 'Gopi Krishna');
});

test('a client alias (from Merge) maps the short name to the merged client', async () => {
  const db = {
    team_members: [{ id: 1, name: 'Gopi Krishna' }],
    clients: [{ id: 10, name: 'Example Federal Credit Union', aliases: ['EFCU'] }],
    candidates: [{ id: 100, name: 'Cand Alpha', technical_poc_id: 1 }],
    interviews: [{ id: 700, candidate_id: 100, client_id: 10, role: '', round: 'Round 2', interview_date: D, interview_time: '14:00:00', duration_minutes: 60, interview_status: 'Scheduled', tool_drive: null }],
    coverage_sync_links: []
  };
  fakeDb(db);
  const { S } = await runCoverageSync({ readCalls: async () => [{ id: 'y', d: D, time: '2:00 PM', candidate: 'Cand Alpha', company: 'EFCU', round: '2nd', duration: '', driving_person: 'Gopi', status: '' }] });
  assert.deepEqual([S.added, S.updated], [0, 1]);
  assert.equal(db.clients.length, 1);                       // no new "EFCU" client
  assert.equal(db.interviews[0].tool_drive, 'Gopi Krishna');
});

test('merge_clients SQL: preview, duplicate calls cancelled not deleted, aliases kept', () => {
  const sql = require('fs').readFileSync(require('path').join(__dirname, '..', '..', '..', 'supabase', 'migrations', '20261208000001_merge_clients.sql'), 'utf8');
  assert.match(sql, /add column if not exists aliases text\[\]/);
  assert.match(sql, /function public\.merge_clients\(p_from bigint, p_into bigint, p_dry boolean default true\)/);
  assert.match(sql, /is_admin\(\)/);
  assert.match(sql, /interview_status = 'Cancelled'/);
  assert.doesNotMatch(sql, /delete from interviews/);
});

test('a day saved from the Coordinator list is left as it is (no copies added, nothing changed)', async () => {
  const db = {
    team_members: [{ id: 1, name: 'Gopi Krishna' }], clients: [{ id: 10, name: 'Acme Corp' }],
    candidates: [{ id: 100, name: 'Cand Alpha', technical_poc_id: 1 }],
    interviews: [{ id: 500, candidate_id: 100, client_id: 10, role: '', round: 'Round 1', interview_date: D, interview_time: '14:00:00', duration_minutes: 60, interview_status: 'Scheduled', tool_drive: null }],
    coverage_sync_links: [], co_list_days: [{ day: D }]
  };
  const calls = fakeDb(db);
  const { S } = await runCoverageSync({ readCalls: async () => [
    { id: 'k1', d: D, time: '3:00 PM', candidate: 'Cand Alpha', company: 'Acme Corp', round: '1st', driving_person: 'Gopi', status: '' },
    { id: 'k2', d: D, time: '5:00 PM', candidate: 'Cand Omega Fullname', company: 'Acme Corp', round: '1st', driving_person: 'Gopi', status: '' }
  ] });
  assert.equal(S.coordinator, 2); assert.equal(S.added, 0); assert.equal(S.updated, 0);
  assert.equal(calls.filter(c => c.table == 'interviews' || c.table == 'candidates').length, 0);
  assert.equal(db.interviews[0].interview_time, '14:00:00');
});
