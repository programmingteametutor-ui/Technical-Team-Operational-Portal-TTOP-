// People page rules: TTOP / Call Pilots per team, who may manage whom. Run: npm test
'use strict';
const test = require('node:test'), assert = require('node:assert'), fs = require('fs'), path = require('path');
const { createAuth } = require('../server/app/auth');

function setup(rows) {
  const db = new Map(rows.map(u => [u.email, Object.assign({ active: true, portals: [], cp_teams: [] }, u)]));
  const saved = [];
  const rest = async (method, p, body) => {
    if (method === 'GET') return [...db.values()];
    if (method === 'POST') { for (const r of body) { db.set(r.email, Object.assign({}, db.get(r.email) || {}, r)); saved.push(r); } return null; }
    if (method === 'DELETE') { db.delete(decodeURIComponent(p.split('eq.')[1])); return null; }
  };
  const auth = createAuth({ supabaseUrl: 'http://x', serviceKey: 'k', anonKey: 'a', secret: 'test-secret', rest, log: console });
  return { auth, db, saved };
}
const people = [
  { email: 'super@x.com', role: 'super_admin', portals: ['callpilots', 'ttop'], cp_teams: ['HYD', 'Pradeep Anna'] },
  { email: 'hydadmin@x.com', role: 'admin', portals: ['callpilots'], cp_teams: ['HYD'] },
  { email: 'pradmin@x.com', role: 'admin', portals: ['callpilots'], cp_teams: ['Pradeep Anna'] },
  { email: 'ttopadmin@x.com', role: 'admin', portals: ['ttop'], cp_teams: [] },
  { email: 'hyduser@x.com', role: 'user', portals: ['callpilots'], cp_teams: ['HYD'] },
  { email: 'pruser@x.com', role: 'user', portals: ['callpilots'], cp_teams: ['Pradeep Anna'] },
  { email: 'ttopuser@x.com', role: 'user', portals: ['ttop'], cp_teams: [] },
];
const get = (s, e) => s.db.get(e);

test('access choices: TTOP, Coordinator and one entry per Call Pilots team; super admin has all', () => {
  const s = setup(people);
  assert.deepEqual(s.auth.access(get(s, 'super@x.com')), ['ttop', 'coord', 'cp:Pradeep Anna', 'cp:HYD']);
  assert.deepEqual(s.auth.access(get(s, 'hyduser@x.com')), ['cp:HYD']);
  assert.deepEqual(s.auth.access(get(s, 'ttopuser@x.com')), ['ttop']);
});

test('a team admin manages only users of their own team', () => {
  const s = setup(people), m = s.auth.mayManage, hyd = get(s, 'hydadmin@x.com');
  assert.equal(m(hyd, get(s, 'hyduser@x.com'), { role: 'user', portals: ['callpilots'], cp_teams: ['HYD'] }), true);
  assert.equal(m(hyd, get(s, 'pruser@x.com'), null), false);                                                   // other team
  assert.equal(m(hyd, get(s, 'ttopuser@x.com'), null), false);                                                 // TTOP only
  assert.equal(m(hyd, null, { role: 'user', portals: ['callpilots'], cp_teams: ['Pradeep Anna'] }), false);   // cannot give another team
  assert.equal(m(hyd, null, { role: 'user', portals: ['ttop'], cp_teams: [] }), false);                        // cannot give TTOP
  assert.equal(m(hyd, null, { role: 'admin', portals: ['callpilots'], cp_teams: ['HYD'] }), false);           // cannot make admins
  assert.equal(m(hyd, get(s, 'pradmin@x.com'), null), false);                                                  // other admins
  const ttop = get(s, 'ttopadmin@x.com');
  assert.equal(m(ttop, get(s, 'ttopuser@x.com'), null), true);
  assert.equal(m(ttop, get(s, 'hyduser@x.com'), null), false);
  assert.equal(m(get(s, 'super@x.com'), get(s, 'pradmin@x.com'), { role: 'admin', portals: ['callpilots'], cp_teams: ['HYD'] }), true);
});

