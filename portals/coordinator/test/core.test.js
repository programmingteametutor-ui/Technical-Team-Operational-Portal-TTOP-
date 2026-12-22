// Unit tests for the pure helpers of the Coordinator Portal (portals/coordinator/index.html, between
// /* core:start */ and /* core:end */), plus static checks of the page and its SQL. Run: npm test
// Names below are made up.
'use strict';
const test = require('node:test'), assert = require('node:assert'), fs = require('fs'), path = require('path');
const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');
const CORE = new Function(html.slice(html.indexOf('/* core:start */'), html.indexOf('/* core:end */')) + '\nreturn CORE;')();
const MIG = path.join(__dirname, '..', '..', '..', 'supabase', 'migrations');
const SQL = fs.readFileSync(path.join(MIG, '20261209000001_coordinator.sql'), 'utf8');
// every Coordinator migration (later files redefine or add co_* functions)
const CO_FILES = fs.readdirSync(MIG).filter(f => /^2026\d{10}_coordinator.*\.sql$/.test(f)).sort().map(f => fs.readFileSync(path.join(MIG, f), 'utf8'));
const ALL_SQL = CO_FILES.join('\n');

/* ---------- names ---------- */
test('names match whatever the case, spacing and punctuation', () => {
  assert.equal(CORE.sq('Nagoor basha Shaik'), CORE.sq('Nagoor Basha  Shaik'));
  assert.equal(CORE.sq('Ravi Kumar'), CORE.sq('Ravikumar'));
  assert.equal(CORE.sq('ravi kumar.'), 'ravikumar');
  assert.equal(CORE.nameKey('Shah Kiran'), CORE.nameKey('kiran  SHAH'));
  assert.equal(CORE.cleanName('JOHN DOE'), 'John Doe');
});
test('a pasted name against the candidates: exact, probable or new', () => {
  const list = [{ id: 1, name: 'Ravi Kumar', loc: 'UK' }, { id: 2, name: 'Asha Menon', loc: 'Ireland' }, { id: 3, name: 'Old Record', loc: 'UK', merged: 9 }];
  assert.equal(CORE.findCandidate('Ravikumar', 'UK', list).exact.id, 1);
  assert.equal(CORE.findCandidate('Kumar Ravi', '', list).exact.id, 1);            // same words, any order
  const other = CORE.findCandidate('Ravikumar', 'USA', list);
  assert.equal(other.exact, null); assert.equal(other.probable[0].id, 1);         // other country: only probable
  assert.equal(CORE.findCandidate('Asha Menonn', 'Ireland', list).probable[0].id, 2);   // one letter off
  assert.equal(CORE.findCandidate('Old Record', 'UK', list).exact, null);          // merged records are not offered
  assert.deepEqual(CORE.findCandidate('Somebody New', 'UK', list), { exact: null, probable: [] });
});
test('countries', () => {
  assert.deepEqual(CORE.countryOf('LOS ANGELES, CALIF'), { k: 'us', label: 'United States' });
  assert.deepEqual(CORE.countryOf('Tampa, Florida'), { k: 'us', label: 'United States' });
  assert.deepEqual(CORE.countryOf('UNITED KINGDOM'), { k: 'uk', label: 'United Kingdom' });
  assert.deepEqual(CORE.countryOf('GERMANY'), { k: 'germany', label: 'Germany' });
  assert.deepEqual(CORE.countryOf('NOT ADDED'), { k: '', label: '' });
  assert.deepEqual(CORE.countryOf(''), { k: '', label: '' });
  assert.equal(CORE.countryKey('United Kingdom'), 'uk');
  assert.equal(CORE.countryKey('London, UK'), 'uk');
  assert.equal(CORE.countryKey('USA'), 'us');
  assert.equal(CORE.countryKey('Ireland'), 'ie');
});
test('Tool Drive person: full name, alias, or a first name only one person has', () => {
  const m = [{ id: 1, name: 'Avinash Rao' }, { id: 2, name: 'Kiran Das' }, { id: 3, name: 'Kiran Pal' }, { id: 4, name: 'Venkatesh M', alias: 'Venky' }];
  assert.equal(CORE.matchMember('avinash', m).id, 1);
  assert.equal(CORE.matchMember('Kiran', m), null);          // two people are called Kiran
  assert.equal(CORE.matchMember('Kiran Pal', m).id, 3);
  assert.equal(CORE.matchMember('venky', m).id, 4);
});

