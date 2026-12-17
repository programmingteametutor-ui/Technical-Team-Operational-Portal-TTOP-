// Doc sync (back 2026-12-12): Round 2+ and technical 1st rounds longer than 60 minutes only, and never a duplicate. Run: npm test
'use strict';
const test = require('node:test'), assert = require('node:assert');
process.env.SUPABASE_URL = 'http://sb.test'; process.env.SUPABASE_SERVICE_ROLE_KEY = 'service-key';
const { runSync } = require('../api/sync-doc');

const ist = ms => new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(ms));
const day = ist(Date.now() + 2 * 86400e3), coDay = ist(Date.now() + 3 * 86400e3);
const head = d => { const [y, m, n] = d.split('-').map(Number); return new Date(Date.UTC(y, m - 1, n)).toLocaleDateString('en-US', { timeZone: 'UTC', month: 'long', day: 'numeric', year: 'numeric' }) };
const doc = [head(day),
  'Ravi Kumar (UK)(Java Developer) – Interview – Initrode – 4:00 PM IST – Duration: 60 Mins (2nd Round)-gopi',        // R2 Scheduled on another day -> updated
  'Ravi Kumar (UK)(Java Developer) – Interview – Initrode – 5:00 PM IST – Duration: 90 Mins (1st Round) technical-gopi', // R1 Completed -> left alone
  'Sita Rao (UK)(Data Engineer) – Interview – Task Us – 6:00 PM IST – Duration: 60 Mins (3rd Round)-gopi',            // same time already under "TaskUs" -> already
  'Sita Rao (UK)(Data Engineer) – Interview – Globex – 7:00 PM IST – Duration: 60 Mins (2nd Round)-gopi',             // new -> added
  'Arjun Das (UK)(QA) – Interview – Globex – 8:00 PM IST – Duration: 60 Mins (2nd Round)-gopi',                       // not in the portal -> reported, never created
  'Meena Iyer (UK)(SRE) – Interview – Globex – 9:00 PM IST – Duration: 30 Mins (1st Round)-gopi',                     // plain 1st round -> left out
  'Uma Pillai (UK)(SRE) – Interview – Globex – 9:30 PM IST – Duration: 60 Mins (Final Round)-gopi',                   // Date Pending Final -> gets the date
  head(coDay),
  'Sita Rao (UK)(Data Engineer) – Interview – Globex – 7:00 PM IST – Duration: 60 Mins (Final Round)-gopi'            // the Coordinator's day -> not touched
].join('\n');

const db = {
  team_members: [{ id: 1, name: 'Gopi Krishna' }],
  clients: [{ id: 10, name: 'Initrode' }, { id: 11, name: 'Globex' }, { id: 12, name: 'TaskUs' }],
  candidates: [{ id: 100, name: 'Ravi Kumar', technical_poc_id: 1 }, { id: 101, name: 'Sita Rao', technical_poc_id: 1 }, { id: 102, name: 'Uma Pillai', technical_poc_id: 1 }],
  interviews: [
    { id: 500, candidate_id: 100, client_id: 10, role: 'Java Developer', round: 'Round 2', interview_date: ist(Date.now() + 5 * 86400e3), interview_time: '11:00', interview_status: 'Scheduled' },
    { id: 501, candidate_id: 100, client_id: 10, role: 'Java Developer', round: 'Round 1', interview_date: '2026-12-01', interview_time: '10:00', interview_status: 'Completed' },
    { id: 502, candidate_id: 101, client_id: 12, role: 'Data Engineer', round: 'Round 3', interview_date: day, interview_time: '18:00', interview_status: 'Scheduled' },
    { id: 503, candidate_id: 102, client_id: 11, role: 'SRE', round: 'Final', interview_date: null, interview_time: null, interview_status: 'Date Pending' }],
  co_list_days: [{ day: coDay }]
};
const posts = {}, patches = [];
global.fetch = async (url, o = {}) => {
  const res = (status, body) => ({ ok: status < 300, status, text: async () => typeof body === 'string' ? body : JSON.stringify(body) });
  if (url.startsWith('https://docs.google.com/')) return res(200, doc);
  const p = url.replace('http://sb.test/rest/v1/', ''), table = p.split('?')[0], m = o.method || 'GET';
  if (m === 'GET') return res(200, /offset=([1-9])/.test(p) ? [] : (db[table] || []));
  if (m === 'PATCH') { patches.push([p, JSON.parse(o.body)]); return res(204, ''); }
  (posts[table] = posts[table] || []).push(...[].concat(JSON.parse(o.body)));
  if (table === 'interviews') return res(201, [].concat(JSON.parse(o.body)).map((_, i) => ({ id: 900 + i })));
  return res(201, null);
};

test('only matched candidates, open calls updated, nothing added twice, the Coordinator day left alone', async () => {
  const { S } = await runSync(false);
  assert.equal(posts.candidates, undefined);                                        // never creates a candidate
  assert.equal(S.noCand, 1);                                                        // Arjun Das: reported
  assert.ok(S.errors.some(e => /Arjun Das · Globex: candidate not in the portal yet/.test(e)));
  assert.deepEqual((posts.interviews || []).map(x => [x.candidate_id, x.client_id, x.round, x.interview_time]), [[101, 11, 'Round 2', '19:00']]);
  assert.deepEqual(patches.map(x => x[0]), ['interviews?id=eq.500', 'interviews?id=eq.503']);   // R2 moved to the doc's day, Final gets its date
  assert.deepEqual(patches[0][1], { interview_date: day, interview_time: '16:00', interview_status: 'Scheduled' });
  assert.equal(S.updated, 2);
  assert.equal(S.already, 2);                                                       // Completed R1, and the TaskUs call at 6 PM
  assert.equal(S.r1, 1);                                                            // plain 1st round left out
  assert.equal(S.coordinator, 1);                                                   // the Coordinator's day
  assert.equal(posts.clients, undefined);                                           // "Task Us" is TaskUs: no new client
});