test('saving from People stores portals + teams', async () => {
  const s = setup(people);
  await s.auth.saveUser(get(s, 'super@x.com'), { email: 'New.Person@x.com', name: 'New', role: 'admin', access: ['ttop', 'cp:Pradeep Anna'] });
  assert.deepEqual([get(s, 'new.person@x.com').portals, get(s, 'new.person@x.com').cp_teams], [['ttop', 'callpilots'], ['Pradeep Anna']]);
  await s.auth.saveUser(get(s, 'hydadmin@x.com'), { email: 'helper@x.com', name: 'Helper', role: 'user', access: ['cp:HYD'] });
  assert.deepEqual([get(s, 'helper@x.com').portals, get(s, 'helper@x.com').cp_teams], [['callpilots'], ['HYD']]);
  await assert.rejects(s.auth.saveUser(get(s, 'hydadmin@x.com'), { email: 'x2@x.com', role: 'user', access: ['cp:Pradeep Anna'] }), /own portal and team/);
  await assert.rejects(s.auth.saveUser(get(s, 'super@x.com'), { email: 'x3@x.com', role: 'user', access: [] }), /Choose TTOP, Coordinator or a Call Pilots team/);
  await assert.rejects(s.auth.saveUser(get(s, 'super@x.com'), { email: 'x4@x.com', role: 'user', access: ['cp:Nowhere'] }), /Choose TTOP, Coordinator or a Call Pilots team/);
  // the Coordinator portal
  await s.auth.saveUser(get(s, 'super@x.com'), { email: 'coord@x.com', name: 'Coord', role: 'user', access: ['coord'] });
  assert.deepEqual(get(s, 'coord@x.com').portals, ['coordinator']);
  assert.deepEqual(s.auth.access(get(s, 'coord@x.com')), ['coord']);
  assert.equal(s.auth.canOpen(get(s, 'coord@x.com'), 'coordinator'), true);
  assert.equal(s.auth.canOpen(get(s, 'coord@x.com'), 'ttop'), false);
});

test('team migration: admins are limited to their teams in every Call Pilots function', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261125000003_callpilots_teams.sql'), 'utf8');
  const body = (f) => { const i = sql.indexOf('function public.' + f + '('); assert.ok(i >= 0, f); return sql.slice(i, sql.indexOf('end $$', i)); };
  assert.match(body('cp_scope'), /tm\.call_pilot_team = any\(teams\)/);
  assert.match(body('cp_scope'), /where public\.cp_member_in_scope\(p_member\)/);
  assert.match(body('cp_members'), /where sup or tm\.call_pilot_team = any\(teams\)/);
  assert.match(body('cp_day_calls'), /sup or i\.tool_drive_member_id is null or tm\.call_pilot_team = any\(teams\)/);
  assert.match(body('cp_my_calls'), /cp_member_in_scope\(p_member\)/);
  assert.match(body('cp_update_call'), /This call belongs to another team/);
  assert.match(body('cp_assign_tool_drive'), /person_in_other_team/);
  assert.match(body('cp_assign_tool_drive'), /other_team/);
  assert.match(body('cp_set_member'), /You can only add people to your own team/);
  assert.match(sql, /check \(cp_teams <@ array\['Pradeep Anna','HYD'\]::text\[\]\)/);
  assert.doesNotMatch(sql, /grant[^;]*to\s+anon/i);
});

test('TTOP no longer manages users itself (People on the home page does)', () => {
  const html = fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'index.html'), 'utf8');
  assert.doesNotMatch(html, /User approvals/);
  assert.doesNotMatch(html, /onclick="uSet\(/);
  assert.doesNotMatch(html, /onchange="ur\(/);
  assert.match(html, /managed on the home page under <b>People<\/b>/);
});

test('Tool Drive teams: other teams can be Tool Drive without app access; People saves never fail', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261125000004_tooldrive_teams.sql'), 'utf8');
  const body = (f) => { const i = sql.indexOf('function public.' + f + '('); assert.ok(i >= 0, f); return sql.slice(i, sql.indexOf('end $$', i)); };
  assert.match(sql, /drop index if exists public\.team_first_name_uniq/);                  // Karthik / Karthik D can both exist
  assert.match(body('trg_app_users_callpilots'), /exception when others then\s+raise warning/);  // linking never blocks a save
  assert.match(body('cp_member_assignable'), /not public\.cp_is_cp_team\(tm\.call_pilot_team\)/);
  assert.match(body('cp_assign_tool_drive'), /cp_member_assignable\(mid\)/);
  assert.match(body('cp_add_tool_drive_person'), /@tooldrive\.invalid/);                   // no login for Tool Drive teams
  assert.match(body('cp_add_tool_drive_person'), /You can only add people to your own Call Pilots team/);
  assert.match(body('cp_members'), /not public\.cp_is_cp_team\(tm\.call_pilot_team\)/);
});

