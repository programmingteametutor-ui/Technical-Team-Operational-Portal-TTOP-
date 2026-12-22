// Part D: UI and UX checks on index.html (the browser harness checks layout; these guard the structure). Run: npm test
'use strict';
const test = require('node:test'), assert = require('node:assert'), fs = require('fs'), path = require('path');
const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');

test('Interviews: Show all 1st rounds stays; the rest is in More ▾; no Add Interview (Coordinator only)', () => {
  const m = /return `<div class="top"><h2>Interviews<\/h2><div class="row">(.*?)<\/div><\/div>\$\{i1note\(\)\}/.exec(html);
  assert.ok(m, 'Interviews header');
  assert.doesNotMatch(m[1], /Add Interview/); assert.match(m[1], /i1btn\(\)/);
  ['Tool Drive list', 'Check against group list', 'End-of-day message', 'Export CSV / Excel'].forEach(x => assert.ok(m[1].includes("['" + x + "'"), x));
  assert.ok(!m[1].includes('Find duplicates'));                                  // duplicates are merged in the Coordinator portal
  assert.match(html, /role="menu"/); assert.match(html, /role="menuitem"/);
});

test('Filters: Search, Week and Status visible; the rest behind Filters (n) with chips and Clear all', () => {
  assert.match(html, /fbar\(\['q','wk','status'\],\['date','sheet','client','poc','tdf','callt','round','type'\]\)/);
  assert.match(html, /Filters\$\{n\?` <i>\$\{n\}<\/i>`:''\}/);
  assert.match(html, /class="fchip"/); assert.match(html, /Clear all/);
  assert.match(html, /aria-label="Remove filter /);
});

test('1st-round note: one line, correct grammar for 1 and many', () => {
  const m = /i1note=\(\)=>\{[^\n]*?return n\?`([^`]*)`:''\}/.exec(html);
  assert.ok(m);
  const render = n => m[1].replace(/\$\{n\}/g, n).replace(/\$\{n==1\?'':'s'\}/g, n == 1 ? '' : 's').replace(/\$\{n==1\?'it':'them'\}/g, n == 1 ? 'it' : 'them').replace(/<[^>]+>/g, '');
  assert.match(render(1), /^1 1st-round interview hidden \(not technical\) · See it on the 1st rounds tab$/);
  assert.match(render(3), /^3 1st-round interviews hidden \(not technical\) · See them on the 1st rounds tab$/);
  assert.ok(!/is not technical calls/.test(html));
  assert.match(html, /aria-label="What do the card colours mean\?"/);
});

test('cards: one main action and a ⋯ menu; 1st-round cards keep Add to Technical / Add to my list visible', () => {
  assert.match(html, /<button type="button" onclick="vi\(\$\{i\.id\}\)">Open<\/button>`\}\$\{cardM\(i\)\}/);
  assert.match(html, /const cardM=i=>/);
  ['Add to Technical', 'Reschedule', 'Remind me', 'Prep: mark '].forEach(x => assert.ok(html.includes("it.push(['" + x) || html.includes("push(['" + x), x));
  const r1 = html.slice(html.indexOf('r1card=(i,k)=>'), html.indexOf('r1Take=async'));
  assert.match(r1, /Add to my list/);
  assert.match(html, /techCtl=i=>/);   // the 1st rounds tab still shows Add to Technical through techCtl on its card
});

test('one date format: when() and no raw ISO dates in the Tool Drive banner or the panel', () => {
  assert.match(html, /when=\(d,t\)=>d\?dW\(d\)\+\(t\?' · '\+/);
  const ban = html.slice(html.indexOf('tdBan=()=>'), html.indexOf('yday=()=>'));
  assert.match(ban, /when\(i\.date,i\.time\)/); assert.ok(!/i\.date==TODAY\?'Today':i\.date\}/.test(ban));
  assert.match(html, /Date:i\.date\?dW\(i\.date\):'To be confirmed'/);
  assert.match(html, /'Sheet update date':i\.sheet\?dW\(i\.sheet\):''/);
});

test('interview panel: key facts first, Details collapsed under More details, actions bar', () => {
  assert.match(html, /<dl class="kf"><div><dt>When<\/dt>/);
  ['Round', 'Technical POC', 'Tool Drive', 'Status', 'Prep'].forEach(x => assert.ok(html.includes('<dt>' + x + '</dt>'), x));
  assert.match(html, /<details class="more vmore"><summary>More details<\/summary>/);
  assert.match(html, /<div class="row vact">/);
  assert.match(html, /\.mod\.drw \.vact\{position:fixed;left:0;right:0;bottom:0/);
});

test('phone layout: 4 nav items + More; notes button above the bar; room at the bottom', () => {
  assert.match(html, /navBN=\(\)=>\(myT\(\)\?\['dash','int','cand','inc'\]:\['dash','int','cand','set'\]\)/);
  assert.match(html, /class="nmore/); assert.match(html, /aria-label="More pages"/);
  assert.match(html, /nav a:not\(\.bn\)\{display:none!important\}/);
  assert.match(html, /#stk\{bottom:calc\(84px \+ env\(safe-area-inset-bottom,0px\)\)!important/);
  assert.match(html, /main\{padding-bottom:calc\(140px/);
});

test('Candidates: the Stuck filter has its own id (it used to clash with the notes button); phone cards', () => {
  assert.match(html, /bar\(\['q','poc','tdf','cstatus','stuck'\]\)/);
  assert.ok(!/'stk'\]/.test(html));
  assert.match(html, /class="card ccard"/); assert.match(html, /<dt>Next call<\/dt>/);
});

test('team member Dashboard: my calls today, feedback owed, briefing, stats; empty parts hidden', () => {
  const d = html.slice(html.indexOf('tmDash=(td,pc,c)=>'), html.indexOf('tmDash=(td,pc,c)=>') + 6000);
  const order = ['My technical calls today', 'Calls I owe feedback for', '(/class="brt/.test(b)?b:\'\')', 'class="kp"'].map(x => d.indexOf(x));
  assert.ok(order.every(i => i > 0), order); assert.deepEqual(order, order.slice().sort((a, b) => a - b));
  assert.match(d, /\.filter\(x=>x\[1\]\)/);          // stat cards with 0 are hidden
  assert.match(html, /if\(myT\(\)&&!isA\(\)\)return tmDash\(td,pc,c\)/);
});

test('polish: skeleton, empty states with a next step, clear toasts, header icons, focus ring, shortcuts', () => {
  assert.match(html, /class="skl" role="status" aria-label="Loading your workspace"/);
  assert.match(html, /No calls today\. <a class="lnk"/);
  assert.match(html, /toast\(`Saved: \$\{i\.cand\} · \$\{i\.round\} \$\{k=='prep'\?'prep':'marked'\} \$\{v\}`\)/);
  assert.match(html, /class="sdot \$\{syd\(\)\}" id="sy" role="status"/);
  assert.match(html, /:focus-visible\{outline:2px solid var\(--ac\)/);
  assert.match(html, /onclick="cpp\(\);kbHelp\(\)">⌨ Keyboard shortcuts/);
  assert.ok(!/Ask TTOP|askOpen|\/api\/ask|CORE\.ask/.test(html), 'Ask TTOP removed');
  assert.match(html, /return `<select aria-label="\$\{k=='prep'\?'Preparation':'Status'\} of/);
});

test('sheet updated date: on interview cards, the candidate Interviews table and the Candidate 360 timeline', () => {
  assert.match(html, /shD=i=>i\.sheet\?`<span class="shd"[^`]*>Sheet updated \$\{fD\(i\.sheet\)\}<\/span>`:''/);
  assert.match(html, /Assessment<\/a><\/span>`:''\}\$\{shD\(i\)\}<\/div>/);                 // icard (also 1st-round cards)
  assert.match(html, /\$\{i\.sheet\?' · Sheet updated '\+fD\(i\.sheet\):''\}<\/div><div class="row">\$\{unaB\(i\)\}/);   // other cards
  assert.match(html, /civCols=\(\)=>\[\['Date',i=>i\.date\?fD\(i\.date\):'TBD'\],\['Sheet updated',i=>i\.sheet\?fD\(i\.sheet\):'—'\]/);
  assert.match(html, /\$\{i\.sheet\?' <small class="mu">· Sheet updated '\+fD\(i\.sheet\)\+'<\/small>':''\}/);
});

test('Rescheduled: calls with no new date keep Set new date; there is no Date pending tab; the list hides Rescheduled unless that status is chosen', () => {
  assert.match(html, /rsNo=i=>i\.status=='Rescheduled'&&i\.id>0&&!I\.some\(x=>String\(x\.prev\)==String\(i\.id\)\)/);
  assert.doesNotMatch(html, /\['pend','Date pending'/);
  assert.match(html, /rsNo\(i\)\?`<button class="p" onclick="rs\(\$\{i\.id\}\)">Set new date<\/button>`/);
  assert.match(html, /\(F\.status\?i\.status==F\.status:i\.status!='Rescheduled'\)/);
});

test('Placed: any round from the Status dropdown or Mark placed; incentives wait for the closer list; admin keeps or removes', () => {
  assert.match(html, /ss=\(i,k,o\)=>\{const pl=k=='status'&&o\.includes\('Completed'\)&&canPl\(i\)/);
  assert.match(html, /if\(k=='status'&&v=='Placed'\)return plc\(id\)/);
  assert.match(html, /canPl=i=>i\.id>0&&!!i\.date&&i\.round!='Loop'&&!\['Cancelled','Rescheduled','Date Pending'\]\.includes\(i\.status\)&&\(isA\(\)\|\|mine\(cOf\(i\)\)\)/);
  assert.ok(!/onclick="epNew\(/.test(html), 'Expect placement button replaced');
  assert.match(html, /isA\(\)&&x\.appr!='Pending Approval'&&!x\.cc\?/);                       // no Mark paid while waiting
  assert.match(html, /\.is\('closer_check',null\)/);                                               // bulk pay skips waiting rows
  assert.match(html, /SB\.rpc\('closer_check_month',\{p_month:m\+'-01'\}\)/);
  assert.match(html, /SB\.rpc\('closer_check_decide',\{p_id:id,p_keep:!!keep\}\)/);
  const DBSQL = fs.readFileSync(path.join(__dirname, '..', 'supabase', 'reset_and_setup_DELETES_ALL_DATA.sql'), 'utf8'), pi = DBSQL.indexOf('-- ---------- PART: PLACED STATUS'), sql = DBSQL.slice(pi, DBSQL.indexOf('-- ---------- PART', pi + 10));
  assert.ok(pi >= 0, 'placed status part missing');
  assert.match(sql, /if i\.placement_status = 'Placed' then/); assert.ok(!/i\.round = 'Final' and i\.placement_status/.test(sql));
  assert.match(sql, /raise exception 'This placement incentive is waiting for the closer list/);
  assert.match(sql, /if public\.is_admin\(\) then\s+update incentives set closer_check = null/);
  assert.match(sql, /if not public\.is_admin\(\) then raise exception 'Admin only'; end if;\s+update incentives x set closer_check = 'Not in closer list'/);
  assert.ok(!/update[^;]*set status/i.test(sql), 'never pays or un-pays anything');
});

test('every inline <script> in index.html parses (a syntax slip would blank the whole portal)', () => {
  const vm = require('vm'), re = /<script>([\s\S]*?)<\/script>/g; let m, k = 0;
  while ((m = re.exec(html))) { k++; assert.doesNotThrow(() => new vm.Script(m[1], { filename: 'inline-' + k }), 'script ' + k) }
  assert.ok(k > 0);
});

test('reschedule: the new copy is inserted as a new interview (it must not carry the old row\'s saved-in-database flag)', () => {
  assert.match(html, /const rsCopy=n=>\{delete n\.db;delete n\.srcA;delete n\.srcT;delete n\.srcM;/);
  assert.match(html, /const n=rsCopy\(\{\.\.\.o,id:\+\+iid,/);                                  // Set new date / Reschedule button
  // behaviour: the copy has no db flag, the original keeps it
  const rsCopy = new Function('return ' + /const rsCopy=(n=>\{[^}]*\})/.exec(html)[1])();
  const o = { id: 5, db: 1, srcT: 't', feedback: 'ok', placement: 'Placed' }, n = rsCopy({ ...o, id: 1e9 + 1, prev: 5 });
  assert.equal(n.db, undefined); assert.equal(n.srcT, undefined); assert.equal(n.feedback, ''); assert.equal(o.db, 1);
});

/* ---------- Tool Drive list: same rules as Call Pilots ---------- */
test('Tool Drive list: (Name) without asterisks, times without AM/PM, a repeated candidate kept so it is skipped with a reason', () => {
  const code = html.slice(html.indexOf('const tdName='), html.indexOf('const tdO='));
  const nm = s => String(s || '').toLowerCase().replace(/\s+/g, ' ').trim(), pad = n => String(n).padStart(2, '0');
  const tcase = s => s.replace(/\s+/g, ' ').trim().replace(/(^|\s)(\S)/g, (a, b, c) => b + c.toUpperCase());
  const team = [{ name: 'Pradeep Anna' }, { name: 'Naresh' }, { name: 'Avinash' }], pfind = n => team.find(t => nm(t.name) == nm(n));
  const tdParse = new Function('nm', 'pad', 'tcase', 'team', 'pfind', code + '\nreturn tdParse;')(nm, pad, tcase, team, pfind);
  const e = tdParse('Pradeep Anna Team\nNIKHILA TESTURI - 12:30 (Pradeep Anna)\n\nHYD Team\nSushmitha Basavaraju (UK) - 10:45\n\nPradeep Anna Team\nSushmitha Kamani - 12:30 (Naresh)\n\nHYD Team\nSushmitha Kamani - 12:30 (Avinash)\nSushmitha Kamani - 12:30 (Avinash)');
  assert.equal(e.length, 4);
  assert.equal(e[0].tool, 'Pradeep Anna'); assert.equal(e[0].ampm, false);
  assert.equal(e[1].tool, ''); assert.equal(e[1].name, 'Sushmitha Basavaraju');
  assert.deepEqual(e.slice(2).map(x => x.tool), ['Naresh', 'Avinash']);
  assert.match(html, /ex=ls\.filter\(i=>i\.time==e\.time\|\|\(!!alt&&i\.time==alt\)\)/);   // "12:30" also finds 12:30 AM
  assert.match(html, /r\.msg='Skipped: this interview is already in the Tool Drive list \(line '/);
  assert.match(html, /return r\}\);tdDup\(\);tdP\(\)\}/);
});
test('speed: candidates found through an index, live updates patch rows instead of reloading everything', () => {
  assert.match(html, /function cBy\(n\)\{/);
  assert.match(html, /cOf=i=>cBy\(i\.cand\)\|\|\{\}/);
  assert.match(html, /cidOf=n=>\(cBy\(n\)\|\|\{\}\)\.id/);
  assert.doesNotMatch(html, /C\.find\(c=>nm\(c\.name\)==nm\(/);                 // no scan of every candidate per lookup
  assert.match(html, /iv\.forEach\(x=>I\.push\(ivRow\(x,tn,cm,clm\)\)\)/);         // loadAll and the live patch build rows the same way
  assert.match(html, /p=>\{LV\.q\.push\(\{t,p\}\);clearTimeout\(LV\.ft\);LV\.ft=setTimeout\(lvFlush,700\)\}/);
  assert.match(html, /if\(k>=0&&SNAP\.i\[id\]===js\)return'ok'/);                 // your own save coming back changes nothing
  assert.match(html, /if\(r=='full'\)\{LV\.chg=0;return lvRun\(\)\}/);             // only what cannot be applied reloads everything
  assert.match(html, /Date\.now\(\)-LV\.hid>30\*60e3/);                             // back to the tab: no full reload after just a minute
  assert.match(html, /let ISTF=null;function istD\(\)/);
});

test('team member by name: the exact name first ("Karthik" is not "Karthik D"), a first name only when one member has it', () => {
  const m = /pfind=(n=>\{[^\n]*?\}),tcase=/.exec(html);
  assert.ok(m, 'pfind');
  const nm = s => String(s || '').toLowerCase().replace(/\s+/g, ' ').trim();
  const pfind = new Function('team', 'nm', 'return ' + m[1])([{ name: 'Karthik D' }, { name: 'Karthik' }, { name: 'Gopal' }, { name: 'Ravi Kumar' }, { name: 'Ravi Teja' }], nm);
  assert.equal(pfind('Karthik').name, 'Karthik');
  assert.equal(pfind('karthik d').name, 'Karthik D');
  assert.equal(pfind('Gopal').name, 'Gopal');
  assert.equal(pfind('Ravi'), undefined);          // two Ravis: never guessed
});

test('Incentives: a super admin sees every team (a tab per team); another admin only Technical POCs (and unassigned)', () => {
  const m = /isSA=(\(\)=>[^\r\n]*?),\r?\nincTm=(x=>\{[^\r\n]*?\}),\r?\nincBase=(x=>[^\r\n]*?),\r?\nincOK=x=>isA\(\)\?(incBase\(x\)&&[^:]*?):/.exec(html);
  assert.ok(m, 'isSA / incTm / incBase / incOK');
  const team = [{ id: 1, name: 'Poc Person', poc: 1, tm: 'Development' }, { id: 2, name: 'Drive Only', poc: 0, tm: 'Pradeep Anna' }, { id: 3, name: 'Loner', poc: 0, tm: '' }];
  const mk = (role, tab) => new Function('team', 'isA', 'PSW', 'INT', `const isSA=${m[1]},incTm=${m[2]},incBase=${m[3]};return x=>${m[4]}`)(team, () => true, { role }, tab);
  const poc = { who: 'Poc Person', mid: 1 }, drive = { who: 'Drive Only', mid: 2 }, lone = { who: 'Loner', mid: 3 }, una = { who: '', mid: null }, out = { who: 'Outsider', mid: null };
  const admin = mk('admin', 'all');
  assert.deepEqual([poc, drive, lone, una, out].map(admin), [true, false, false, true, false]);
  const all = mk('super_admin', 'all');
  assert.deepEqual([poc, drive, lone, una, out].map(all), [true, true, true, true, false]);
  const pa = mk('super_admin', 'Pradeep Anna');
  assert.deepEqual([poc, drive, lone, una, out].map(pa), [false, true, false, false, false]);
  assert.deepEqual([poc, drive, lone].map(mk('super_admin', 'No team')), [false, false, true]);
  assert.match(html, /tm:t\.call_pilot_team\|\|'',wa:t\.whatsapp_name\|\|'',db:1\}\)\);/);                // team of each member is loaded
  assert.match(html, /\$\{isSA\(\)\?\(\(\)=>\{const b=INC\.filter\(x=>incBase\(x\)/);    // tabs only for the super admin
});

test('sign-in never fails on the other teams list: 2 requests at a time, an error keeps the list as it was', () => {
  assert.match(html, /async function fetchAll\(t,f,par\)\{/);
  assert.match(html, /fetchAll\('interview_records_all',b=>b\.eq\('is_mine',false\)\.order\('sort_key',\{ascending:false\}\),2\)\.catch\(e=>\{console\.warn\([^)]*\);return null\}\)/);
  assert.match(html, /if\(al\)OT\.length=0;\(al\|\|\[\]\)\.forEach\(r=>OT\.push\(/);
});

/* ---------- 2026-12-12: a shorter menu (Clients and Promotion check removed, Calendar is a view of Interviews) ---------- */
test('menu: one short list, no group headings; Calendar inside Interviews; My calls and Reports from the Dashboard', () => {
  assert.ok(html.includes("const NAV=[['dash','Dashboard'],['int','Interviews'],['ons','Onsite Calls'],['asg','Assign Calls',1],['cand','Candidates'],['ass','Assessments',2],['clo','Closers',2],['inc','Incentives',2],['team','Team',1],['sync','Doc Sync',1],['log','Activity Log',1],['set','Settings',1]];"));
  assert.ok(html.includes('NG=[]'));
  ['P.cli=', 'P.prom=', 'P.una=', "['cli',", "['prom',", "'Promotion check'"].forEach(x => assert.ok(!html.includes(x), x));
  assert.match(html, /navOn=k=>k==cur\|\|\(k=='int'&&cur=='cal'\)\|\|\(k=='dash'&&\(cur=='my'\|\|cur=='rep'\)\)/);
  assert.equal((html.match(/aria-pressed="\$\{cur=='cal'\}" onclick="go\('cal'\)"/g) || []).length, 2);   // List / Calendar switch on both views
  assert.equal((html.match(/onclick="go\('rep'\)"/g) || []).length, 2);                                  // Reports button on both dashboards
});

test('Completed asks for the interview feedback (stars, Phone interview, required note), saved in the Call Pilots format', () => {
  assert.match(html, /if\(k=='status'&&v=='Completed'&&i\.status!='Completed'\)return fbO\(id,'complete'\);i\[k\]=v;/);      // status dropdown
  assert.match(html, /regen\(\);cm_\(\);saved\(\);render\(\);if\(was!='Completed'&&i\.status=='Completed'\)fbO\(id,'add'\)\}/);  // Save update
  assert.match(html, /L\(`Edited interview #\$\{id\}[^`]*`\);cm_\(\);saved\(\);render\(\);if\(was!='Completed'&&i\.status=='Completed'\)fbO\(id,'add'\)\}/);  // Edit all fields
  assert.match(html, /onclick="fbCopy\(\$\{i\.id\}\)">📋 Copy technical feedback<\/button>/);
  const cp = fs.readFileSync(path.join(__dirname, '..', '..', 'callpilots', 'index.html'), 'utf8');
  const items = s => /FB_ITEMS ?= ?\[([^\]]*)\]/.exec(s)[1].replace(/["'\s]/g, '');
  assert.equal(items(html), items(cp), 'same 9 points as Call Pilots');
  assert.ok(html.includes("'Technical feedback'+(phone?' (phone interview)':'')+' (out of 5): '"));          // TTOP: technical feedback (2026-12-22)
  assert.ok(cp.includes('"Interview feedback" + (phone ? " (phone interview)" : "") + " (out of 5): "'));
  assert.ok(!/wa\.me|Send to WhatsApp/.test(html));
});

test('interviews are added only in the Coordinator portal (2026-12-12): no Add Interview page, pasted list import or email review', () => {
  assert.doesNotMatch(html, /go\('add'\)|\['add','Add Interview'|P\.add=\(\)=>\{IBS|function bpAll\(|function addSave\(|ibOpen=|lcMiss|prAddOld/);
  assert.match(html, /P\.rev=P\.revm=P\.add=P\.inbx=\(\)=>\{cur='int';return P\.int\(\)\};/);   // old links open Interviews
  assert.match(html, /Add them in the Coordinator portal \(Interviews → Paste & Import\)/);         // group-list check points there
});

test('technical feedback is apart from the normal feedback; the Tool Drive developer can complete the call and add it (2026-12-22)', () => {
  const m = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'supabase', 'migrations', '20261222000003_technical_feedback.sql'), 'utf8');
  assert.ok(m.includes('add column if not exists technical_feedback text'));
  assert.ok(m.includes('or i.tool_drive_member_id = me.mid'));                                  // the Tool Drive person may
  assert.ok(m.includes("raise exception 'Only the Tool Drive person, the candidate''s Technical POC or an admin can change this call'"));
  assert.ok(m.includes('i.tool_drive_member_id, i.technical_feedback'));                        // other POCs' calls list
  assert.ok(html.includes("tfb:x.technical_feedback||''") && html.includes("tfb:r.technical_feedback||''"));
  assert.ok(html.includes("i.tfb=(String(i.tfb||'').trim()?"));                                // saved in its own field
  assert.ok(!/i\.feedback=\(String\(i\.feedback/.test(html));                                  // the normal feedback is not written by the dialog
  assert.ok(html.includes('qs=(id,k,v)=>{if(id<0)return tdQs(id,k,v);'));
  assert.ok(html.includes('canWork=i=>!!i&&(i.id>0?mine(cOf(i)):(isA()||myTD(i)))'));
  assert.ok(html.includes('Technical feedback: ${esc(i.tfb)}') && html.includes('Feedback: ${esc(i.feedback)}'));
});

test('cards of other POCs\' calls: the Tool Drive developer gets the status dropdown and the technical feedback buttons (2026-12-22)', () => {
  assert.ok(html.includes("${canWork(i)&&i.status!='Rescheduled'&&i.status!='Date Pending'?ss(i,'status',['Scheduled','Completed','Cancelled']):pill(i.status)}"));
  assert.ok(html.includes('${unaB(i)}${techCtl(i)}${tfbBtns(i)}</div>'));
  assert.ok(html.includes('tfbBtns=i=>i.status!='));
});

test('every card shows the feedback it has: normal and technical (2026-12-22)', () => {
  assert.ok(html.includes("feedback:r.feedback||''"));                                            // other POCs' calls load it
  assert.ok(html.includes('${tfbBtns(i)}</div>${i.feedback?`<div class="mu smt">Feedback: ${esc(i.feedback)}</div>`:\'\'}${i.tfb?'));
  const m = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'supabase', 'migrations', '20261222000004_records_feedback.sql'), 'utf8');
  assert.ok(m.includes('i.tool_drive_member_id, i.technical_feedback, i.feedback'));
});
