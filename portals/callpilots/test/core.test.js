// Unit tests for the pure helpers in portals/callpilots/index.html (between /* core:start */ and /* core:end */),
// plus static checks of the page and of the Call Pilots SQL. Run: npm test
'use strict';
const test = require('node:test'), assert = require('node:assert'), fs = require('fs'), path = require('path');
const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');
const CORE = new Function(html.slice(html.indexOf('/* core:start */'), html.indexOf('/* core:end */')) + '\nreturn CORE;')();
const MIG = path.join(__dirname, '..', '..', '..', 'supabase', 'migrations');
// every Call Pilots migration, in order (later files replace functions of earlier ones)
const SQL = fs.readdirSync(MIG).filter(f => /^2026(1125|1126|1129|12\d\d)\d{6}_/.test(f)).sort().map(f => fs.readFileSync(path.join(MIG, f), 'utf8')).join('\n');

/* ---------- money, months, IST list day ---------- */
test('Indian Rupee format uses lakh grouping', () => {
  assert.equal(CORE.inr(0), '₹0');
  assert.equal(CORE.inr(2000), '₹2,000');
  assert.equal(CORE.inr(123456), '₹1,23,456');
  assert.equal(CORE.inr(10000000), '₹1,00,00,000');
  assert.equal(CORE.inr(-500), '-₹500');
});
test('month labels', () => {
  assert.equal(CORE.monthLabel('2026-11'), 'Nov-2026');
  assert.equal(CORE.monthLong('2026-01'), 'January 2026');
});
test('list day in IST: before 06:00 it is still the previous day', () => {
  assert.equal(CORE.listToday(new Date('2026-11-25T20:00:00Z')), '2026-11-25');   // 01:30 IST on the 26th
  assert.equal(CORE.listToday(new Date('2026-11-26T00:20:00Z')), '2026-11-25');   // 05:50 IST
  assert.equal(CORE.listToday(new Date('2026-11-26T00:40:00Z')), '2026-11-26');   // 06:10 IST
  assert.equal(CORE.listToday(new Date('2026-11-30T19:00:00Z')), '2026-11-30');   // 00:30 IST on 1 Dec: still November
});
test('12-hour time', () => {
  assert.equal(CORE.time12('16:00'), '4:00 PM');
  assert.equal(CORE.time12('00:30'), '12:30 AM');
  assert.equal(CORE.time12(''), 'TBD');
});

/* ---------- Google Doc list ---------- */
const team = ['Gopi Krishna', 'Karthik Rao', 'Karthik Dhaniyala'];
const doc = [
  'November 20, 2026 (Friday)',
  'Ravi Kumar (UK)(Java Developer) – Interview – Initrode – 4:00 PM IST – Duration: 60 Mins (1st Round)-gopi',
  'Sita Rao (UK)(Data Engineer) – Interview – Globex – 5:00 PM IST – Duration: 45 Mins (1st Round) technical-gopi',
  'Arjun Das (UK)(QA Lead) – Interview – Acme – 6:00 PM IST – Duration: 60 Mins (2nd Round)-gopi',
  'Meena Iyer (UK)(SRE) – Interview – Umbrella – 1:30 AM IST – Duration: 30 Mins-gopi',
  'Ravi Kumar (UK)(Java Developer) – Interview – Initrode – 4:00 PM IST – Duration: 60 Mins (1st Round)-gopi',
  'November 21, 2026',
  '1. Asha Nair (UK)(PM) – Interview – Hooli – 10:00 AM IST – Duration: 1 hr (Final Round)-karthik'
].join('\n');

test('Doc list: rows, dates, times, rounds, POC, repeats merged', () => {
  const p = CORE.parseDocList(doc, { today: '2026-11-20', pocNames: team });
  assert.equal(p.rows.length, 5);
  assert.equal(p.merged, 1);
  const by = n => p.rows.find(r => r.cand.startsWith(n));
  assert.deepEqual([by('Ravi').date, by('Ravi').time, by('Ravi').round, by('Ravi').client, by('Ravi').role, by('Ravi').loc], ['2026-11-20', '16:00', 'Round 1', 'Initrode', 'Java Developer', 'UK']);
  assert.equal(by('Ravi').poc, 'Gopi Krishna');        // only one Gopi on the team: full name
  assert.equal(by('Sita').tech, true);
  assert.equal(by('Sita').dur, 45);
  assert.equal(by('Arjun').round, 'Round 2');
  assert.equal(by('Arjun').tech, false);
  assert.equal(by('Meena').time, '01:30');              // after midnight: same list day (the 20th)
  assert.equal(by('Meena').date, '2026-11-20');
  assert.equal(by('Meena').roundGiven, false);
  assert.equal(by('Asha').date, '2026-11-21');
  assert.equal(by('Asha').round, 'Final');
  assert.equal(by('Asha').dur, 60);
  assert.equal(by('Asha').poc, 'Karthik');              // two Karthiks: never guessed
});