test('Call Pilots shows only Pradeep Anna and HYD; other teams are "Other" Tool Drive people', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261125000005_only_two_teams.sql'), 'utf8');
  assert.match(sql, /when public\.cp_role\(\) = 'super_admin' then array\['HYD','Pradeep Anna'\]/);
  assert.match(sql, /set is_call_pilot = false, call_pilot_team = 'Other'/);
  assert.match(sql, /if not public\.cp_is_cp_team\(t\) then t := 'Other'; end if;/);
  const page = fs.readFileSync(path.join(__dirname, '..', 'portals', 'callpilots', 'index.html'), 'utf8');
  assert.doesNotMatch(page, /Development/);
  assert.match(page, /Other Tool Drive people/);
});

test('only a new candidate waits; Call Pilots admins see all calls of their teams', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261126000002_callpilots_checks_allcalls.sql'), 'utf8');
  const body = (f) => { const i = sql.indexOf('function public.' + f + '('); assert.ok(i >= 0, f); return sql.slice(i, sql.indexOf('end $$', i)); };
  const imp = body('cp_import_interviews');
  assert.doesNotMatch(imp, /kind := 'newcl'/);                         // a new client never holds a line
  assert.match(imp, /insert into clients \(name\) values \(v_client\)/);
  assert.match(imp, /'kind', 'chk'/);                                   // ...it gets a non-blocking Check row
  assert.match(imp, /'hold', ''/);
  const mc = body('cp_my_calls');
  assert.match(mc, /all_calls := adm and p_member is null/);
  assert.match(mc, /sup or i\.tool_drive_member_id is null or td\.call_pilot_team = any\(teams\)/);   // team admins: their teams + unassigned
  assert.match(mc, /else i\.tool_drive_member_id = me or i\.call_support_1 = me or i\.call_support_2 = me end/);   // handlers: own only
  const page = fs.readFileSync(path.join(__dirname, '..', 'portals', 'callpilots', 'index.html'), 'utf8');
  assert.doesNotMatch(page, /href="#add"/);   // interviews are added only in the Coordinator portal (2026-12-12)
  assert.match(page, /href="#assign">⇄ Assign Interviews/);
  const ttop = fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'index.html'), 'utf8');
  assert.doesNotMatch(ttop, /rv1\(r,'newcl'/);
  assert.doesNotMatch(ttop, /function bpAll\(\)[^\n]*rv1\(/);   // pasted lists never hold a line (no Import Review)
});

test('Add Interviews adds directly: new candidate and client are created, with a Check row', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261126000003_add_directly.sql'), 'utf8');
  const imp = sql.slice(sql.indexOf('function public.cp_import_interviews('), sql.lastIndexOf('end $$'));
  assert.doesNotMatch(imp, /kind := 'newc'/);
  assert.match(imp, /insert into candidates \(name, technical_poc_id\) values \(v_cand, public\.cp_match_member\(v_poc\)\)/);
  assert.match(imp, /insert into clients \(name\) values \(v_client\)/);
  assert.match(imp, /if v_newclient or v_newcand then/);
  assert.match(imp, /kind := 'dupe'/);                                  // a same-round second line still waits
});

test('portal switch for admins and super admins in both portals', () => {
  const ttop = fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'index.html'), 'utf8');
  assert.match(ttop, /<div class="row">\$\{portSw\(\)\}/);
  assert.match(ttop, /u\.role=='admin'\|\|u\.role=='super_admin'/);
  assert.match(ttop, /<a href="\/callpilots\/">Call Pilots<\/a>/);
  const cp = fs.readFileSync(path.join(__dirname, '..', 'portals', 'callpilots', 'index.html'), 'utf8');
  assert.match(cp, /APP\.role === "admin" \|\| APP\.role === "super_admin"/);
  assert.match(cp, /<a href="\/ttop\/">TTOP<\/a>/);
});