/* ---------- times ---------- */
test('times: AM/PM, and an evening list without AM/PM', () => {
  assert.deepEqual([CORE.parseTime('2:30 PM IST').time, CORE.parseTime('2:30 PM IST').nextDay], ['14:30', false]);
  assert.equal(CORE.parseTime('12:15 AM').time, '00:15');
  assert.equal(CORE.parseTime('12:15 AM').nextDay, true);
  assert.equal(CORE.parseTime('7:45').time, '19:45');                 // evening
  assert.equal(CORE.parseTime('11:00').time, '23:00');
  const late = CORE.parseTime('12:30');
  assert.deepEqual([late.time, late.nextDay], ['00:30', true]);       // after midnight: next calendar date, same list
  assert.deepEqual([CORE.parseTime('3:30').time, CORE.parseTime('3:30').nextDay], ['03:30', true]);
  assert.equal(CORE.parseTime('no time here'), null);
  assert.equal(CORE.durationOf('Duration: 30 Mins'), 30);
  assert.equal(CORE.durationOf('1 hr 30 min'), 90);
});
test('date headings', () => {
  assert.equal(CORE.headingDate("Call's for tomorrow (8th Dec)", '2026-12-07'), '2026-12-08');
  assert.equal(CORE.headingDate('January 3', '2026-12-30'), '2027-01-03');
  assert.equal(CORE.monthHeading('Nov 2026'), '2026-11');
  assert.equal(CORE.monthHeading('Closers - November 2026'), '2026-11');
});

/* ---------- pasted lists ---------- */
const DETAILS = [
  "Call's for tomorrow (8th Dec)",
  'Tara Singh (Ireland) – Interview – Auralia - (Salesforce Marketing Analyst) – 2:30 PM IST – Duration: 30 Mins (1st Round)',
  'Omar Khan (UK) – Phone Interview – Globex Ltd – Data Engineer – 9:00 PM IST – Duration: 60 Mins (2nd Round) (Candidate 1st Interview)',
  'Omar Khan (UK) – Interview – Initech – (QA Lead) – 11:30 PM IST – Duration: 45 Mins (Final Round)',
  'Lena Ortiz (USA) – Interview – Umbrella – (SRE) – 12:30 AM IST – Duration: 1 hr (3rd Round)'
].join('\n');
const TOOLDRIVE = [
  'HYD Team',
  '1. Tara Singh (Ireland) - 2:30 (Avinash)',
  '2. *Omar Khan (UK) - 9:00 (*Candidate 1st Interview*) (Kiran Pal)*',
  'Pradeep Anna Team',
  'Omar Khan (UK) - 11:30',
  'Lena Ortiz (USA) - 12:30 (Venky)',
  'Nobody Listed (UK) - 7:45'
].join('\n');
test('interview details: candidate, country, type, client, role, time, duration, round, flags', () => {
  const p = CORE.parseDetails(DETAILS, { today: '2026-12-07' });
  assert.equal(p.rows.length, 4);
  const [a, b, c, d] = p.rows;
  assert.deepEqual([a.name, a.country, a.callType, a.client, a.role, a.time, a.dur, a.round, a.date],
    ['Tara Singh', 'Ireland', 'Interview', 'Auralia', 'Salesforce Marketing Analyst', '14:30', 30, 'Round 1', '2026-12-08']);
  assert.deepEqual([b.callType, b.client, b.role, b.round, b.flags], ['Phone Interview', 'Globex Ltd', 'Data Engineer', 'Round 2', ['first_interview']]);
  assert.deepEqual([c.client, c.role, c.round, c.time], ['Initech', 'QA Lead', 'Final', '23:30']);
  assert.deepEqual([d.time, d.nextDay, d.dur, d.round], ['00:30', true, 60, 'Round 3']);
});
test('Tool Drive list: team headings, (Name) is the person, (*Candidate 1st Interview*) is a flag', () => {
  const p = CORE.parseToolDrive(TOOLDRIVE, { today: '2026-12-07', date: '2026-12-08' });
  assert.deepEqual(p.teams, ['HYD', 'Pradeep Anna']);
  assert.equal(p.rows.length, 5);
  assert.deepEqual([p.rows[0].team, p.rows[0].name, p.rows[0].time, p.rows[0].guessed, p.rows[0].tdName], ['HYD', 'Tara Singh', '02:30', true, 'Avinash']);   // no AM/PM: read as after midnight, matched to 2:30 PM below
  assert.deepEqual([p.rows[1].name, p.rows[1].flags, p.rows[1].tdName], ['Omar Khan', ['first_interview'], 'Kiran Pal']);
  assert.deepEqual([p.rows[3].team, p.rows[3].time, p.rows[3].nextDay], ['Pradeep Anna', '00:30', true]);
  assert.equal(p.rows[4].tdName, '');                          // no tag: unassigned
});
test('both lists together: one row per call; missing details, two teams and unlisted calls are flagged', () => {
  const D = CORE.parseDetails(DETAILS, { today: '2026-12-07' }).rows, T = CORE.parseToolDrive(TOOLDRIVE, { today: '2026-12-07', date: '2026-12-08' }).rows;
  const R = CORE.mergeLists(D, T);
  assert.equal(R.length, 5);
  const tara = R.find(r => r.name === 'Tara Singh');
  assert.deepEqual([tara.client, tara.round, tara.team, tara.tdName, tara.issues], ['Auralia', 'Round 1', 'HYD', 'Avinash', []]);
  const omar = R.filter(r => r.name === 'Omar Khan');
  assert.equal(omar.length, 2);                                 // two calls on one day: two rows, not a duplicate
  assert.deepEqual(omar.map(r => r.client).sort(), ['Globex Ltd', 'Initech']);
  assert.ok(omar.every(r => !r.issues.includes('listed under two teams')));   // two calls at different times: not a two-team clash
  assert.deepEqual(R.find(r => r.name === 'Nobody Listed').issues, ['details missing']);
});
test('closers: month heading, tab or spaced columns, client (parent company), salary parsed or flagged', () => {
  const p = CORE.parseClosers([
    'Nov 2026',
    'Candidate\tRole\tClient\tSalary',
    'Jane Roe\tData Analyst\thealthspan (Orkla ASA)\t£51,680 per year',
    'Max Poe    Java Developer    Initech    $32.18 /Hr',
    'Ann Lee\tSRE\tUmbrella\tUmbrella Corp'
  ].join('\n'));
  assert.equal(p.month, '2026-11');
  assert.equal(p.rows.length, 3);
  assert.deepEqual([p.rows[0].name, p.rows[0].client, p.rows[0].parent, p.rows[0].salary.amount, p.rows[0].salary.currency, p.rows[0].salary.unit],
    ['Jane Roe', 'healthspan', 'Orkla ASA', 51680, 'GBP', 'year']);
  assert.deepEqual([p.rows[1].role, p.rows[1].client, p.rows[1].salary.amount, p.rows[1].salary.unit], ['Java Developer', 'Initech', 32.18, 'hour']);
  assert.equal(p.rows[2].salary.ok, false);                     // a company name in the salary column: flagged, not rejected
});
test('salaries', () => {
  const s = CORE.parseSalary;
  assert.deepEqual([s('$86,299.20/annually.').amount, s('$86,299.20/annually.').unit, s('$86,299.20/annually.').currency], [86299.2, 'year', 'USD']);
  assert.deepEqual([s('£32,000 per annum').amount, s('£32,000 per annum').ok], [32000, true]);
  assert.equal(s('45k GBP p.a.').amount, 45000);
  assert.equal(s('£40,000').problem, 'per year or per hour?');
  assert.equal(s('').ok, false);
});
test('money, months and CSV', () => {
  assert.equal(CORE.inr(123456), '₹1,23,456');
  assert.equal(CORE.monthEnd('2026-02'), '2026-02-28');
  assert.equal(CORE.monthEnd('2026-12-01'), '2026-12-31');
  assert.equal(CORE.csv([['a', 'b,c'], ['x"y', 1]]), 'a,"b,c"\r\n"x""y",1');
  assert.equal(CORE.rankOf('Final'), 99);
  assert.equal(CORE.roundOf('Duration: 30 Mins (2nd Round)'), 'Round 2');
});

