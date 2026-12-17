// More phone alerts (api/_lib/notify.js): Technical POCs, the coordinator and the Call Pilots coordinator. Run: npm test
'use strict';
const test = require('node:test'), assert = require('node:assert');
const N = require('../api/_lib/notify');

const H = 3600e3, NOW = Date.parse('2026-12-14T10:10:00+05:30');      // Monday 10:10 AM IST
const ago = h => new Date(NOW - h * H).toISOString();
const team = [{ id: 1, name: 'Pia Poc', email: 'pia@x.test' }, { id: 2, name: 'Raj Poc', email: 'raj@x.test' }];
const subs = [{ user_id: 'u-pia', email: 'pia@x.test' }, { user_id: 'u-co', email: 'coord@x.test' }, { user_id: 'u-cp', email: 'cpcoord@x.test' }];
const roles = [{ role: 'coordinator', email: 'COORD@x.test' }, { role: 'callpilots', email: 'cpcoord@x.test' }];
const cands = [
  { id: 10, name: 'Asha Demo', technical_poc_id: 1, recruiter_poc_id: 5, created_at: ago(200), poc_assigned_at: ago(1) },   // just assigned to Pia
  { id: 11, name: 'Bala Demo', technical_poc_id: null, recruiter_poc_id: null, created_at: ago(2) },                         // no POCs
  { id: 12, name: 'Cara Demo', technical_poc_id: 2, recruiter_poc_id: 5, created_at: ago(300), poc_assigned_at: ago(200) },
];
let n = 0;
const iv = o => ({ id: ++n, candidate_id: 10, client_id: 7, client: 'Initech', interview_date: '2026-12-15', interview_time: '18:00:00', round: 'Round 2',
  is_technical: false, interview_type: 'Technical', duration_minutes: 60, interview_status: 'Scheduled', tool_drive: '', call_team: null, assessment_id: null,
  source: 'Direct', backfilled: false, created_at: ago(100), ...o });
const plan = (interviews, o = {}) => N.plan({ now: o.now || NOW, interviews, cands, team, roles, subs, sends: o.sends || [], acks: o.acks || [] });
const of = (L, kind, user) => L.find(x => x.kind == kind && (!user || x.user == user));

test('Technical POC: new candidate, new interview (connect for prep), assessment with ✓ Done every 12 h', () => {
  const a = iv({ created_at: ago(1) }), asm = iv({ interview_type: 'Assessment', created_at: ago(50) }), old = iv({});
  const L = plan([a, asm, old]);
  assert.deepEqual(of(L, 'n-pocnew').items.map(i => i.line), ['Asha Demo']);
  assert.equal(of(L, 'n-pocnew').user, 'u-pia');
  assert.deepEqual(of(L, 'n-pocint').items.map(i => i.ref), [String(a.id)]);                  // only the new call
  assert.equal(of(L, 'n-pocint').payload.url, '/ttop/#prep');
  assert.match(of(L, 'n-pocint').payload.title, /connect for preparation/);
  const s = of(L, 'n-asm'); assert.deepEqual(s.items.map(i => i.ref), [String(asm.id)]);
  assert.match(s.payload.body, /Tap ✓ Done/); assert.equal(s.payload.tag, 'n-asm-' + asm.id);
  // sent 5 h ago: not again; 13 h ago: again; Done: never again
  const sent = h => [{ kind: 'n-asm', ref: String(asm.id), user_id: 'u-pia', n: 1, last_at: ago(h) }];
  assert.ok(!of(plan([asm], { sends: sent(5) }), 'n-asm'));
  assert.equal(of(plan([asm], { sends: sent(13) }), 'n-asm').items[0].n, 2);
  assert.ok(!of(plan([asm], { sends: sent(13), acks: [{ kind: 'n-asm', ref: String(asm.id), user_id: 'u-pia', action: 'ack' }] }), 'n-asm'));
  // Raj has no device with alerts: nothing for him
  assert.ok(!plan([iv({ candidate_id: 12, created_at: ago(1) })]).some(x => x.user == 'u-raj'));
});

test('coordinator: Technical POC needed (Round 2+ or technical 1st round), counts at 10 AM, assessments, same client and round', () => {
  const r2 = iv({ candidate_id: 11, created_at: ago(1) }), r1short = iv({ candidate_id: 11, round: 'Round 1', interview_type: 'Recruiter', duration_minutes: 30, created_at: ago(1) });
  let L = plan([r2]);
  assert.deepEqual(of(L, 'n-copoc', 'u-co').items.map(i => i.ref), ['11']);
  assert.equal(of(L, 'n-copoc').payload.url, '/coordinator/#candidates');
  assert.ok(!of(plan([r1short]), 'n-copoc'));                                                 // 30-min 1st round: no
  assert.ok(of(plan([iv({ candidate_id: 11, round: 'Round 1', is_technical: true, duration_minutes: 90 })]), 'n-copoc'));
  assert.ok(of(plan([iv({ candidate_id: 11, round: 'Round 1', is_technical: true, duration_minutes: 60 })]), 'n-copoc'));    // says technical, 60 min: yes
  assert.ok(!of(plan([iv({ candidate_id: 11, round: 'Round 1', interview_type: 'Recruiter', duration_minutes: 60 })]), 'n-copoc'));   // plain 60-min 1st round: no
  // 10:10 AM: today's adds (2 technical + 1 first round, a backfilled one not counted)
  const today = [iv({ created_at: ago(1) }), iv({ round: 'Final', created_at: ago(2) }), iv({ round: 'Round 1', created_at: ago(3) }), iv({ backfilled: true, created_at: ago(1) })];
  L = plan(today);
  assert.equal(of(L, 'n-coday').items[0].line, '2 technical · 1 1st round (3 in all)');
  assert.equal(of(L, 'n-coday').items[0].ref, '2026-12-14|10');
  assert.ok(!of(plan(today, { now: NOW + 2 * H }), 'n-coday'));                                // 12:10: no slot
  assert.ok(of(plan(today, { now: NOW + 4 * H }), 'n-coday'));                                 // 2:10 PM
  // a new assessment call, and a new call with the same client and round as another candidate's
  const asm = iv({ interview_type: 'Assessment', created_at: ago(1) }), other = iv({ candidate_id: 12 }), dup = iv({ created_at: ago(1) });
  L = plan([asm, other, dup]);
  assert.ok(of(L, 'n-coasm').items.some(i => i.ref == String(asm.id)));
  assert.match(of(L, 'n-cosim').items.find(i => i.ref == String(dup.id)).line, /also Cara Demo/);
  assert.ok(!plan([iv({ created_at: ago(1), client_id: 8 }), other]).some(x => x.kind == 'n-cosim'));   // another client: no
});