test('team board roster: linked or added in both portals, never a shared first name guessed', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261126000004_tooldrive_roster.sql'), 'utf8');
  for (const n of ['Akhil', 'Anji', 'Karthikeya', 'Stephen', 'Uday', 'Vamshidhar', 'Avinash', 'Bharat', 'Dhruva', 'Karthik', 'Naresh', 'Pradeep Anna',
    'Dilip B', 'Gopal', 'Gopi', 'Karthik D', 'Kishore', 'Kumar', 'N Sai', 'Pavan M', 'Vamsi P', 'Sameer', 'Uday D', 'Sai', 'Sandeep Anna']) assert.ok(sql.includes("('" + n + "',"), n);
  assert.ok(sql.includes('set is_tool_drive = true, call_pilot_team = r.team, is_call_pilot = public.cp_is_cp_team(r.team)'));   // TTOP + Call Pilots
  assert.ok(sql.includes('order by cardinality(regexp_split_to_array(btrim(name),'));                                            // "Karthik D" before "Karthik"
  assert.ok(sql.includes('tm.id not in (select o.mid from cp_roster_out o'));                                                     // a person is claimed once
  assert.ok(sql.includes('if nfit = 1 then'));                                                                                    // only when exactly one fits
  assert.ok(sql.includes("btrim(coalesce(tm.tool_drive_alias, ''))"));                                                            // alias in matching
});