/* ---------- page and SQL ---------- */
test('the page reads and writes only through the co_* functions', () => {
  const calls = [...html.matchAll(/rpc\("([a-z_]+)"/g)].map(m => m[1]);
  assert.ok(calls.length > 10);
  calls.forEach(f => { assert.match(f, /^co_/); assert.match(ALL_SQL, new RegExp('function public\\.' + f + '\\(')); });
  assert.doesNotMatch(html, /\.from\(["']/);                   // no direct table access
});
test('every co_* function checks Coordinator access and is not open to anon', () => {
  // helpers with no data of their own (names, dates, access itself)
  const open = ['co_role', 'co_require', 'co_today', 'co_actor', 'co_sq', 'co_loc', 'co_month_locked', 'co_client_id', 'co_audit_row', 'co_missing_rounds',
    'co_start', 'co_recruiter_ok', 'co_words', 'co_lev', 'co_name_slip', 'co_name_fits', 'co_words_in', 'co_words_cover'];
  CO_FILES.forEach(F => {
    const fns = [...F.matchAll(/create or replace function public\.(co_[a-z_]+)\(/g)].map(m => m[1]);
    fns.filter(f => !open.includes(f)).forEach(f => {
      const body = F.slice(F.indexOf('function public.' + f + '('), F.indexOf('$$;', F.indexOf('function public.' + f + '(')));
      assert.match(body, /co_require\(\)/, f + ' must call co_require()');
    });
  });
  assert.match(SQL, /revoke all on function public\.%s from public, anon/);
});
test('incentive rules: Backfilled earns nothing, no 500 from the placing round, POC once, closed months locked', () => {
  assert.match(SQL, /not coalesce\(i\.backfilled, false\) and not coalesce\(p\.backfilled, false\)/);
  assert.match(SQL, /k\.round_placed = p\.round/);
  assert.match(SQL, /order by z\.pick desc, z\.d asc nulls last/);
  assert.match(SQL, /create trigger t_inc_zlock before insert or update or delete on public\.incentives/);
  assert.match(SQL, /apply_changes constant boolean := false/);              // existing data: preview first
});

test('names written another way join up when the time is the same', () => {
  assert.ok(CORE.nameScore('Sushmitha B', 'Sushmitha Basavaraju'));
  assert.ok(CORE.nameScore('Raghu vardhan', 'Raghuvardhan Katipelly'));
  assert.ok(CORE.nameScore('Sai Manoj Addala', 'Saimanoj Kumar Addala'));
  assert.ok(CORE.nameScore('Sandeep Joel Bethi', 'Joel Sandeep Bethi'));
  assert.ok(CORE.nameScore('Ammulya lakkireddy', 'Amulya Lakkireddy'));
  assert.ok(CORE.nameScore('Kathyayani devi jonakutti', 'Kathyayani Devi Jonnakuti'));
  assert.ok(CORE.nameScore('Anada Venkata Krishna Tanala', 'Ananda Venkata Sai Krishna Tanala'));
  assert.equal(CORE.nameScore('Priya Raman', 'Priyanka Nair'), 0);
  assert.equal(CORE.nameScore('Ravi Teja', 'Ravi Kumar'), 0);
  const D = CORE.parseDetails([
    'Calls for Dec 09',
    'Meena R (UK) – Interview – Acme Ltd – Analyst – 6:30 PM IST – Duration: 30 Mins (1st Round)',
    'Tarun vardhan – Interview – Globex – Data Analyst – 10:00 PM IST – Duration: 60 Mins (2nd Round)',
    'Tarun Rao – Interview – Initech – Tester – 10:00 PM IST – Duration: 30 Mins (1st Round)'].join('\n'), { today: '2026-12-08' }).rows;
  const T = CORE.parseToolDrive(['*HYD Team*', 'Meena Rajan (UK) - 6:30', 'Tarunvardhan Pala - 10:00 (*Kiran*)', 'Tarun Rao Kola - 10:00',
    '@Arjun Dev Anna', 'Late Person - 1:00', 'Other Person - 1:30 (@Nila Bose )'].join('\n'), { today: '2026-12-08', date: '2026-12-09' }).rows;
  const R = CORE.mergeLists(D, T);
  const by = n => R.find(r => r.name === n);
  assert.equal(by('Meena Rajan').client, 'Acme Ltd');                          // saved under the Tool Drive name
  assert.ok(by('Meena Rajan').issues.some(x => /name differs/.test(x)));
  assert.equal(by('Tarunvardhan Pala').client, 'Globex');
  assert.equal(by('Tarun Rao Kola').client, 'Initech');
  assert.ok(R.every(r => !r.issues.includes('details missing') || /Person/.test(r.name)));
  assert.equal(T.find(t => t.name === 'Late Person').tdName, 'Arjun Dev');      // "@Name Anna" heading = the person below
  assert.equal(T.find(t => t.name === 'Other Person').tdName, 'Nila Bose');     // "(@Name )" = the person
});

test('details lines: dashes without spaces, and "Final / Technical interview" is not the client', () => {
  const P = t => CORE.parseDetails(t, { today: '2026-12-08' }).rows[0];
  const a = P('Ravi Teja - (UK)-Interview –Acme Ltd-(Controls Engineer)(Waiting for Invite)(1st round)');
  assert.deepEqual([a.name, a.country, a.client, a.role, a.round], ['Ravi Teja', 'UK', 'Acme Ltd', 'Controls Engineer', 'Round 1']);
  assert.equal(P('Meena Rao (UK) – Interview – Final Interview - Globex Ltd - MI Analyst – 7:00 PM IST – Duration: 60 Mins (3rd Round)').client, 'Globex Ltd');
  assert.equal(P('Tarun Kola – Interview – Technical interview - Initech - Software Engineer – 11:30 PM IST – Duration: 60 Mins (1st Round)').client, 'Initech');
  const b = P('Asha Menon(ref) - Interview - Acme Homes -Resident service manager - 8:00 PM IST(30 mins)(1st round)');
  assert.deepEqual([b.client, b.role], ['Acme Homes', 'Resident service manager']);
});

test('Tool Drive person written another way', () => {
  const M = [{ id: 1, name: 'Bharat Kumar' }, { id: 2, name: 'Kartik Rao' }, { id: 3, name: 'Gopal V' }, { id: 4, name: 'Naresh P' }, { id: 5, name: 'Nalesh Q' }];
  assert.equal(CORE.matchMember('Bharath', M).id, 1);
  assert.equal(CORE.matchMember('Karthik', M).id, 2);
  assert.equal(CORE.matchMember('Bharath Kumar', M).id, 1);
  assert.equal(CORE.matchMember('Gopal', M).id, 3);
  assert.equal(CORE.matchMember('Naresh', M).id, 4);               // exact first name wins
  assert.equal(CORE.matchMember('Naesh', M), null);                // two people fit: not guessed
  assert.equal(CORE.matchMember('Suresh', M), null);
});


/* ---------- Send to Google Sheet (InterviewBot 2026 block) ---------- */
test('sheet block: details lines as pasted in B, the Pradeep Anna Tool Drive list in D, its call in E, the person in F', () => {
  const det = [
    "Call's for tomorrow (8th Dec)",
    '',
    '1.\tTara Singh (UK) – Interview – Auralia - Data Analyst – 2:45 PM IST – Duration: 20 Mins (1st Round)',
    '2.\tOmar Khan – Interview – Globex - QA Lead – 8:30 PM IST – Duration: 30 Mins (2nd Round) (Rescheduled from dec 3)',
    'Lena Ortiz (UK) -- Interview -- Initech -- Analyst -- waiting for invite',
    'Zed Quinn – Interview – Hooli – 12:30 AM IST – Duration: 60 Mins (1st Round)',
  ].join('\n');
  const td = ['*HYD Team*', 'Tara Singh (UK) - 2:45 (Anil)', '', '*Pradeep Anna Team*', 'Zed Quinn - 12:30 (Bala)', 'Omar Khan - 8:30 (*Candidate 1st Interview*)', 'Nobody Here - 9:00 (Chitra)'].join('\n');
  const S = CORE.sheetBlock(det, td, { today: '2026-12-07', date: '2026-12-07' });
  assert.equal(S.date, '2026-12-08'); assert.equal(S.title, '12/8/2026 Tuesday');
  assert.equal(S.details, 4); assert.equal(S.toolDrive, 3); assert.equal(S.noMatch, 1); assert.equal(S.team, 'Pradeep Anna');
  assert.deepEqual(S.rows, [
    ['1', 'Tara Singh (UK) – Interview – Auralia - Data Analyst – 2:45 PM IST – Duration: 20 Mins (1st Round)', '', 'Zed Quinn - 12:30 (Bala)', 'Zed Quinn – Interview – Hooli – 12:30 AM IST – Duration: 60 Mins (1st Round)', 'Bala'],
    ['2', 'Omar Khan – Interview – Globex - QA Lead – 8:30 PM IST – Duration: 30 Mins (2nd Round) (Rescheduled from dec 3)', '', 'Omar Khan - 8:30 (*Candidate 1st Interview*)', 'Omar Khan – Interview – Globex - QA Lead – 8:30 PM IST – Duration: 30 Mins (2nd Round) (Rescheduled from dec 3)', ''],
    ['3', 'Lena Ortiz (UK) -- Interview -- Initech -- Analyst -- waiting for invite', '', 'Nobody Here - 9:00 (Chitra)', '', 'Chitra'],
    ['4', 'Zed Quinn – Interview – Hooli – 12:30 AM IST – Duration: 60 Mins (1st Round)', '', '', '', ''],
  ]);
  // a Tool Drive list without team headings goes in whole; more list lines than details lines get rows of their own
  const S2 = CORE.sheetBlock('Tara Singh (UK) – Interview – Auralia – 2:45 PM IST – Duration: 20 Mins (1st Round)', 'Tara Singh - 2:45 (Anil)\nOmar Khan - 8:30 (Bala)', { today: '2026-12-07', date: '2026-12-09' });
  assert.equal(S2.title, '12/9/2026 Wednesday');
  assert.deepEqual(S2.rows.map(r => [r[0], r[3], r[5]]), [['1', 'Tara Singh - 2:45 (Anil)', 'Anil'], ['', 'Omar Khan - 8:30 (Bala)', 'Bala']]);
});

test('no Copy calls button on the day list (removed)', () => {
  assert.doesNotMatch(html, /id="d_copy"|Copy calls/);
});

test('a second list of the same day adds to the first; the day keeps only the calls the Coordinator added (2026-12-22)', () => {
  assert.match(html, /rpc\("co_keep_list_day", \{ p_date: day, p_keep: keep, p_apply: true \}\)/);
  assert.ok(html.includes("not added by the Coordinator were moved to Date Pending"));
  assert.ok(!html.includes('id="o_move"'));                                          // no "Move these to Date Pending"
  assert.ok(html.includes("call(s) already added, skipped:"));
  assert.ok(html.includes('They are added to the calls already saved for '));
  const sql = require('fs').readFileSync(require('path').join(__dirname, '../../../supabase/migrations/20261222000001_coordinator_lists_add.sql'), 'utf8');
  assert.ok(sql.includes('from jsonb_array_elements(old || add_)'));                 // the Tool Drive list keeps the earlier lines
  const own = require('fs').readFileSync(require('path').join(__dirname, '../../../supabase/migrations/20261222000002_coordinator_keeps_own.sql'), 'utf8');
  assert.ok(own.includes('add column if not exists co_added boolean not null default false'));
  assert.ok(own.includes("and not x.co_added and not coalesce(x.backfilled, false) and not coalesce(x.onsite, false)"));   // only calls not added by the Coordinator move
  assert.ok(own.includes('perform public.co_require();'));
  assert.ok(own.includes("exception when unique_violation then"));
});

test('every script of the page parses', () => {
  const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]);
  assert.ok(scripts.length >= 1);
  scripts.forEach(s => assert.doesNotThrow(() => new Function(s)));
});

test('S.No column on every table, in the Coordinator and Call Pilots pages', () => {
  const cp = require('fs').readFileSync(require('path').join(__dirname, '../../callpilots/index.html'), 'utf8');
  for (const page of [html, cp]) {
    assert.match(page, /th\.className = "sno"; th\.textContent = "S\.No"/);
    assert.match(page, /new MutationObserver\(sno\)/);
  }
  assert.match(html, /<table class="nosno" style="font-size:12px"><thead><tr><th>A<\/th>/);   // the sheet preview keeps its own A numbers
});

test('the day follows its Tool Drive list as pasted (Coordinator and Call Pilots)', () => {
  const cp = require('fs').readFileSync(require('path').join(__dirname, '../../callpilots/index.html'), 'utf8');
  const CP = new Function(cp.slice(cp.indexOf('/* core:start */'), cp.indexOf('/* core:end */')) + '\nreturn CORE;')();
  const lists = [{ day: '2026-12-11', lines: [{ n: 1, team: 'Hyd', text: 'Zed Quinn - 9:00 (Bala)', id: 3 }, { n: 2, team: 'Hyd', text: 'Nobody Saved - 8:00 (Anil)', id: null }, { n: 3, team: 'Pradeep Anna', text: 'Tara Singh - 7:00 (Chitra)', id: 1 }] }];
  const calls = () => [{ id: 1, date: '2026-12-11', time: '19:00' }, { id: 2, date: '2026-12-11', time: '20:00' }, { id: 3, date: '2026-12-11', time: '21:00' }, { id: 4, date: '2026-12-12', time: '19:00' }];
  for (const C of [CORE, CP]) {
    const o = C.listOrder(calls(), lists);
    assert.deepEqual(o.map(z => z.x.id), [3, 1, 2, 4]);   // list order first, then the calls not on the list, days kept apart
    assert.equal(o[0].x.list.text, 'Zed Quinn - 9:00 (Bala)'); assert.equal(o[2].x.list, null);
    const f = C.listOrder(calls(), lists, true);
    assert.deepEqual(f.map(z => z.x ? z.x.id : 'line ' + z.l.n), [3, 'line 2', 1, 2, 4]);
    assert.deepEqual(C.listOrder([], lists, true).map(z => z.l.n), [1, 2, 3]);   // a day with only its list
  }
  assert.match(html, /rpc\("co_save_td_list", \{ p_day: day, p_lines:/);
  assert.match(html, /rpc\("co_td_lists"/);
  assert.match(cp, /rpc\("cp_td_lists"/);
  assert.match(cp, /<div class="call has-tdl" /); assert.match(cp, /'\$1<div class="tdl"/);
});

test('the Tool Drive list format is for team admins and coordinators only, not handlers or the super admin', () => {
  const cp = require('fs').readFileSync(require('path').join(__dirname, '../../callpilots/index.html'), 'utf8');
  assert.match(cp, /var useList = ME\.isAdmin && !ME\.isSuper;/);
  assert.match(cp, /useList \? rpc\("cp_td_lists"/);
  assert.match(html, /ME\.isSuper \? Promise\.resolve\(\[\]\) : rpc\("co_td_lists"/);
  assert.match(html, /if \(!useList\) return ivRow\(o\.x, to > ST\.idate\);/);
});

test('Call Pilots Calls: search by candidate or client', () => {
  const cp = require('fs').readFileSync(require('path').join(__dirname, '../../callpilots/index.html'), 'utf8');
  assert.match(cp, /id="c_q" placeholder="Search candidate or client"/);
  assert.match(cp, /data-s="' \+ esc\(C\.nm\(\[c\.candidate, c\.client\]\.join\(" "\)\)\)/);
  assert.match(cp, /\.call\[hidden\],\.calls\[hidden\],\.grp\[hidden\]\{display:none\}/);
});

test('list day (2026-12-12): the same call already in TTOP that day is updated, never added again; off-list calls leave the Date Pending list', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'supabase', 'migrations', '20261209000014_coordinator_same_call.sql'), 'utf8');
  assert.match(sql, /x\.candidate_id = cid and x\.client_id = clid and x\.round = rd and x\.interview_date = dt\s+and x\.interview_status in \('Scheduled', 'Completed'\)/);
  assert.match(sql, /update interviews set interview_time = tm, interview_status = st,/);
  assert.equal((sql.match(/where u <> 'off_list'/g) || []).length, 2);               // named again: the off_list flag goes
  assert.equal((sql.match(/not \('off_list' = any\(coalesce\(x\.co_flags, '\{\}'::text\[\]\)\)\)/g) || []).length, 2);   // Date Pending list and alerts
});

/* ---------- 2026-12-12: candidates from Excel, Assessments page (adding and updating only here) ---------- */
test('Excel candidates: TTOP sheet columns, POCs matched, dates read, repeats and blanks left out', () => {
  const members = [{ id: 1, name: 'Gopi Krishna', poc: true }, { id: 2, name: 'Hari Rec', team: 'HYD' }, { id: 3, name: 'Not Poc' }];
  const r = CORE.candRows([
    { 'Candidate Name': 'JANE DOE', 'Email ID': 'Jane@Example.com', 'Phone Number': '+1 555 123 4567', Location: 'United States', Experience: '3.0', 'Assigned To': 'Kranthi', 'Technical POC': 'gopi', 'Recruiter POC': 'Hari Rec', 'Active Status': 'Inactive', 'Date of Joining': '7/18/2026', 'Visa End Date': 'N/A', 'Priority Student': 'Yes' },
    { 'Candidate Name': 'Doe Jane', 'Email ID': '' },                      // same name, any word order: repeated
    { 'Candidate Name': 'Sam Roe', 'Technical POC': 'Not Poc', 'Date of Joining': 'soon' },
    { 'Candidate Name': '', 'Email ID': 'x@y.com' },
    { 'Candidate Name': '', 'Email ID': '' }], members, members.filter(m => m.team));
  assert.equal(r.rows.length, 4);                                            // the empty row is dropped
  assert.deepEqual(r.rows[0].send, { name: 'Jane Doe', email: 'jane@example.com', phone: '+1 555 123 4567', location: 'United States', experience: '3',
    marketing_poc: 'Kranthi', date_of_joining: '2026-07-18', active: 'false', technical_poc_id: '1', recruiter_poc_id: '2' });
  assert.match(r.rows[1].skip, /Repeated in the file \(row 2\)/);
  assert.deepEqual(r.rows[2].send, { name: 'Sam Roe' });
  assert.equal(r.rows[2].notes.length, 2);                                   // a POC who is not a Technical POC, a date that is not a date
  assert.equal(r.rows[3].skip, 'No name');
  assert.match(CORE.candRows([{ Email: 'a@b.c' }], [], []).error, /Candidate Name/);
  assert.equal(CORE.xlDate('2026-03-04'), '2026-03-04'); assert.equal(CORE.xlDate('18/7/26'), '2026-07-18'); assert.equal(CORE.xlDate('46000'), '2025-12-09');
});
test('Excel import and Assessments: preview first, never a duplicate, Coordinator access only', () => {
  const sql = fs.readFileSync(path.join(MIG, '20261209000015_coordinator_import_assessments.sql'), 'utf8');
  const fn = n => { const i = sql.indexOf('function public.' + n + '('); assert.ok(i >= 0, n); return sql.slice(i, sql.indexOf('end $$', i)); };
  const imp = fn('co_import_candidates');
  assert.match(imp, /perform public\.co_require\(\)/);
  assert.match(imp, /lower\(btrim\(m\.email\)\) = lower\(v ->> 'email'\)/);                   // the same person: email,
  assert.match(imp, /public\.phone_key\(m\.phone\) = public\.phone_key\(v ->> 'phone'\)/);       // phone
  assert.match(imp, /public\.name_key\(m\.name\) = public\.name_key\(nm\)/);                     // or name (any word order)
  assert.match(imp, /Fits more than one candidate/);                                             // never guessed
  assert.match(imp, /if k <> 'name' and v \? k/);                                                // the name of a record is never changed
  assert.match(imp, /if not p_dry then/);                                                        // the preview saves nothing
  assert.match(fn('co_save_assessment'), /This assessment is already in the portal/);
  assert.match(fn('co_delete_assessment'), /is linked to this assessment/);
  assert.match(html, /<button id="c_imp">⬆ Import Excel<\/button>/);
  assert.match(html, /\["assessments", "📝", "Assessments"\]/);
  assert.match(html, /return importRows\(send\.map\(function \(r\) \{ return r\.send; \}\), true,/);                    // the preview first (in batches, 2026-12-22)
  assert.match(html, /r\.on = \(r\.res\.act === "update"\) \|\| \(r\.res\.act === "add" && !\(r\.res\.probable \|\| \[\]\)\.length\)/);  // a maybe-duplicate is not added unless ticked
});
test('TTOP and Call Pilots: no adding or editing of candidates and assessments; interviews keep their candidate and round', () => {
  const ttop = fs.readFileSync(path.join(__dirname, '..', '..', 'ttop', 'index.html'), 'utf8');
  const cp = fs.readFileSync(path.join(__dirname, '..', '..', 'callpilots', 'index.html'), 'utf8');
  ['+ Add Candidate', 'Edit candidate', 'Import from Excel', '+ Add Assessment', 'Import (Text / Excel)', 'Merge with…', 'Upload file', 'Delete selected', "['Find duplicates'"].forEach(x => assert.ok(!ttop.includes(x), x));
  assert.match(ttop, /<select id="e_round" disabled/);                                          // round fixed in Edit interview
  assert.ok(!/onclick="idl\(/.test(ttop));                                                       // no Delete interview
  assert.match(ttop, /const CO_ONLY=\['candidates','assessments','interviews'\]/);              // left out of "Upload Excel to database"
  assert.ok(!cp.includes('data-a="delete"') && !cp.includes('put("candidate"'));
  assert.match(ttop, /\['sync','Doc Sync',1\]/);                                                 // the Doc sync page for admins
  assert.match(ttop, /fetch\('\/api\/sync-doc'\+\(dry\?'\?dry=1':''\)/);
});

test('merge (2026-12-13): an incentive step with no person on one copy does not block, paid ones still do', () => {
  const m = fs.readFileSync(path.join(MIG, '20261209000016_coordinator_merge_nobody.sql'), 'utf8');
  assert.match(m, /perform public\.co_require\(\);/);
  assert.match(m, /in \('', 'record missing'\)/);
  assert.match(m, /r\.ast = 'Pending' and coalesce\(r\.aap, ''\) <> 'Pending Approval' and r\.arv is null\s+and r\.bst = 'Pending'/);
  assert.match(m, /'nobody', true/);
  assert.match(m, /blk := blk \|\| jsonb_build_array\(jsonb_build_object\('kind', 'incentive'/);   // different people still block
  assert.match(html, /x\.nobody/);
});

test('incentives (2026-12-13): a Backfilled round with a Tool Drive person pays the step into the next round', () => {
  const m = fs.readFileSync(path.join(MIG, '20261213000001_incentive_backfilled_person.sql'), 'utf8');
  assert.match(m, /create or replace function public\.generate_incentives/);
  assert.match(m, /if k > p\.round_rank then\s+select x\.\* into bx from interviews x/);     // a Backfilled round in between
  assert.match(m, /if not found then\s+select \* into p from interviews x[\s\S]*?coalesce\(x\.backfilled, false\)/);   // only Backfilled earlier rounds
  assert.match(m, /tool_drive_member_id is not null or coalesce\(btrim\(x\.tool_drive\), ''\) <> ''/);   // no person -> "Record missing"
  assert.match(m, /apply_changes constant boolean := true/);
  assert.ok(!/for r in select \* from closers loop/.test(m));                                     // placement is not recalculated
  assert.ok(!html.includes('no incentive'));
});

test('alert cards (2026-12-14): open on every load, Technical POC dropdown with counts, Got it remembered', () => {
  assert.ok(html.includes('pushInit().then(function () { ntcOpen(false); });'));   // on load, after the service worker
  assert.ok(html.includes('id="nav_push">🔔 Phone alerts</a>') && html.includes('rpc("co_push_subscribe", {') && html.includes('if (pushAsk()) L.push('));
  assert.ok(html.includes('rpc("co_alert_cards")') && html.includes('rpc("co_assign_poc", { p_cand: id, p_poc: +v })'));
  assert.ok(html.includes('scroll-snap-type:x mandatory'));
  assert.ok(html.includes("' (' + p.n + ' candidate' + (p.n == 1 ? '' : 's') + ')"));
  const m = fs.readFileSync(path.join(MIG, '20261214000005_coordinator_alert_cards.sql'), 'utf8');
  assert.match(m, /perform public\.co_require\(\);\s+return public\.assign_candidate_poc\(p_cand, p_poc\)/);
  assert.match(m, /revoke all on function public\.co_alert_cards\(\) from public, anon/);
  assert.match(m, /co_push_subscribe[\s\S]*?perform public\.co_require\(\);/);
});

test('alert cards show the candidate domain (2026-12-14)', () => {
  assert.ok(html.includes("(x.domains ? '<div><span class=\"muted\">Domain:</span> <b>' + esc(x.domains) + '</b></div>' : '')"));
  const m = fs.readFileSync(path.join(MIG, '20261214000007_coordinator_cards_domain.sql'), 'utf8');
  assert.match(m, /nullif\(btrim\(cd\.assigned_domains\), ''\) as domains/);
  assert.match(m, /perform public\.co_require\(\);/);
});

test('Import candidates: Technical / Recruiter POC from dropdowns for every row, unassigned when left empty (2026-12-15)', () => {
  assert.ok(html.includes('<select id="x_tp">\' + pocOpts("", "— Leave unassigned —")'));
  assert.ok(html.includes('<select id="x_rp">\' + recOpts("", "— Leave unassigned —")'));
  assert.ok(html.includes('delete r.send.technical_poc_id; delete r.send.recruiter_poc_id;'));   // the sheet columns are not used
  assert.ok(html.includes('if (tp) r.send.technical_poc_id = tp;') && html.includes('if (rp) r.send.recruiter_poc_id = rp;'));
  assert.ok(html.includes('$("#x_tp", d).onchange = $("#x_rp", d).onchange = function () { readFile(); };'));   // the preview follows the dropdowns
});

test('Import candidates: a big sheet goes in batches of 100 rows, so it never hits the statement timeout (2026-12-22)', () => {
  assert.ok(html.includes('var XBATCH = 100;'));
  assert.ok(html.includes('rpc("co_import_candidates", { p_rows: part, p_dry: dry })'));
  assert.equal((html.match(/rpc\("co_import_candidates"/g) || []).length, 1);          // preview and Apply both use importRows
  assert.ok(html.includes('return importRows(send.map(function (r) { return r.send; }), true,'));
  assert.ok(html.includes('busy(goB, importRows(pick.map(function (r) { return r.send; }), false,'));
});
