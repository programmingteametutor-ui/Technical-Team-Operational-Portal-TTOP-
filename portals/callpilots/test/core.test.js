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


/* ---------- names (made-up) ---------- */
test('names: same person despite initials, short forms and small slips; different people stay apart', () => {
  for (const [a, b] of [['Meera B', 'Meera Bhaskaran'], ['Rahul Vernon D', 'Rahul Vernon Dsouza'], ['Latha devi kunduru', 'Latha Devi Kundurru'],
    ['Ammita Rao', 'Amita Rao'], ['Vikram Reddy', 'Vikram Reddy Choudary'], ['Sita Ram', 'Ram Sita']]) assert.ok(CORE.sameName(a, b), a + ' = ' + b);
  for (const [a, b] of [['Kiran Kumar Gopalan', 'Kiran Kumar Nagaraju'], ['Anita Rao', 'Anand Kumar'], ['Sai Nag Pilla', 'Sai Dilip Kumar']])
    assert.ok(!CORE.sameName(a, b), a + ' != ' + b);
});
test('a new role is only flagged, never held (decision 25 Nov 2026)', () => {
  const R = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'supabase', 'migrations', '20261125000002_callpilots_roles.sql'), 'utf8');
  assert.match(R, /create or replace function public\.cp_import_interviews\(/);
  assert.doesNotMatch(R, /kind := 'newrole'/);
  assert.match(R, /'newRole', v_newrole/);
  assert.doesNotMatch(html, /review_new_role/);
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

test('Add Interviews is only in the Coordinator portal', () => {
  assert.doesNotMatch(html, /href="#add"|pAdd|cp_import_interviews|cp_apply_tool_drive_list|parseDocList/);
  assert.doesNotMatch(html, /\["add", /);
});

/* ---------- Copy calls (Assign Interviews, 2026-12-14) ---------- */
test('Copy calls: one line per call in the WhatsApp format, a tab, then the Tool Drive (Cancelled for a cancelled call)', () => {
  const c = (o) => Object.assign({ client: 'Initech', role: 'Data Analyst', round: 'Round 1', duration: 30, status: 'Scheduled' }, o);
  const t = CORE.callsText([
    { c: c({ candidate: 'Tara Testa', location: 'United Kingdom', time: '23:30', round: 'Round 3' }), td: 'Pia Poc' },
    { c: c({ candidate: 'Omar Sample', time: '18:30', duration: 45 }), td: 'Ned Driver' },
    { c: c({ candidate: 'Lee Mock', location: 'UK', time: '19:30', type: 'Phone call', client: 'Globex' }), td: 'Pia Poc' },
    { c: c({ candidate: 'Nia Demo', time: '22:00', status: 'Cancelled', duration: 10 }), td: 'Pia Poc' },
    { c: c({ candidate: 'Sam Demo', time: '00:00', duration: 15 }), td: 'Ned Driver' }]).split('\n');
  assert.deepEqual(t, [
    'Omar Sample – Interview – Initech - Data Analyst – 6:30 PM IST – Duration: 45 Mins (1st Round)\tNed Driver',
    'Lee Mock (UK) – Call – Phn call - Globex - Data Analyst – 7:30 PM IST – Duration: 30 Mins (1st Round)\tPia Poc',
    'Nia Demo – Interview – Initech - Data Analyst – 10:00 PM IST – Duration: 10 Mins (1st Round)\tCancelled',
    'Tara Testa (UK) – Interview – Initech - Data Analyst – 11:30 PM IST – Duration: 30 Mins (3rd Round)\tPia Poc',
    'Sam Demo – Interview – Initech - Data Analyst – 12:00 AM IST – Duration: 15 Mins (1st Round)\tNed Driver']);   // after midnight comes last
  assert.equal(CORE.roundLabel('Round 2'), '2nd Round'); assert.equal(CORE.roundLabel('Round 11'), '11th Round');
  assert.ok(html.includes('📋 Copy calls') && html.includes('copyText(C.callsText(ALL.map('));
});

/* ---------- alert cards for the Call Pilots coordinator (2026-12-14) ---------- */
test('alert cards: open after the service worker on every load; only for alert_roles callpilots; Recruiter POC from the card', () => {
  assert.ok(html.includes('pushInit().then(function () { ntcOpen(); });'));
  assert.ok(html.includes('rpc("cp_alert_cards")') && html.includes('rpc("cp_set_recruiter_poc", { p_cand: id, p_member: +v })'));
  assert.ok(html.includes('scroll-snap-type:x mandatory'));
  const m = fs.readFileSync(path.join(MIG, '20261214000006_callpilots_alert_cards.sql'), 'utf8');
  assert.match(m, /if not public\.cp_alert_on\(\) then return jsonb_build_object\('on', false\)/);
  assert.match(m, /cp_set_recruiter_poc[\s\S]*?perform public\.cp_require\(\);\s+if not public\.cp_alert_on\(\) then raise exception/);
  assert.match(m, /revoke all on function public\.cp_alert_on\(\) from public, anon, authenticated/);
});

test('Assign Interviews: Swap with another call in the Tool Drive dropdown (2026-12-16)', () => {
  const h = require('fs').readFileSync(require('path').join(__dirname, '..', 'index.html'), 'utf8');
  assert.ok(h.includes('<optgroup label="⇄ Swap with another call">'));
  assert.ok(h.includes("'<option value=\"swap:' + o.id + '\"' + (clash ? \" disabled\" : \"\")"));   // a swap that would clash cannot be picked
  assert.ok(h.includes('if (s.value.indexOf("swap:") === 0) {'));
  assert.ok(h.includes('ok = avail(pb, a) && avail(pa, b); ASG.pick = keep; return !ok;'));
});

test('Assign Interviews: Workload per person with the unsaved choices (2026-12-16)', () => {
  const h = require('fs').readFileSync(require('path').join(__dirname, '..', 'index.html'), 'utf8');
  assert.ok(h.includes("'<div id=\"s_wl\">' + wlHtml() + '</div>'"));
  assert.ok(h.includes('var wl = document.getElementById("s_wl"); if (wl) wl.innerHTML = wlHtml();'));   // updates on every dropdown change
  assert.ok(h.includes('return liveC(x) && holder(x) === p.id;'));                                          // counts the choices not saved yet
  assert.ok(h.includes('return C.isNightTime(x.time);'));
});