/* ---------- WhatsApp ---------- */
test('WhatsApp: copied messages with prefixes, bold dates and numbering', () => {
  const wa = [
    '[10:42 am, 25/11/2026] Pradeep Anna: *26 Nov 2026*',
    '[10:42 am, 25/11/2026] Pradeep Anna: 1. *Ravi Kumar* (UK)(Java Developer) - Interview - Initrode - 4:00 PM IST - Duration: 60 Mins (2nd Round)-gopi',
    '2) _Sita Rao_ (UK)(Data Engineer) - Interview - Globex - 11:30 PM IST - Duration: 45 Mins (1st Round)-gopi',
    '<Media omitted>',
    '25/11/2026, 21:05 - Pradeep Anna: 27/11/2026',
    '25/11/2026, 21:05 - Pradeep Anna: Arjun Das (UK)(QA) – Interview – Acme – 6:00 PM IST – Duration: 60 Mins (Final Round)-gopi',
  ].join('\n');
  const docText = CORE.whatsappToDoc(wa);
  assert.ok(!/\[10:42|Pradeep Anna:|\*|_Sita|<Media/.test(docText), docText);
  const p = CORE.parseDocList(docText, { today: '2026-11-25', pocNames: team });
  assert.equal(p.rows.length, 3);
  const by = n => p.rows.find(r => r.cand.startsWith(n));
  assert.deepEqual([by('Ravi').date, by('Ravi').round, by('Ravi').time], ['2026-11-26', 'Round 2', '16:00']);
  assert.deepEqual([by('Sita').date, by('Sita').time, by('Sita').cand], ['2026-11-26', '23:30', 'Sita Rao']);
  assert.deepEqual([by('Arjun').date, by('Arjun').round], ['2026-11-27', 'Final']);
});
test('WhatsApp: "Wednesday, 26 November" style headings', () => {
  const p = CORE.parseDocList(CORE.whatsappToDoc('Wednesday, 26 November 2026\nRavi Kumar (UK)(Dev) - Interview - Initrode - 4:00 PM IST - 60 Mins (1st Round)-gopi'), { today: '2026-11-25', pocNames: team });
  assert.equal(p.rows[0].date, '2026-11-26');
});

/* ---------- Tool Drive list ---------- */
const list = [
  '*HYD Team*',
  'Sri Charan S (Ireland) - 11:30',
  'Sakshi Goud (UK) - 12:30 (*Karthik Rao*)',
  'Ravi Kumar (UK) - 1:00 (*Gopi*)',
  '*Pradeep Anna Team*',
  'Meena Iyer (UK) - 6:00 (*Karthik*)',
].join('\n');
test('Tool Drive list: headings, no-AM/PM times read in order, after midnight', () => {
  const e = CORE.parseToolDriveList(list);
  assert.deepEqual(e.map(x => [x.name, x.time, x.tool, x.grp]), [
    ['Sri Charan S', '23:30', '', 'HYD Team'],      // no AM/PM: the list day runs from noon, so 11:30 is 11:30 PM
    ['Sakshi Goud', '00:30', 'Karthik Rao', 'HYD Team'],     // 12:30 after 11:30 -> after midnight
    ['Ravi Kumar', '01:00', 'Gopi', 'HYD Team'],
    ['Meena Iyer', '18:00', 'Karthik', 'Pradeep Anna Team'],
  ]);
});

const members = [
  { id: 1, name: 'Gopi Krishna', team: 'Pradeep Anna', isCallPilot: true },
  { id: 2, name: 'Karthik Rao', team: 'HYD', isCallPilot: true },
  { id: 3, name: 'Karthik Dhaniyala', team: 'Pradeep Anna', isCallPilot: true },
  { id: 4, name: 'Naresh Kumar', team: 'HYD', isCallPilot: true },
];
test('member lookup: exact name, unique first name, never a shared first name', () => {
  assert.equal(CORE.findMember('karthik rao', members).id, 2);
  assert.equal(CORE.findMember('Gopi', members).id, 1);
  assert.equal(CORE.findMember('Karthik', members), null);
  assert.equal(CORE.findMember('Someone Else', members), null);
});

test('matching the list to the day\'s interviews', () => {
  const calls = [
    { id: 11, candidate: 'Sri Charan S', client: 'Initrode', round: 'Round 1', time: '23:30', toolDrive: '', toolDriveMemberId: null },
    { id: 12, candidate: 'Sakshi Goud', client: 'Globex', round: 'Round 2', time: '00:30', toolDrive: 'Naresh Kumar', toolDriveMemberId: 4 },
    { id: 13, candidate: 'Ravi Kumar', client: 'Acme', round: 'Final', time: '01:30', toolDrive: '', toolDriveMemberId: null },
    { id: 14, candidate: 'Meena Iyer', client: 'Umbrella', round: 'Round 1', time: '18:00', toolDrive: '', toolDriveMemberId: null },
  ];
  const r = CORE.matchToolDrive(CORE.parseToolDriveList(list), calls, members, { HYD: members[3] });
  const by = id => r.find(x => x.call && x.call.id === id);
  // heading -> team lead (Naresh), interview had no Tool Drive
  assert.equal(by(11).ok, true); assert.equal(by(11).member.id, 4); assert.equal(by(11).fromTeam, true);
  // named person replaces the previous one
  assert.equal(by(12).ok, true); assert.equal(by(12).member.id, 2); assert.match(by(12).msg, /Replaces Naresh Kumar/);
  // time differs: matched but not ticked by default in the page
  assert.equal(by(13).ok, true); assert.match(by(13).msg, /Time differs/);
  // shared first name: refused
  assert.equal(by(14).ok, false); assert.match(by(14).msg, /not one team member/);
});
test('a team heading never replaces an existing Tool Drive', () => {
  const calls = [{ id: 21, candidate: 'Sri Charan S', client: 'X', round: 'Round 1', time: '23:30', toolDrive: 'Gopi Krishna', toolDriveMemberId: 1 }];
  const r = CORE.matchToolDrive(CORE.parseToolDriveList('*HYD Team*\nSri Charan S (UK) - 11:30'), calls, members, { HYD: members[3] });
  assert.equal(r[0].ok, false); assert.match(r[0].msg, /team heading not applied/);
});
test('a heading that is itself a team row is used before the chosen lead', () => {
  const m2 = members.concat([{ id: 9, name: 'HYD Team', team: 'HYD', isCallPilot: false }]);
  const calls = [{ id: 31, candidate: 'Sri Charan S', client: 'X', round: 'Round 1', time: '23:30', toolDrive: '', toolDriveMemberId: null }];
  const r = CORE.matchToolDrive(CORE.parseToolDriveList('*HYD Team*\nSri Charan S (UK) - 11:30'), calls, m2, { HYD: members[3] });
  assert.equal(r[0].member.id, 9);
});
test('two interviews at the same time: not set until one is picked, then matched like a single one', () => {
  const calls = [
    { id: 41, candidate: 'Sri Charan S', client: 'Initrode', round: 'Round 2', time: '23:30', toolDrive: '', toolDriveMemberId: null },
    { id: 42, candidate: 'Sri Charan S', client: 'Intervieew', round: 'Round 2', time: '23:30', toolDrive: '', toolDriveMemberId: null },
  ];
  const ent = CORE.parseToolDriveList('*HYD Team*\nSri Charan S (UK) - 11:30');
  const r = CORE.matchToolDrive(ent, calls, members, { HYD: members[3] })[0];
  assert.equal(r.ok, false); assert.equal(r.call, null);
  assert.deepEqual(r.choices.map(c => c.id), [41, 42]); assert.match(r.msg, /Initrode, Intervieew\. Pick the interview/);
  const p = CORE.matchToolDrive([r.e], [r.choices[0]], members, { HYD: members[3] })[0];   // what the page does on pick
  assert.equal(p.ok, true); assert.equal(p.call.id, 41); assert.equal(p.member.id, 4);
});
/* ---------- auto assign (Call Tracker rules) ---------- */
const crew = [
  { id: 1, name: 'Arun Test', team: 'Lead Team' }, { id: 2, name: 'Bala Test', team: 'Lead Team' },
  { id: 3, name: 'Chitra Test', team: 'Lead Team' }, { id: 9, name: 'Lead Team', team: 'Lead Team' },
];
const call = (id, time, extra) => Object.assign({ id, time, duration: 30, status: 'Scheduled', toolDriveMemberId: null, notes: '' }, extra || {});
const who = plan => Object.fromEntries(plan.map(x => [x.id, x.memberId]));

test('auto assign: fewest calls today, no overlaps, existing calls stay and count', () => {
  const existing = [call(1, '18:00', { toolDriveMemberId: 1 }), call(2, '18:30', { toolDriveMemberId: 1 })];
  const pending = [call(10, '18:00'), call(11, '18:15'), call(12, '19:00')];
  const w = who(CORE.autoPlan(existing.concat(pending), pending, crew, { team: 'Lead Team' }));
  assert.notEqual(w[10], 1);                      // Arun is busy at 18:00
  assert.notEqual(w[10], w[11]);                  // 18:00 and 18:15 overlap
  assert.ok([w[10], w[11]].every(x => x === 2 || x === 3));
  assert.notEqual(w[12], 9);                      // the lead is not needed: someone is free
});
test('auto assign: the lead only when everyone else is busy, then the call stays open', () => {
  const pending = [call(20, '20:00'), call(21, '20:00'), call(22, '20:00'), call(23, '20:00'), call(24, '20:00')];
  const plan = CORE.autoPlan(pending, pending, crew, { team: 'Lead Team' });
  const w = who(plan);
  assert.deepEqual([w[20], w[21], w[22]].sort(), [1, 2, 3]);
  assert.equal(w[23], 9);
  assert.equal(w[24], null); assert.match(plan.find(x => x.id === 24).why, /busy/);
});
test('auto assign: asked for in the notes; leave; past midnight; night calls go to the fewest this week', () => {
  const pending = [call(30, '21:00', { notes: 'Phone call (strictly Chitra)' }), call(31, '23:45', { duration: 60 }), call(32, '00:15'),
    call(33, '02:30'), call(34, '15:00', { notes: 'handler: Bala' })];
  const plan = CORE.autoPlan(pending, pending, crew, { team: 'Lead Team', leave: [2], night: { 1: 3, 3: 1 } });
  const w = who(plan);
  assert.equal(w[30], 3);                                                    // strictly Chitra
  assert.equal(w[34], null); assert.match(plan.find(x => x.id === 34).why, /on leave/);   // Bala asked for, on leave
  assert.notEqual(w[32], w[31]);                                             // 00:15 is inside 23:45 + 60 min
  assert.equal(w[33], 3);                                                    // night: Chitra has fewer night calls than Arun
  assert.ok(Object.values(w).every(x => x !== 2));                           // Bala on leave
  assert.equal(CORE.isNightTime('02:00'), true); assert.equal(CORE.isNightTime('01:59'), false);
  assert.ok(CORE.lineMin('00:15') > CORE.lineMin('23:45'));
});
test('auto assign: busy slots keep a person free of overlapping calls but do not count as calls', () => {
  const busy = [{ memberId: 1, time: '19:00', duration: 60 }, { memberId: 2, time: '19:30', duration: 30 }, { memberId: 3, time: '00:30', duration: 60 }];
  const pending = [call(40, '19:15'), call(41, '19:45'), call(42, '01:00'), call(43, '22:00', { notes: 'strictly Arun' })];
  const plan = CORE.autoPlan(pending, pending, crew, { team: 'Lead Team', busy });
  const w = who(plan);
  assert.ok(w[40] !== 1);                         // Arun busy 19:00-20:00
  assert.ok(w[41] !== 1 && w[41] !== 2);          // Bala busy 19:30-20:00
  assert.notEqual(w[42], 3);                      // Chitra busy 00:30-01:30 (after midnight)
  assert.equal(w[43], 1);                         // the slot is over by 22:00
  const p2 = CORE.autoPlan([call(44, '19:30', { notes: 'strictly Bala' })], [call(44, '19:30', { notes: 'strictly Bala' })], crew, { team: 'Lead Team', busy });
  assert.equal(p2[0].memberId, null); assert.match(p2[0].why, /busy/);   // asked for, but in a busy slot
});

/* ---------- Copy all calls (Assign Interviews) ---------- */
test('round labels in the daily list format', () => {
  assert.equal(CORE.roundLabel('Round 1'), '1st Round');
  assert.equal(CORE.roundLabel('Round 2'), '2nd Round');
  assert.equal(CORE.roundLabel('Round 3'), '3rd Round');
  assert.equal(CORE.roundLabel('Round 4'), '4th Round');
  assert.equal(CORE.roundLabel('Round 11'), '11th Round');
  assert.equal(CORE.roundLabel('Final'), 'Final Round');
  assert.equal(CORE.roundLabel(''), '');
});
test('a call as one line of the daily list', () => {
  assert.equal(CORE.callLine({ candidate: 'Arjun Testname', location: 'UK', client: 'Collins Aerospace', role: 'Test Engineer', time: '19:30', duration: 30, round: 'Round 1' }),
    'Arjun Testname (UK) – Interview – Collins Aerospace - Test Engineer – 7:30 PM IST – Duration: 30 Mins (1st Round)');
  assert.equal(CORE.callLine({ candidate: 'Divya A', client: 'AECOM', role: 'Risk Analyst', time: '20:00', duration: 30, round: 'Round 1' }),
    'Divya A – Interview – AECOM - Risk Analyst – 8:00 PM IST – Duration: 30 Mins (1st Round)');                 // no location yet
  assert.equal(CORE.callLine({ candidate: 'Anju M', client: 'TD Bank', role: '', time: '01:30', duration: 45, round: 'Round 3' }),
    'Anju M – Interview – TD Bank – 1:30 AM IST – Duration: 45 Mins (3rd Round)');
  assert.match(CORE.callLine({ candidate: 'X', client: 'Y', time: null, duration: null, round: 'Round 1' }), /– Time TBD – Duration: 30 Mins/);
});
test('copied calls paste as two columns (tab-separated text and an HTML table)', () => {
  const t = CORE.copyTable([['A – Interview – B', 'Avinash'], ['C\tD – x', 'Naresh <HYD>']]);
  assert.equal(t.text, 'A – Interview – B\tAvinash\nC D – x\tNaresh <HYD>');
  assert.equal(t.html, '<table><tr><td>A – Interview – B</td><td>Avinash</td></tr><tr><td>C D – x</td><td>Naresh &lt;HYD&gt;</td></tr></table>');
});
test('cp_day_calls returns the candidate location and stays admin-only', () => {
  const last = SQL.lastIndexOf('function public.cp_day_calls(');
  const fn = SQL.slice(last, SQL.indexOf('end $$', last));
  assert.match(fn, /'location', nullif\(btrim\(cd\.location\), ''\)/);
  assert.match(fn, /cp_require\(true\)/);
});

/* ---------- Add Interviews: Tool Drive list duplicates ---------- */
test('Tool Drive list: the same call twice is skipped the second time, with the reason', () => {
  const calls = [{ id: 7, time: '00:30', candidate: 'Sushmitha Kamani', toolDrive: '', toolDriveMemberId: null, status: 'Scheduled' }];
  const mem = [{ id: 1, name: 'Naresh', isCallPilot: true, team: 'HYD' }, { id: 2, name: 'Pradeep Anna', isCallPilot: true, team: 'Pradeep Anna' }];
  const r = CORE.tdListMatch([
    { name: 'Sushmitha Kamani', time: '00:30', tool: 'Naresh', grp: '*HYD Team*' },
    { name: 'Sushmitha Kamani', time: '00:30', tool: 'Pradeep Anna', grp: '*Pradeep Anna Team*' },
  ], calls, mem);
  assert.equal(r[0].ok, true); assert.equal(r[0].member.id, 1);
  assert.equal(r[1].ok, false); assert.equal(r[1].dup, true);
  assert.match(r[1].msg, /already in the Tool Drive list \(line 1\)/);
});
test('Tool Drive list: (Name) without asterisks, times without AM/PM, repeated candidates kept for the check', () => {
  const e = CORE.parseToolDriveList('Pradeep Anna Team\nNIKHILA TESTURI - 12:30 (Pradeep Anna)\n\nHYD Team\nSushmitha Basavaraju (UK) - 10:45\n\nPradeep Anna Team\nSushmitha Kamani - 12:30 (Naresh)\n\nHYD Team\nSushmitha Kamani - 12:30 (Avinash)\nSushmitha Kamani - 12:30 (Avinash)');
  assert.equal(e.length, 4);                                   // the word-for-word repeat is kept once
  assert.equal(e[0].tool, 'Pradeep Anna'); assert.equal(e[0].ampm, false);
  assert.equal(e[1].tool, '');  assert.equal(e[1].name, 'Sushmitha Basavaraju');   // (UK) before the time is not a name
  assert.deepEqual(e.slice(2).map(x => x.tool), ['Naresh', 'Avinash']);
  const mem = [{ id: 1, name: 'Naresh', isCallPilot: true, team: 'HYD' }, { id: 2, name: 'Pradeep Anna', isCallPilot: true, team: 'Pradeep Anna' }, { id: 3, name: 'Avinash', isCallPilot: true, team: 'HYD' }];
  const calls = [{ id: 9, time: '00:30', candidate: 'Nikhila Testuri', status: 'Scheduled', toolDrive: '', toolDriveMemberId: null },
                 { id: 10, time: '00:30', candidate: 'Sushmitha Kamani', status: 'Scheduled', toolDrive: '', toolDriveMemberId: null }];
  const r = CORE.tdListMatch(e, calls, mem);
  assert.equal(r[0].call.id, 9); assert.equal(r[0].member.id, 2); assert.equal(r[0].ok, true);   // "12:30" finds the 12:30 AM call
  assert.equal(r[2].member.id, 1); assert.equal(r[2].ok, true);
  assert.equal(r[3].dup, true); assert.match(r[3].msg, /line 3/);                                 // Kamani again: skipped, with the reason
  assert.match(CORE.tdListMatch([{ name: 'Nikhila Testuri', time: '12:30', ampm: true, tool: 'Naresh', grp: '' }], calls, mem)[0].msg, /Time differs/);   // "12:30 PM" written: flagged, not taken as the same time
});
test('Add Interviews: a Date Pending interview the list updates can be named in the Tool Drive list', () => {
  assert.match(html, /s\.result === "added" \|\| s\.result === "rescheduled" \|\| s\.result === "updated"\)\)\s*ADD\.pseudo\.push/);
  assert.match(html, /updated: \["Will update the Date Pending interview", "added"\]/);
  assert.match(html, /if \(s\.interviewId\) idMap\["n" \+ i\] = s\.interviewId/);   // after Save all its id gets the Tool Drive
});
test('Add Interviews preview shows only the listed calls; a same-round duplicate is skipped with a reason', () => {
  assert.match(html, /if \(tdOf\[String\(c\.id\)\]\) lines\.push\(\{ call: c \}\); else hidden\+\+;/);   // other calls of the date are not listed
  assert.match(html, /result: "duplicate", message: DUPE_MSG/);
  assert.match(html, /if \(!x\.skipDupe\) idx\.push\(i\)/);                                          // skipped lines are never sent
});

