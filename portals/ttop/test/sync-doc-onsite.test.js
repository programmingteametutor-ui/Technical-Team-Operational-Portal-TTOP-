// Doc sync (2026-12-14): onsite calls are the highlighted lines of the doc (read as HTML). They come in also on a day the
// Coordinator saved, also as a 1st round, and with no time they keep their date. Run: npm test
'use strict';
const test = require('node:test'), assert = require('node:assert');
process.env.SUPABASE_URL = 'http://sb.test'; process.env.SUPABASE_SERVICE_ROLE_KEY = 'service-key';
const { runSync, docHtml, isBlueHl, parseDoc } = require('../api/sync-doc');

const ist = ms => new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(ms));
const day = ist(Date.now() + 2 * 86400e3);
const head = d => { const [y, m, n] = d.split('-').map(Number); return new Date(Date.UTC(y, m - 1, n)).toLocaleDateString('en-US', { timeZone: 'UTC', month: 'long', day: 'numeric', year: 'numeric' }) };
// what Google's HTML export looks like: styles in classes, the highlight on a span class
const P = (txt, hl) => `<p class="c2"><span class="c0${hl ? ' c7' : ''}">${txt}</span></p>`;
const html = `<html><head><style type="text/css">.c0{font-weight:700}.c7{background-color:#00ffff}.c2{margin:0}</style></head><body class="c9">` + [
  P(head(day) + ' (Monday)'),
  P('Tara Testa - (UK)- Interview &ndash;Initech -( Test Engineer)(3rd round)On Site Interview', true),                      // no time
  P('Omar Sample(UK)- interview - Globex&nbsp; - Commercial Analyst&nbsp; - 10:30 pm ist (60 mins)(2nd round)', true),     // highlighted only
  P('Lee Mock(UK) &ndash; Interview &ndash; Initech - Coordinator &ndash; 10:30PM IST (60 mins)(1st Round)(Need to Elaborate)', true),   // 1st round, not technical
  P('Nia Demo(UK) - Interview - Globex - Analyst - 4:30 PM IST(45 Mins)(2nd round)', false),                               // a normal line
  P('Sam Demo(UK) - Interview - Initech - Developer - 7:00 PM IST(60 Mins)(2nd round)', true),                             // already in TTOP: gets the onsite mark
].join('') + '</body></html>';

const db = {
  team_members: [{ id: 1, name: 'Pia Poc' }],
  clients: [{ id: 10, name: 'Initech' }, { id: 11, name: 'Globex' }],
  candidates: [{ id: 100, name: 'Tara Testa', technical_poc_id: 1 }, { id: 101, name: 'Omar Sample', technical_poc_id: 1 }, { id: 102, name: 'Lee Mock', technical_poc_id: 1 },
    { id: 103, name: 'Nia Demo', technical_poc_id: 1 }, { id: 104, name: 'Sam Demo', technical_poc_id: 1 }],
  interviews: [{ id: 600, candidate_id: 104, client_id: 10, role: 'Developer', round: 'Round 2', interview_date: day, interview_time: '19:00', interview_status: 'Scheduled', onsite: false }],
  co_list_days: [{ day }]                                                    // the Coordinator saved this day
};
const posts = {}, patches = [], asked = [];
global.fetch = async (url, o = {}) => {
  const res = (status, body) => ({ ok: status < 300, status, text: async () => typeof body === 'string' ? body : JSON.stringify(body) });
  if (url.startsWith('https://docs.google.com/')) { asked.push(url); return res(200, /format=html/.test(url) ? html : 'plain text should not be needed') }
  const p = url.replace('http://sb.test/rest/v1/', ''), table = p.split('?')[0], m = o.method || 'GET';
  if (m === 'GET') return res(200, /offset=([1-9])/.test(p) ? [] : (db[table] || []));
  if (m === 'PATCH') { patches.push([p, JSON.parse(o.body)]); return res(204, ''); }
  (posts[table] = posts[table] || []).push(...[].concat(JSON.parse(o.body)));
  if (table === 'interviews') return res(201, [].concat(JSON.parse(o.body)).map((_, i) => ({ id: 900 + i })));
  return res(201, null);
};

test('highlight colours: cyan / light blue count, white / yellow / grey do not', () => {
  ['#00ffff', '#0ff', 'rgb(0, 255, 255)', '#9fc5e8', '#4a86e8', 'cyan'].forEach(c => assert.ok(isBlueHl(c), c));
  ['#ffffff', '#ffff00', '#cccccc', '#ff0000', 'transparent', ''].forEach(c => assert.ok(!isBlueHl(c), c));
  const d = docHtml(html);
  assert.deepEqual([...d.hl].sort(), [1, 2, 3, 5]);
  assert.match(d.text.split('\n')[2], /^Omar Sample\(UK\)- interview - Globex  - Commercial Analyst/);
});

test('parseDoc: highlighted or "on site" lines are onsite calls and always kept', () => {
  const d = docHtml(html), rows = parseDoc(d.text, [], [], day, d.hl);
  const by = n => rows.find(r => r.cand == n);
  assert.equal(by('Omar Sample').onsite, true); assert.equal(by('Omar Sample').type, 'Onsite');
  assert.equal(by('Lee Mock').keep, true);                                   // a 1st round, kept because it is onsite
  assert.equal(by('Nia Demo').onsite, false);
  assert.equal(parseDoc('Ann Demo (UK) - Interview - Globex - 5:00 PM IST (60 mins)(2nd round)(onsite)', [], [], day).filter(r => r.onsite).length, 1);   // the words alone
});

test('sync: onsite calls come in on a Coordinator day; no time keeps the date; an existing call gets the onsite mark', async () => {
  const { S } = await runSync(false);
  assert.ok(asked[0].includes('format=html')); assert.ok(!asked.some(u => u.includes('format=txt')));
  const add = (posts.interviews || []).map(x => [x.candidate_id, x.round, x.interview_date, x.interview_time, x.interview_status, x.onsite]).sort((a, b) => a[0] - b[0]);
  assert.deepEqual(add, [
    [100, 'Round 3', day, null, 'Date Pending', true],                       // no time: Date Pending that keeps its date
    [101, 'Round 2', day, '22:30', 'Scheduled', true],
    [102, 'Round 1', day, '22:30', 'Scheduled', true]]);
  assert.equal(S.coordinator, 1);                                            // the normal line is still left to the Coordinator
  assert.deepEqual(patches, [['interviews?id=eq.600', { onsite: true }]]);
  assert.equal(S.onsite, 4);
});