test('Call Pilots coordinator: Recruiter POC, today\'s calls to assign at 10 AM / 2 PM / 6 PM, Support needed once', () => {
  let L = plan([]);
  assert.deepEqual(of(L, 'n-cprec', 'u-cp').items.map(i => i.line), ['Bala Demo']);
  const day = '2026-12-14';
  const a = iv({ interview_date: day, interview_time: '19:00:00', call_team: 'HYD' }), b = iv({ interview_date: day, interview_time: '20:00:00', tool_drive: 'Pradeep Anna Team' }),
    c = iv({ interview_date: day, interview_time: '21:00:00', tool_drive: 'Hari' }), s = iv({ interview_date: day, interview_time: '22:00:00', tool_drive: 'HYD Team · Support needed' });
  L = plan([a, b, c, s]);
  assert.equal(of(L, 'n-cpasg').items[0].line, '2 calls today still need a Tool Drive: HYD 1 · Pradeep Anna 1');
  assert.equal(of(L, 'n-cpasg').payload.url, '/callpilots/#assign');
  assert.deepEqual(of(L, 'n-cpsup').items.map(i => i.ref), [String(s.id)]);
  assert.ok(!of(plan([s], { sends: [{ kind: 'n-cpsup', ref: String(s.id), user_id: 'u-cp', n: 1, last_at: ago(30) }] }), 'n-cpsup'));
  assert.ok(!of(plan([a], { now: NOW + 2 * H }), 'n-cpasg'));                                  // 12:10: no slot
});

test('payload: one notification per person and kind, at most 4 lines', () => {
  const p = N.payload({ kind: 'n-copoc', items: [1, 2, 3, 4, 5, 6].map(k => ({ line: 'Cand ' + k })) });
  assert.equal(p.title, '🧑‍💻 6 candidates need a Technical POC');
  assert.equal(p.body, 'Cand 1\nCand 2\nCand 3\nCand 4\n+2 more');
  assert.equal(N.payload({ kind: 'n-coday', items: [{ line: 'x' }] }).requireInteraction, false);
});

test('run: reads the data, records each item, sends one alert per person and kind, ✓ Done token on assessments', async () => {
  process.env.CRON_SECRET = 'cron-secret-xyz';
  const P = require('../api/_lib/push');
  const asm = iv({ interview_type: 'Assessment', created_at: ago(50) }), fresh = iv({ created_at: ago(1) });
  const posts = [], sent = [], urls = [];
  const D = { now: () => NOW,
    sbAll: async (t, sel, q) => { urls.push(t + '?' + q); return t == 'interviews' ? (/created_at=gte/.test(q) ? [fresh] : [asm, fresh]) : team },
    sb: async (u, o) => { if (o && o.method == 'POST') { posts.push(o.body); return null } urls.push(u);
      if (/^alert_roles/.test(u)) return roles; if (/^push_subscriptions/.test(u)) return subs.map((s, k) => ({ id: k + 1, endpoint: 'e' + k, p256dh: 'p', auth: 'a', ...s }));
      if (/^candidates/.test(u)) return cands; return [] },
    send: async (sub, body) => { sent.push([sub.endpoint, JSON.parse(body)]) } };
  const r = await N.run(D, P);
  assert.ok(r.notify >= 3, JSON.stringify(r));
  assert.ok(urls.some(u => /interview_status=in\.\(Scheduled,%22Date%20Pending%22\)/.test(u)));
  const a = sent.find(x => x[1].tag == 'n-asm-' + asm.id)[1];
  assert.deepEqual(a.actions, [{ action: 'ack', title: '✓ Done' }]);
  const tok = P.verify('cron-secret-xyz', a.tok, NOW); assert.equal(tok.k, 'n-asm'); assert.equal(tok.r, String(asm.id)); assert.equal(tok.u, 'u-pia');
  assert.ok(posts.flat().some(x => x.kind == 'n-pocint' && x.ref == String(fresh.id) && x.user_id == 'u-pia' && x.n == 1));
  assert.ok(sent.every(x => x[0] == 'e0' || x[0] == 'e1' || x[0] == 'e2'));
});