/* ---------- Handler Workload ---------- */
test('workload totals add up every column', () => {
  const t = CORE.workloadTotals([
    { assigned: 8, scheduled: 0, completed: 6, cancelled: 1, rescheduled: 1, night: 1 },
    { assigned: 7, scheduled: 0, completed: 5, cancelled: 0, rescheduled: 2, night: 0 },
    { assigned: 2, scheduled: 1, completed: 1, cancelled: 0, rescheduled: 0, night: 0 },
  ]);
  assert.deepEqual(t, { assigned: 17, scheduled: 1, completed: 12, cancelled: 1, rescheduled: 3, night: 1 });
  assert.deepEqual(CORE.workloadTotals([]), { assigned: 0, scheduled: 0, completed: 0, cancelled: 0, rescheduled: 0, night: 0 });
});
test('cp_day_workload: Tool Drive calls of one day, rescheduled counted, same access as the Calls page', () => {
  const body = SQL.slice(SQL.indexOf('function public.cp_day_workload('));
  const fn = body.slice(0, body.indexOf('end $$'));
  assert.match(fn, /perform public\.cp_require\(\)/);
  assert.match(fn, /i\.interview_date = p_date and i\.tool_drive_member_id = tm\.id/);
  assert.match(fn, /interview_status = 'Rescheduled'\) as rescheduled/);
  assert.match(fn, /interview_time >= time '02:00' and i\.interview_time < time '06:00'/);   // the Auto assign night rule
  assert.match(fn, /when adm and p_member is not null and public\.cp_member_in_scope\(p_member\) then p_member/);
  assert.match(fn, /else tm\.id = me end/);                                                    // a handler sees only themselves
  assert.match(SQL, /revoke all on function public\.cp_day_workload\(date, bigint\) from public, anon/);
  assert.match(html, /one \? \{ p_date: from, p_member: member \} : \{ p_from: from, p_to: to, p_member: member \}/);   // same member scope as the call lists
});
test('cp_range_workload: the month in Past calls List, same counts and access as cp_day_workload', () => {
  const body = SQL.slice(SQL.indexOf('function public.cp_range_workload('));
  const fn = body.slice(0, body.indexOf('end $$'));
  assert.match(fn, /perform public\.cp_require\(\)/);
  assert.match(fn, /p_to - p_from > 62/);
  assert.match(fn, /i\.interview_date between p_from and p_to and i\.tool_drive_member_id = tm\.id/);
  assert.match(fn, /interview_status = 'Rescheduled'\) as rescheduled/);
  assert.match(fn, /when adm and p_member is not null and public\.cp_member_in_scope\(p_member\) then p_member/);
  assert.match(fn, /else tm\.id = me end/);
  assert.match(SQL, /revoke all on function public\.cp_range_workload\(date, date, bigint\) from public, anon/);
  assert.doesNotMatch(html, /id="c_wld"/);                                                   // no day picker in List view any more
  assert.match(html, /loadWl\(PAST\.month \+ "-01", mEnd < yday \? mEnd : yday, true\)/);   // whole month, up to yesterday
});