test('Call Pilots edit and delete: admins edit everything and delete, handlers edit only their own calls', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261126000005_callpilots_edit_delete.sql'), 'utf8');
  const body = (f) => { const i = sql.indexOf('function public.' + f + '('); assert.ok(i >= 0, f); return sql.slice(i, sql.indexOf('end $$', i)); };
  const ed = body('cp_edit_call');
  assert.match(ed, /if not public\.cp_call_in_admin_scope\(i\.tool_drive_member_id\) then/);              // admin: own teams only
  assert.match(ed, /elsif me is null or i\.tool_drive_member_id is distinct from me then/);                  // handler: own calls only
  assert.match(ed, /Only an admin can change the candidate, client, Tool Drive or Call Support/);
  assert.match(ed, /A call in the future cannot be marked Completed/);
  assert.match(ed, /exception when unique_violation/);
  const del = body('cp_delete_call');
  assert.match(del, /perform public\.cp_require\(true\)/);                                                   // admins only
  assert.match(del, /cp_call_in_admin_scope/);
  assert.match(del, /deleted call/);                                                                         // logged
  assert.match(sql, /revoke all on function public\.cp_call_in_admin_scope\(bigint\) from public, anon, authenticated/);
  const mc = body('cp_my_calls');
  assert.match(mc, /'support1', i\.call_support_1, 'support2', i\.call_support_2/);
  assert.match(mc, /else i\.tool_drive_member_id = me or i\.call_support_1 = me or i\.call_support_2 = me end/);
  const page = fs.readFileSync(path.join(__dirname, '..', 'portals', 'callpilots', 'index.html'), 'utf8');
  assert.match(page, /ME\.isAdmin \|\| c\.myPart === "Tool Drive" \? '<button class="sm" data-a="edit"/);
  assert.doesNotMatch(page, /data-a="delete"/);                                 // calls are deleted only in the Coordinator portal (2026-12-12)
  assert.doesNotMatch(page, /rpc\("cp_delete_call"/);
  assert.match(page, /rpc\("cp_edit_call"/);
  assert.doesNotMatch(page, /put\("candidate"/);                                  // the candidate and round are fixed in Call Pilots
  assert.match(page, /id="e_cand" value="' \+ esc\(c\.candidate\) \+ '" disabled/);
});

test('no Import Review: every import adds directly and the interview card carries the check', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261126000006_no_import_review.sql'), 'utf8');
  assert.match(sql, /alter table public\.interviews add column if not exists import_check jsonb/);
  const imp = sql.slice(sql.indexOf('function public.cp_import_interviews('));
  assert.doesNotMatch(imp, /insert into import_review/);                       // Call Pilots never holds a line
  assert.doesNotMatch(imp, /'review_/);
  assert.match(imp, /v_dupe := has_prev and not/);                            // same round: added, flagged
  assert.match(imp, /'dupe', case when v_dupe then ex\.id end/);
  assert.match(imp, /res := 'updated'/);                                       // a Date Pending interview gets its time
  const ttop = fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'index.html'), 'utf8');
  assert.doesNotMatch(ttop, /\['rev','Review',2\]/);                            // no Review page in the menu
  assert.ok(ttop.includes("['sync','Doc Sync',1]"));   // Add Interview removed; the Doc Sync page (admin) is back (2026-12-12)
  assert.match(ttop, /P\.rev=P\.revm=P\.add=P\.inbx=\(\)=>\{cur='int';return P\.int\(\)\}/);    // old links open Interviews
  assert.doesNotMatch(ttop, /\['chk','To check'/);                                // the "To check" tab was removed (2026-12-09)
  assert.match(ttop, /\$\{chkB\(i\)\}<div class="mu smt">POC/);                  // the check on the card
  assert.match(ttop, /chk:x\.import_check\|\|null/);                            // loaded ...
  assert.match(ttop, /\.\.\.\(CHKDB\?\{import_check:/);                         // ... and saved
  for (const f of ['ckOff', 'ckUse', 'ckRs', 'prClearOld']) assert.ok(ttop.includes('function ' + f + '('), f);   // no ckCd: candidates are edited in the Coordinator portal
  const cp = fs.readFileSync(path.join(__dirname, '..', 'portals', 'callpilots', 'index.html'), 'utf8');
  assert.doesNotMatch(cp, /Import Review/);
});

test('Call Pilots: handlers cannot change the fixed call details; a new role is left empty', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261129000001_callpilots_fixed_fields.sql'), 'utf8');
  assert.ok(sql.includes("if f ? 'date' or f ? 'time' or f ? 'duration' or f ? 'round' or f ? 'type' then"));   // fixed for everyone
  assert.ok(sql.includes("'Role in list: ' || v_role_left"));
  assert.ok(sql.includes('v_role_left := v_role; v_role := null;'));
  assert.ok(sql.includes("'roleLeftEmpty', v_role_left"));
  const cp = fs.readFileSync(path.join(__dirname, '..', 'portals', 'callpilots', 'index.html'), 'utf8');
  assert.ok(cp.includes("var fx = ' disabled"));
  assert.ok(!cp.includes('put("date"'));
});

test('incentive steps (2026-12-12): any call status, one step per round with "Record missing", placement in the closer month', () => {
  const sql = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261212000001_incentive_steps.sql'), 'utf8');
  const gen = sql.slice(sql.indexOf('create or replace function public.generate_incentives'), sql.indexOf('create or replace function public.trg_interview_incentives'));
  assert.doesNotMatch(gen, /interview_status in \('Cancelled','Date Pending'\) or i\.round = 'Loop'\s+or i\.interview_date is null then return/);
  assert.match(gen, /d := coalesce\(i\.interview_date, \(i\.created_at at time zone 'Asia\/Kolkata'\)::date\);/);
  assert.match(gen, /lbl := 'Round ' \|\| k \|\| ' → Round ' \|\| \(k \+ 1\);/);
  assert.match(gen, /amt := case when k \+ 1 = 2 then 100 else 500 end;/);
  assert.match(gen, /who := case when k = p\.round_rank then ptd else 'Record missing' end;/);
  assert.match(sql, /p_date := case when kd is not null and date_trunc\('month', kd\)::date = km then kd\s+else \(km \+ interval '1 month' - interval '1 day'\)::date end;/);
  assert.match(sql, /apply_changes constant boolean := false;/);   // preview first
});

test('TTOP Assign Calls (2026-12-13): admin page, other-team Tool Drive fixed and left out, WhatsApp names column', () => {
  const ttop = fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'index.html'), 'utf8');
  assert.ok(ttop.includes("['asg','Assign Calls',1]"));
  assert.match(ttop, /P\.asg=\(\)=>\{if\(!isAdm\(\)\)return/);
  assert.ok(ttop.includes('asgPick=(id,k,v)=>{const i=I.find(x=>x.id==id);if(!i||asgOther(i))return;'));   // other team: no edit
  assert.ok(ttop.includes('asgDay=()=>I.filter(i=>i.date==(ASG.d||TODAY)&&isTech(i)'));                   // technical calls of the day
  assert.ok(ttop.includes('<optgroup label="Busy at this time">'));
  assert.ok(ttop.includes("asgOurs=t=>nm(t.tm)==nm(asgOurT())||!!String(t.wa||'').trim(),"));   // Development, plus people added to WhatsApp names                                      // like Call Pilots
  assert.ok(ttop.includes('onclick="asgSave()">Save ${n} call'));
  assert.match(ttop, /asgMsg=\(\)=>CORE\.asgText\(ASG\.d\|\|TODAY,TODAY,asgDay\(\)\.filter\(i=>!asgOther\(i\)\)/);   // and not in the message
  const m = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261213000002_team_whatsapp_name.sql'), 'utf8');
  assert.match(m, /add column if not exists whatsapp_name text/);
});

test('Android app (2026-12-13): starts at TTOP; /.well-known/assetlinks.json from ANDROID_PACKAGE + ANDROID_SHA256', () => {
  const man = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'manifest.json'), 'utf8'));
  assert.equal(man.start_url, '/ttop/'); assert.equal(man.scope, '/');
  const src = fs.readFileSync(path.join(__dirname, '..', 'server', 'index.js'), 'utf8');
  assert.ok(src.indexOf('/.well-known/assetlinks.json') < src.indexOf('pageGate(req, res, "callpilots")'));   // public, before any sign-in gate
  const { assetLinks } = require('../server/index.js');
  assert.deepEqual(assetLinks({}), []);
  const fp = Array.from({ length: 32 }, (_, i) => (i + 10).toString(16).toUpperCase().padStart(2, '0')).join(':');
  const r = assetLinks({ ANDROID_PACKAGE: 'app.example.portal', ANDROID_SHA256: fp.toLowerCase() + ', not-a-key' });
  assert.deepEqual(r, [{ relation: ['delegate_permission/common.handle_all_urls'], target: { namespace: 'android_app', package_name: 'app.example.portal', sha256_cert_fingerprints: [fp] } }]);
});