/* ---------- Past calls: months, calendar, calls per day ---------- */
test('months move across years', () => {
  assert.equal(CORE.addMonths('2026-12', 1), '2027-01');
  assert.equal(CORE.addMonths('2026-01', -1), '2025-12');
  assert.equal(CORE.addMonths('2026-11', 0), '2026-11');
});
test('calendar grid: weeks start on Monday, blanks pad the first and last week', () => {
  const g = CORE.monthGrid('2026-11');              // 1 Nov 2026 is a Sunday
  assert.ok(g.every(w => w.length === 7));
  assert.deepEqual(g[0], ['', '', '', '', '', '', '2026-11-01']);
  assert.equal(g[1][0], '2026-11-02');               // Monday
  assert.equal(g.flat().filter(Boolean).length, 30);
  assert.equal(g[g.length - 1][0], '2026-11-30');
  assert.equal(CORE.monthGrid('2027-02').flat().filter(Boolean).length, 28);
  assert.equal(CORE.monthGrid('2028-02').flat().filter(Boolean).length, 29);   // leap year
});
test('day label', () => {
  assert.equal(CORE.dayLabel('2026-11-05'), 'Thu, 5 Nov');
  assert.equal(CORE.dayLabel('2026-12-01'), 'Tue, 1 Dec');
});
test('past calls: counts per day and days newest first', () => {
  const calls = [
    { id: 1, date: '2026-11-03', status: 'Completed', group: 'done' },
    { id: 2, date: '2026-11-03', status: 'Cancelled', group: 'done' },
    { id: 3, date: '2026-11-03', status: 'Scheduled', group: 'notUpdated' },
    { id: 4, date: '2026-11-10', status: 'Date Pending', group: 'done' },
    { id: 5, date: '2026-11-03', status: 'Completed', group: 'done' },
  ];
  const c = CORE.dayCounts(calls);
  assert.deepEqual(c['2026-11-03'], { total: 4, completed: 2, cancelled: 1, notUpdated: 1 });
  assert.deepEqual(c['2026-11-10'], { total: 1, completed: 0, cancelled: 0, notUpdated: 0 });
  const d = CORE.callsByDay(calls);
  assert.deepEqual(d.map(x => x.date), ['2026-11-10', '2026-11-03']);
  assert.deepEqual(d[1].calls.map(x => x.id), [1, 2, 3, 5]);   // list order kept within a day
  assert.deepEqual(CORE.callsByDay([]), []);
});
test('cp_past_calls: one month before today, same access rules as cp_my_calls, signed-in users only', () => {
  const body = SQL.slice(SQL.indexOf('function public.cp_past_calls('));
  const fn = body.slice(0, body.indexOf('end $$'));
  assert.match(fn, /perform public\.cp_require\(\)/);
  assert.match(fn, /least\([^;]*today - 1\)/);                                       // never today or later
  assert.match(fn, /when adm and p_member is not null and public\.cp_member_in_scope\(p_member\) then p_member/);
  assert.match(fn, /else i\.tool_drive_member_id = me or i\.call_support_1 = me or i\.call_support_2 = me end/);
  assert.match(fn, /interview_status <> 'Rescheduled'/);
  assert.match(SQL, /revoke all on function public\.cp_past_calls\(bigint, date\) from public, anon/);
});

/* ---------- page and SQL ---------- */
test('every inline script on the page parses', () => {
  for (const m of html.matchAll(/<script>([\s\S]*?)<\/script>/g)) new Function(m[1]);
});
test('the page calls only cp_* functions, each defined in the migration and granted to signed-in users only', () => {
  const used = [...new Set([...html.matchAll(/rpc\("([a-z_]+)"/g)].map(m => m[1]))];
  assert.ok(used.length >= 8, used.join(','));
  for (const f of used) {
    assert.match(f, /^cp_/);
    assert.match(SQL, new RegExp('create or replace function public\\.' + f + '\\('), f + ' is defined');
    assert.ok(SQL.includes("'" + f + '(') || new RegExp('grant execute on function [^;]*public\\.' + f + '\\(').test(SQL), f + ' is in the grant list');
  }
  assert.doesNotMatch(SQL, /grant[^;]*to\s+anon/i);
});
test('admin-only functions check for an admin in the database', () => {
  for (const f of ['cp_members', 'cp_day_calls', 'cp_unmatched_tool_drive', 'cp_set_member', 'cp_import_interviews', 'cp_assign_tool_drive']) {
    const body = SQL.slice(SQL.indexOf('function public.' + f + '('));
    assert.match(body.slice(0, body.indexOf('end $$')), /cp_require\(true\)/, f);
  }
});
test('handler functions are limited to the caller (cp_scope / cp_member_id), never by first name', () => {
  for (const f of ['cp_dashboard', 'cp_incentives']) {
    const body = SQL.slice(SQL.indexOf('function public.' + f + '('));
    assert.match(body.slice(0, body.indexOf('end $$')), /cp_scope\(p_member, p_team\)/, f);
  }
  const mc = SQL.slice(SQL.indexOf('function public.cp_my_calls('));
  assert.match(mc.slice(0, mc.indexOf('end $$')), /case when public\.cp_is_admin\(\) then coalesce\(p_member, public\.cp_member_id\(\)\) else public\.cp_member_id\(\) end/);
  const sc = SQL.slice(SQL.indexOf('function public.cp_scope('));
  assert.match(sc.slice(0, sc.indexOf('end $$')), /if not public\.cp_is_admin\(\) then[\s\S]*cp_member_id\(\)/);
  assert.doesNotMatch(SQL.slice(SQL.indexOf('-- 7. READ functions')), /split_part\([^)]*tool_drive/);
});
test('no secrets in the page', () => {
  assert.doesNotMatch(html, /service_role|SUPABASE_SERVICE|eyJhbGciOi/);
});


/* ---------- patterns from the team's real daily lists (made-up names) ---------- */
const dayList = [
  "Call's for tomorrow (25th Nov)",
  '1.\tAsha Kiran Rao (UK) – Interview – Optimizely - Associate Business Systems Analyst – 2:30 PM IST – Duration: 30 Mins (1st Round)',
  '2.\tMeera B (UK) – Interview – Lumai - AI Modelling and Simulation Engineer – 2:30 PM IST – Duration: 30 Mins (1st Round)',
  '3.\tRohan Varma Kota (UK) – Call – Phn call - IVC Evidensia - Resource Planner - Data Analyst – 2:30 PM IST – Duration: 30 Mins (1st Round) ',
  '4.\tNisha Reddy (Ireland) – Interview – Regeneron - (IT Applications Analyst Quality Systems) – 3:00 PM IST – Duration: 30 Mins (1st Round)',
  '5.\tKiran Kumar M (IR) – Interview – Optum - senior data engineer – 3:30 PM IST – Duration: 20 Mins (1st Round) (Candidate Own Side)',
  '6.\tAsha Kiran Rao (UK) – Interview – Technical Interview - Revolution Beauty - Demand Planner – 5:00 PM IST – Duration: 60 Mins (2nd Round) (Rescheduled from 24th)',
  '7.\tLatha devi kunduru – Phone Interview – Hennepin Healthcare - Qual Perf Improve Data Analyst – 8:00 PM IST – Duration: 30 Mins (1st Round)',
  '8.\tTara Menon – Interview – Fontainebleau Las Vegas - cyber security engineer – 12:00 AM IST – Duration: 30 Mins (1st Round)',
  '9.\tGita Pillai -(UK)- Interview –Helping Hands Homecare-(Graduate Analytics Engineer)(Waiting for Invite)(1st round)',
  '10.\tAnil Shetty - Interview - University of North Carolina Asheville - Linux Systems Administrator - Waiting For Invite',
  '11.\tRavi Teja – Interview - EOS IT Solutions – Compliance Analyst – (1 st round, 30 mins) (Waiting for invite)Candidate own side',
].join('\n\n');
const dayRows = CORE.parseDocList(CORE.whatsappToDoc(dayList), { today: '2026-11-24', date: '2026-11-24' }).rows;

test('daily list: "(25th Nov)" heading sets the date for every line', () => {
  assert.equal(dayRows.length, 11);
  assert.ok(dayRows.every(r => r.date === '2026-11-25'));
});
test('daily list: client and role after the client, multi-part and bracketed roles, statuses in notes', () => {
  const at = i => dayRows[i - 1];
  assert.deepEqual([at(1).client, at(1).role], ['Optimizely', 'Associate Business Systems Analyst']);
  assert.deepEqual([at(3).client, at(3).role, at(3).notes], ['IVC Evidensia', 'Resource Planner - Data Analyst', 'Phone call']);
  assert.deepEqual([at(4).client, at(4).role, at(4).notes], ['Regeneron', 'IT Applications Analyst Quality Systems', '']);
  assert.deepEqual([at(5).loc, at(5).role, at(5).notes], ['IR', 'senior data engineer', 'Candidate Own Side']);
  assert.deepEqual([at(6).client, at(6).role, at(6).round], ['Revolution Beauty', 'Demand Planner', 'Round 2']);
  assert.deepEqual([at(8).time, at(8).date], ['00:00', '2026-11-25']);           // midnight stays on the 25th list
  assert.deepEqual([at(9).client, at(9).role, at(9).notes, at(9).time], ['Helping Hands Homecare', 'Graduate Analytics Engineer', 'Waiting for Invite', '']);
  assert.deepEqual([at(10).role, at(10).notes], ['Linux Systems Administrator', 'Waiting For Invite']);
  assert.deepEqual([at(11).client, at(11).role, at(11).dur, at(11).round], ['EOS IT Solutions', 'Compliance Analyst', 30, 'Round 1']);
});
test('daily Tool Drive list: names written differently still match the right call and person', () => {
  const calls = dayRows.filter(r => r.time).map((r, i) => ({ id: 100 + i, candidate: r.cand, client: r.client, round: r.round, time: r.time, toolDrive: '', toolDriveMemberId: null }));
  const mem = ['Karthik Dhaniyala', 'Karthik Rao', 'Avinash Kumar', 'Naresh Kumar', 'HYD Lead'].map((n, i) => ({ id: i + 1, name: n, isCallPilot: true }));
  const list = ['*HYD Team*', 'Meera Bhaskaran (UK) - 2:30', 'Rohan Varma Kota (UK) - 2:30 (*Karthik D*)', 'Latha Devi Kundurru - 8:00 (*Avinash*)',
    'Tara Menon - 12:00', 'Someone Else - 1:30'].join('\n');
  const r = CORE.matchToolDrive(CORE.parseToolDriveList(list), calls, mem, { HYD: mem[4] });
  const by = n => r.find(x => x.e.name === n);
  assert.equal(by('Meera Bhaskaran').call.candidate, 'Meera B');                 // initial
  assert.equal(by('Meera Bhaskaran').member.name, 'HYD Lead');                    // team heading -> lead
  assert.equal(by('Rohan Varma Kota').member.name, 'Karthik Dhaniyala');           // "Karthik D"
  assert.equal(by('Latha Devi Kundurru').call.client, 'Hennepin Healthcare');      // spelling slip
  assert.equal(by('Tara Menon').call.time, '00:00');                               // "12:00" after 8:00 PM = midnight
  assert.equal(by('Someone Else').ok, false);
});
test('names: same person despite initials, short forms and small slips; different people stay apart', () => {
  for (const [a, b] of [['Meera B', 'Meera Bhaskaran'], ['Rahul Vernon D', 'Rahul Vernon Dsouza'], ['Latha devi kunduru', 'Latha Devi Kundurru'],
    ['Ammita Rao', 'Amita Rao'], ['Vikram Reddy', 'Vikram Reddy Choudary'], ['Sita Ram', 'Ram Sita']]) assert.ok(CORE.sameName(a, b), a + ' = ' + b);
  for (const [a, b] of [['Kiran Kumar Gopalan', 'Kiran Kumar Nagaraju'], ['Anita Rao', 'Anand Kumar'], ['Sai Nag Pilla', 'Sai Dilip Kumar']])
    assert.ok(!CORE.sameName(a, b), a + ' != ' + b);
});
test('heading dates', () => {
  assert.equal(CORE.headingDate("Call's for tomorrow (25th Nov)", '2026-11-24'), '2026-11-25');
  assert.equal(CORE.headingDate('October 5, 2026 (Monday)', '2026-11-24'), '2026-10-05');
  assert.equal(CORE.headingDate('Calls for 2nd Jan', '2026-12-30'), '2027-01-02');
  assert.equal(CORE.headingDate('Tomorrow calls', '2026-11-24'), '');
});
test('a new role is only flagged, never held (decision 25 Nov 2026)', () => {
  const R = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'supabase', 'migrations', '20261125000002_callpilots_roles.sql'), 'utf8');
  assert.match(R, /create or replace function public\.cp_import_interviews\(/);
  assert.doesNotMatch(R, /kind := 'newrole'/);
  assert.match(R, /'newRole', v_newrole/);
  assert.doesNotMatch(html, /review_new_role/);
  const sync = fs.readFileSync(path.join(__dirname, '..', '..', 'ttop', 'api', 'sync-doc.js'), 'utf8');
  assert.doesNotMatch(sync, /'newrole'/);
});
test('Tool Drive list copied with WhatsApp prefixes keeps headings and (*Name*) tags', () => {
  const plain = ['*HYD Team*', 'Asha Kiran Rao (UK) - 2:30', 'Meera Bhaskaran (UK) - 7:00 (*Karthik D*)', '', '*Pradeep Anna Team*', 'Tara Menon - 12:00'].join('\n');
  const wa = ['[9:15 pm, 24/11/2026] Pradeep: *HYD Team*', '[9:15 pm, 24/11/2026] Pradeep: Asha Kiran Rao (UK) - 2:30',
    '[9:15 pm, 24/11/2026] Pradeep: Meera Bhaskaran (UK) - 7:00 (*Karthik D*)', '24/11/2026, 21:16 - Pradeep: *Pradeep Anna Team*',
    '24/11/2026, 21:16 - Pradeep: Tara Menon - 12:00', '<Media omitted>'].join('\n');
  const a = CORE.parseToolDriveList(plain), b = CORE.parseToolDriveList(wa);
  const noLn = L => L.map(({ ln, ...x }) => x);   // line numbers differ (blank lines in the plain paste)
  assert.deepEqual(noLn(b), noLn(a));
  assert.deepEqual(b.map(x => [x.name, x.time, x.tool, x.grp]), [
    ['Asha Kiran Rao', '14:30', '', 'HYD Team'], ['Meera Bhaskaran', '19:00', 'Karthik D', 'HYD Team'], ['Tara Menon', '12:00', '', 'Pradeep Anna Team']]);   // first line after a heading: noon (TTOP rule)
});
test('"4.Name" (no space after the number) is read without the number', () => {
  const p = CORE.parseDocList('4.Asha Kiran Rao (ireland) – Interview – Google – 6:30 PM IST – Duration: 1HR (1st Round)', { today: '2026-11-26' });
  assert.equal(p.rows[0].cand, 'Asha Kiran Rao');
  assert.equal(p.rows[0].loc, 'ireland');
  assert.equal(p.rows[0].dur, 60);
});
test('Calls page: Today and Past calls as two tabs (Past: List or Calendar); admins can switch to My view', () => {
  assert.match(html, /data-ct="today"/);
  assert.match(html, /data-ct="past"/);
  assert.match(html, /tab === "today" \? '<div id="c_wl"><\/div>' \+ sec\("today", "Today"\) : pastSection\(past, g\.notUpdated, maxMonth\)/);
  assert.match(html, /data-pv="list"/);
  assert.match(html, /data-pv="calendar"/);
  assert.match(html, /rpc\("cp_past_calls", \{ p_member: member, p_month: PAST\.month \+ "-01" \}\)/);   // same member scope as the Today tab
  assert.doesNotMatch(html, /sec\("tomorrow"|sec\("week"/);
  assert.match(html, /data-view="admin"/);
  assert.match(html, /data-view="mine"/);
  assert.match(html, /if \(ME\.realAdmin && !ME\.isAdmin\) return \{ p_month: STATE\.month \+ "-01", p_member: ME\.memberId \|\| -1, p_team: null \}/);   // My view = own data only
  assert.match(html, /ME\.isAdmin = ME\.realAdmin && STATE\.view === "admin"/);
});

test('a short name from the team board (alias) finds the person', () => {
  const mem = [{ id: 1, name: 'Pavan Mockname', alias: 'Pavan M' }, { id: 2, name: 'Pavan Testa' }, { id: 3, name: 'Karthik Sample' }, { id: 4, name: 'Karthik Dummyson', alias: 'Karthik D' }];
  assert.equal(CORE.findMember('Pavan M', mem).id, 1);
  assert.equal(CORE.findMember('karthik d', mem).id, 4);
  assert.equal(CORE.findMember('Pavan', mem), null);          // two Pavans: never guessed
});

test('import check: "Did you mean" candidates and clients, like the TTOP card', () => {
  const pool = ['Privan Tesko', 'Tesko Ravi Kumar', 'Meena Sample', 'Privat Tesko'];
  const got = CORE.candSuggest('Privat Teskoo', pool);
  assert.ok(got.includes('Privat Tesko') && got.includes('Privan Tesko'));
  assert.ok(!got.includes('Meena Sample'));
  assert.ok(got.length <= 3);
  assert.deepEqual(CORE.candSuggest('Meena Sample', ['Meena Sample']), []);   // itself is not a suggestion
  assert.deepEqual(CORE.clientSuggest('Acme Widgets Inc', ['Acme Widgets', 'Acme Widgetz LLC', 'Zeta Corp']), ['Acme Widgets', 'Acme Widgetz LLC']);
  assert.deepEqual(CORE.clientSuggest('The Group', ['Zeta Corp']), []);       // only suffixes: no key, no guess
  assert.match(html, /checkBox\(c\)/);
  assert.match(SQL, /create or replace function public\.cp_import_fix\(p_id bigint, p_action text, p_value text default null\)/);
  assert.match(SQL, /'check', public\.cp_check_tidy\(i\.import_check\) - 'by'/);
});

test('Interview list: two rounds of one job on one day are two interviews', () => {
  const p = CORE.parseDocList('1. Ravi Testname – Interview – Acme Corp – Analyst – waiting for invite\n2. Ravi Testname – Interview – Acme Corp – Analyst – waiting for invite (2nd round)', { today: '2026-12-04', date: '2026-12-04', pocNames: [] });
  assert.equal(p.rows.length, 2);
  assert.deepEqual(p.rows.map(r => r.round).sort(), ['Round 1', 'Round 2']);
});

test('Tool Drive list tab: tag = person, no tag = the team heading, same-time names matched loosely', () => {
  assert.ok(CORE.looseName('Bandaru Ravi Teja', 'Ravi Teja B'));
  assert.ok(CORE.looseName('HARIKRISHNA TESTWALA', 'Hari Krishna'));
  assert.ok(!CORE.looseName('Ravi Kumar', 'Kiran Rao'));
  const calls = [
    { id: 1, time: '17:00', candidate: 'Ravi Teja B', client: 'Acme', status: 'Scheduled', toolDrive: '', toolDriveMemberId: null },
    { id: 2, time: '18:30', candidate: 'Udaya Testa', client: 'Beta', status: 'Scheduled', toolDrive: '', toolDriveMemberId: null },
    { id: 3, time: '00:10', candidate: 'Hari Krishna', client: 'Gamma', status: 'Scheduled', toolDrive: 'Arun Sample', toolDriveMemberId: 9 },
    { id: 4, time: '00:30', candidate: 'Meena Demo', client: 'Delta', status: 'Scheduled', toolDrive: '', toolDriveMemberId: null },
    { id: 5, time: '00:30', candidate: 'Meena Demo', client: 'Epsilon', status: 'Scheduled', toolDrive: '', toolDriveMemberId: null }];
  const mem = [{ id: 7, name: 'Kiran Example' }, { id: 9, name: 'Arun Sample' }];
  const e = CORE.parseToolDriveList('*HYD Team*\nBandaru Ravi Teja (UK) - 5:00\nUdaya Testa (UK) - 6:30 (*Kiran Example*)\n\n*Pradeep Anna Team*\nKavya Sample - 10:00\nHARIKRISHNA TESTWALA - 12:10\nMeena Demo - 12:30');
  const m = CORE.tdListMatch(e, calls, mem);
  assert.equal(m[0].call.id, 1); assert.equal(m[0].team, 'HYD Team'); assert.ok(m[0].ok);
  assert.equal(m[1].member.id, 7); assert.ok(m[1].ok);
  assert.ok(!m[2].call && !m[2].ok);                                    // no interview for this line
  assert.equal(m[3].call.id, 3); assert.ok(!m[3].ok && m[3].same);      // a person already drives it: the heading does not replace them
  assert.ok(m[4].choices && m[4].choices.length === 2 && !m[4].ok);     // two interviews at 12:30 AM: the page asks which one
  assert.match(SQL, /create or replace function public\.cp_apply_tool_drive_list\(p_date date, p_rows jsonb, p_dry boolean default false\)/);
  assert.match(html, /box\("a_t", 1, "Interview list"/);               // both lists in one card, one Preview, one Save all
  assert.match(html, /box\("t_t", 2, "Tool Drive list"/);
  assert.equal((html.match(/id="a_p">Preview</g) || []).length, 1);
  assert.match(html, /idMap\["n" \+ i\] = s\.interviewId/);             // new calls get their Tool Drive in the same Save all
});

/* ---------- Assign Interviews: Reassign from a Tool Drive list, Support needed ---------- */
test('reassign: list names stay, the other calls are given out again by time slot, nobody free = support', () => {
  const calls = [
    call(40, '19:00', { candidate: 'Cand One', toolDriveMemberId: 2 }),
    call(41, '19:00', { candidate: 'Cand Two', toolDriveMemberId: 1 }),
    call(42, '19:00', { candidate: 'Cand Three', toolDriveMemberId: 1 }),
    call(43, '19:00', { candidate: 'Cand Four', toolDriveMemberId: 3 }),
    call(44, '19:00', { candidate: 'Cand Five', toolDriveMemberId: 3 }),
    call(45, '19:00', { candidate: 'Cand Six', toolDriveMemberId: 3, status: 'Cancelled' })
  ];
  const entries = CORE.parseToolDriveList('Cand One - 7:00 (*Arun*)\nCand Two - 7:00 (*Chitra*)\nNobody Here - 7:00 (*Bala*)');
  const r = CORE.reassignPlan(calls, crew, CORE.tdListMatch(entries, calls, crew), { team: 'Lead Team' });
  assert.deepEqual(r.fixed, { 40: 1, 41: 3 });                     // the list's names are kept
  const w = who(r.plan);
  assert.deepEqual(Object.keys(w).map(Number).sort(), [42, 43, 44]); // the cancelled call is left alone
  assert.ok(Object.values(w).every(x => x !== 1 && x !== 3));       // Arun and Chitra are busy at 19:00 now
  assert.equal(Object.values(w).filter(x => x === 2).length, 1);    // Bala takes one
  assert.equal(Object.values(w).filter(x => x === 9).length, 1);    // the lead only when everyone else is busy
  assert.equal(Object.values(w).filter(x => x === null).length, 1); // nobody free: Support needed on the page
  assert.equal(r.notes.length, 1); assert.match(r.notes[0], /Nobody Here/);
});
test('assign page: free people only, Support needed option, Reassign button; SQL marks Support needed', () => {
  assert.match(html, /var opt = people\.filter\(function \(p\) \{ return String\(p\.id\) === pk \|\| String\(p\.id\) === cur \|\| avail\(p, c\); \}\);/);
  assert.match(html, /<option value="support"/);
  assert.match(html, /id="s_re"[^>]*>⇄ Reassign<\/button>/);
  assert.match(html, /rpc\("cp_support_needed", \{ p_date: ASG\.date, p_ids: sup, p_team: team \}\)/);
  assert.match(SQL, /create or replace function public\.cp_support_needed\(p_date date, p_ids bigint\[\], p_team text\)/);
  assert.match(SQL, /lbl := t \|\| ' Team · Support needed';/);
  // the placeholder stays in the team's "to assign" list
  assert.equal(CORE.teamOf('HYD Team · Support needed', ['Pradeep Anna', 'HYD']), 'HYD');
  assert.equal(CORE.teamOf('Pradeep Anna Team · Support needed', ['Pradeep Anna', 'HYD']), 'Pradeep Anna');
});

test('Copy Tool Drive list: the pasted order is kept, every call gets its Tool Drive now, left-out calls follow', () => {
  const mem = [{ id: 1, name: 'Arun', team: 'HYD', isCallPilot: true }, { id: 2, name: 'Bala', team: 'HYD', isCallPilot: true }];
  const calls = [
    { id: 11, candidate: 'Zara Sample', location: 'UK', time: '19:45', status: 'Scheduled', toolDriveMemberId: 1 },
    { id: 12, candidate: 'Amit Example', time: '20:00', status: 'Scheduled', toolDriveMemberId: 2 },
    { id: 13, candidate: 'Mona Test', time: '00:30', status: 'Scheduled', toolDriveMemberId: null, toolDrive: 'HYD Team · Support needed' },
    { id: 14, candidate: 'Late Person', time: '21:15', status: 'Scheduled', toolDriveMemberId: 2 },
  ];
  const tdOf = c => c.toolDriveMemberId ? mem.find(m => m.id === c.toolDriveMemberId).name : c.toolDrive ? 'Support needed' : '';
  const txt = 'Zara Sample (UK) - 7:45 (Bala)\nMona Test - 12:30 (1st interview)\nAmit Example - 8:00\nNot A Call - 9:00';
  const r = CORE.tdListCopy(txt, calls, mem, tdOf);
  assert.deepEqual(r.lines, [
    'Zara Sample (UK) - 7:45 (Arun)',                     // the old tag is replaced by the Tool Drive now
    'Mona Test - 12:30 (1st interview) (Support needed)', // order of the list kept, not by time
    'Amit Example - 8:00 (Bala)',
    'Not A Call - 9:00',                                  // no call: left as it was
  ]);
  assert.deepEqual(Object.keys(r.used).sort(), ['11', '12', '13']);
  assert.equal(CORE.tdLine(calls[3], 'Bala'), 'Late Person - 9:15 (Bala)');
  assert.equal(CORE.tdLine(calls[0], 'Arun'), 'Zara Sample (UK) - 7:45 (Arun)');
  // the "Copy all calls" and "Copy Tool Drive list" buttons were removed from Assign Interviews
  assert.doesNotMatch(html, /id="s_tdcopy"|id="s_copy"/);
});