test('alerts on (2026-12-14): Dashboard card for Technical POCs without alerts on this device; Team "Alerts on" from alerts_status (admins)', () => {
  const ttop = fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'index.html'), 'utf8');
  assert.ok(ttop.includes("P.dash=()=>pocAl()+pwaBan()+_d()"));
  assert.ok(ttop.includes("if(!m||!m.poc||PWA.sub||x||!('serviceWorker' in navigator))return '';"));
  assert.ok(ttop.includes("['Alerts on',alsCell]"));
  const m = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261214000001_alerts_status.sql'), 'utf8');
  assert.match(m, /if not public\.is_admin\(\) then raise exception 'Only admins'/);
});

test('alert cards (2026-12-14): open on every load and from #prep; ✓ Done on assessments through ack_alert', () => {
  const ttop = fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'index.html'), 'utf8');
  assert.ok(ttop.includes("render.h0=1;setTimeout(()=>{const h=location.hash;openHash();if(!/^#([ica]") && ttop.includes("|prep)$/.test(h))ntAuto()},60)"));   // every load
  assert.ok(ttop.includes("openHash=()=>{if(location.hash=='#prep'&&me){ntO();return}"));
  assert.ok(ttop.includes("SB.rpc('ack_alert',{p_kind:'n-asm',p_ref:String(id)})"));
  assert.ok(ttop.includes('scroll-snap-type:x mandatory'));                       // swipe between cards
  assert.ok(ttop.includes("pa:c.poc_assigned_at||''") && ttop.includes("ca:x.created_at||''"));
  const m = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261214000002_alert_ack.sql'), 'utf8');
  assert.match(m, /if p_kind not in \('n-asm'\)/);
});

test('onsite calls (2026-12-14): TTOP page for everyone; the Coordinator list keeps them; Doc sync reads the doc as HTML', () => {
  const ttop = fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'index.html'), 'utf8');
  assert.ok(ttop.includes("['ons','Onsite Calls']") && ttop.includes('P.ons=()=>') && ttop.includes('onsite:!!x.onsite'));
  const m = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261214000003_onsite_calls.sql'), 'utf8');
  assert.match(m, /and not coalesce\(x\.onsite, false\)/);
  const s = fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'api', 'sync-doc.js'), 'utf8');
  assert.match(s, /export\?format=html/);
  assert.match(s, /coDays\.has\(row\.date\) && !row\.onsite/);
});

test('Needs a Technical POC card (2026-12-14): POC dropdown with candidate counts; assign_candidate_poc for admins / Coordinator only', () => {
  const ttop = fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'index.html'), 'utf8');
  assert.ok(ttop.includes("SB.rpc('assign_candidate_poc',{p_cand:id,p_poc:t.id})") && ttop.includes('ntPocSel(x.c.id)'));
  assert.ok(!ttop.includes('Assign in Coordinator'));
  const m = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261214000004_assign_poc.sql'), 'utf8');
  assert.match(m, /if not \(public\.is_admin\(\) or public\.co_role\(\) is not null\)/);
  assert.match(m, /not coalesce\(m\.is_technical_poc, false\)/);
  assert.match(m, /revoke all on function public\.assign_candidate_poc\(bigint, bigint\) from public, anon/);
});

test('alert cards look and work the same in TTOP, Coordinator and Call Pilots (2026-12-14)', () => {
  const rd = p => fs.readFileSync(path.join(__dirname, '..', 'portals', p, 'index.html'), 'utf8');
  for (const p of ['ttop', 'coordinator', 'callpilots']) {
    const h = rd(p);
    assert.ok(!/scroll-snap-type:x mandatory;gap:12px/.test(h), p + ': no gap, so one step is one card');
    assert.ok(h.includes('.ntc{flex:0 0 100%;min-width:0;scroll-snap-align:start;'), p + ': a card never gets wider than the popup');
    assert.ok(h.includes('Action needed') && h.includes('For your information'), p + ': kind of card');
    assert.ok(h.includes('ArrowRight'), p + ': arrow keys');
    assert.ok(/aria-label="Go to alert"/.test(h), p + ': dots');
  }
  assert.ok(rd('ttop').includes('🔔 Your alert cards (${na})'));                               // the bell opens the cards again
  assert.ok(rd('ttop').includes("if(ntPush())L.push({k:'push',t:'push'})"));                   // Turn on phone alerts card
  assert.ok(rd('coordinator').includes('id="bd_alerts"') && rd('callpilots').includes('id="cp_alerts"'));
  assert.ok(rd('coordinator').includes('if (ME) ntcOpen(false);') && rd('callpilots').includes('if (ME) ntcOpen();'));   // a tapped alert shows the cards
});

test('calls and Tool Drives come only from the portal: outside service-key writes are refused (2026-12-16)', () => {
  const m = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261216000001_block_outside_call_writes.sql'), 'utf8');
  assert.match(m, /create trigger t_interviews_only_portal before insert or update on public\.interviews/);
  assert.match(m, /if c is null then return new; end if;/);                                   // SQL Editor and pg_cron
  assert.match(m, /if c ->> 'role' = 'authenticated' then return new; end if;/);              // signed-in users
  assert.match(m, /in \('doc-sync', 'interview-inbox'\) then return new;/);                   // the portal's own jobs
  const api = p => fs.readFileSync(path.join(__dirname, '..', 'portals', 'ttop', 'api', p), 'utf8');
  assert.ok(api('sync-doc.js').includes("'x-ttop-writer': 'doc-sync'"));
  assert.ok(api('_lib/inbox.js').includes("'x-ttop-writer': 'interview-inbox'"));
});

test('1st rounds are Recruiter calls unless the notes say technical / coding / developer or the call is longer than 60 minutes (2026-12-17)', () => {
  const m = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'migrations', '20261217000001_first_round_recruiter.sql'), 'utf8');
  assert.ok(m.includes('select coalesce(p_minutes, 60) > 60\n     or concat_ws'));                 // the words, or longer than 60 (exactly 60 alone is not)
  assert.ok(m.includes('|developer|'));
  assert.ok(m.includes('before insert or update of round, duration_minutes, notes, call_type, interview_type'));
  assert.ok(m.includes("new.interview_type := 'Recruiter'"));
  assert.ok(m.includes("or tech or coalesce(type, '') ~* 'technical' or coalesce(dur, 0) > 60)"));   // Needs a Technical POC card
  assert.ok(m.includes("where round = 'Round 1' and interview_status is distinct from 'Completed'"));   // open calls fixed, history kept
});
