/**
 * Interview Operations Portal → "Call Tracker" sheet, tab "InterviewBot 2026".
 * Paste this whole file into a NEW Apps Script project at script.google.com (see docs/GOOGLE_SHEET_SYNC.md),
 * not into the sheet's own Extensions → Apps Script, which holds the Interview Bot.
 *
 * The Coordinator Portal's "Send to Google Sheet" button (Interviews → Paste & Import) sends one list day.
 * This writes that day as a block, laid out as the tab has been kept by hand:
 *   heading row, column B: "12/10/2026 Thursday"
 *   A: 1, 2, 3 …  B: interview details lines as pasted  D: Pradeep Anna Tool Drive list lines  E: the call's details line  F: Tool Drive person
 * A new day goes at the bottom after two empty rows. A day already in the tab (same heading in column B) is
 * replaced where it is. Nothing else in the sheet is changed.
 *
 * Script properties (Project Settings → Script properties): SECRET = the same key as SHEET_SYNC_SECRET in Vercel.
 */
// A script project of its own (script.google.com → New project), not the sheet's own Apps Script:
// the Interview Bot already lives there and must not be changed. It opens the sheet by its ID.
var SHEET_ID = '1BD_XIhQW6d4w4dnrcM17wYgv6hZqdx7mTsAIYgUOC7M';     // "Call Tracker"
var TAB = 'InterviewBot 2026';
var GAP = 2;                        // empty rows between two days
var DAY_HEADING = /^\d{1,2}\/\d/;   // "12/7/2026 Monday", also typed ones like "12/0920206" in column A

function doPost(e) {
  var out;
  try { out = writeDay_(JSON.parse(e.postData.contents)); }
  catch (err) { out = { ok: false, error: String(err && err.message || err) }; }
  return ContentService.createTextOutput(JSON.stringify(out)).setMimeType(ContentService.MimeType.JSON);
}

function writeDay_(p) {
  var secret = PropertiesService.getScriptProperties().getProperty('SECRET');
  if (!secret || p.secret !== secret) return { ok: false, error: 'Wrong key: SECRET in the script properties and SHEET_SYNC_SECRET in Vercel must be the same' };
  if (!p.title || !p.rows || !p.rows.length) return { ok: false, error: 'Nothing to write' };
  var lock = LockService.getScriptLock();
  lock.waitLock(30000);
  try {
    var sh = SpreadsheetApp.openById(SHEET_ID).getSheetByName(TAB);
    if (!sh) return { ok: false, error: 'Tab "' + TAB + '" not found' };
    var last = sh.getLastRow();
    var cells = last ? sh.getRange(1, 1, last, 6).getDisplayValues() : [];
    var plan = planBlock_(cells, p.title, GAP);
    var n = p.rows.length + 1;      // heading + rows
    if (plan.oldEnd) {               // replace the day where it is
      sh.deleteRows(plan.start, plan.oldEnd - plan.start + 1);
      sh.insertRowsBefore(plan.start, n);
    } else if (plan.start + n - 1 > sh.getMaxRows()) {
      sh.insertRowsAfter(sh.getMaxRows(), plan.start + n - 1 - sh.getMaxRows());
    }
    var values = [['', p.title, '', '', '', '']].concat(p.rows.map(function (r) { return r.slice(0, 6); }));
    var range = sh.getRange(plan.start, 1, n, 6);
    range.setNumberFormat('@');      // plain text: lines are never read as dates or formulas
    range.setValues(values);
    sh.getRange(plan.start, 2).setFontWeight('bold');
    sh.getRange(plan.start + ':' + plan.start).addDeveloperMetadata('portalDay', JSON.stringify({ sent: new Date().toISOString(), by: p.by || '' }));   // new calls may be added to this day
    return { ok: true, row: plan.start, replaced: !!plan.oldEnd };
  } finally { lock.releaseLock(); }
}

/**
 * Where the day goes. cells: display values of columns A to F (row 1 first).
 * Same heading found: { start: its row, oldEnd: the last row of that day (its empty rows after it are kept) }.
 * Otherwise: { start: GAP empty rows after the last row with something in it }.
 */
function planBlock_(cells, title, gap) {
  var t = String(title).trim(), h = -1, lastUsed = 0, i;
  var used = function (r) { return (cells[r] || []).some(function (v) { return String(v || '').trim() !== ''; }); };
  var cell = function (r, c) { return String((cells[r] || [])[c] || '').trim(); };
  for (i = 0; i < cells.length; i++) {
    if (used(i)) lastUsed = i + 1;
    if (h < 0 && cell(i, 1) === t) h = i;
  }
  if (h < 0) return { start: lastUsed ? lastUsed + gap + 1 : 1, oldEnd: 0 };
  var end = cells.length;            // up to the next day heading (in A or B), or the end of the tab
  for (i = h + 1; i < cells.length; i++) {
    if (DAY_HEADING.test(cell(i, 0)) || DAY_HEADING.test(cell(i, 1))) { end = i; break; }
  }
  while (end > h + 1 && !used(end - 1)) end--;   // keep the empty rows between days
  return { start: h + 1, oldEnd: end };
}

/* ======================= The tab follows the portal (every 5 minutes) =======================
 * Run installTrigger() once from the editor (Run ▶). Every 5 minutes, syncPortal() asks the portal for the calls of the
 * days shown in the tab (7 days back to 7 days ahead) and, in each day's block:
 *   F  the call's Tool Drive person · "Cancelled" · "Support needed" (nobody on it). Left as it is when it already names the
 *      same person ("Karthik N" for Karthik Nimmala), for rescheduled calls, and when nobody is on the call.
 *   E  rewritten with the call's current line when its time, client, role, round, type or duration changes in the portal.
 *   new calls  a call of that day that is not in the block gets a row at the end of the block: its details line in B, and for
 *      a Pradeep Anna call also D, E and F. Only in days written by "Send to Google Sheet" (hand-made days are not added to).
 * Column B (as pasted), status and feedback are never written. Each row remembers its call in hidden developer metadata
 * (key "portal"), so a call whose time changes is still the same row.
 * Script properties: PORTAL_URL = the portal's address (for example https://….vercel.app), SECRET as above.
 */
var SYNC_DAYS = 7, SYNC_ROWS = 2500, SHEET_TEAM = /pradeep/i, SYNC_BUDGET_MS = 270000;   // stop after 4½ minutes, go on next run

function installTrigger() {
  ScriptApp.getProjectTriggers().forEach(function (t) {
    if (t.getHandlerFunction() === 'syncPortal' || t.getHandlerFunction() === 'syncToolDrives') ScriptApp.deleteTrigger(t);
  });
  ScriptApp.newTrigger('syncPortal').timeBased().everyMinutes(5).create();
  Logger.log('Sheet follows the portal every 5 minutes. First run now: ' + JSON.stringify(syncPortal()));
}
function syncToolDrives() { return syncPortal(); }    // the trigger name used before

function syncPortal() {
  var props = PropertiesService.getScriptProperties(), base = String(props.getProperty('PORTAL_URL') || '').replace(/\/+$/, ''), secret = props.getProperty('SECRET');
  if (!base || !secret) return { ok: false, error: 'Set PORTAL_URL and SECRET in the script properties' };
  var lock = LockService.getScriptLock();
  if (!lock.tryLock(20000)) return { ok: false, error: 'busy: another run is still working (see Executions); the next run continues' };
  var t0 = Date.now(), late = function () { return Date.now() - t0 > SYNC_BUDGET_MS; }, partial = false;
  try {
    var sh = SpreadsheetApp.openById(SHEET_ID).getSheetByName(TAB);
    var last = sh.getLastRow(), first = Math.max(1, last - SYNC_ROWS + 1);
    if (!last) return { ok: true, changed: 0 };
    var cells = sh.getRange(first, 1, last - first + 1, 6).getDisplayValues();
    var today = Utilities.formatDate(new Date(), 'Asia/Kolkata', 'yyyy-MM-dd');
    var blocks = dayBlocks_(cells).filter(function (b) { return Math.abs(dayDiff_(b.date, today)) <= SYNC_DAYS; });
    if (!blocks.length) return { ok: true, changed: 0 };
    var res = UrlFetchApp.fetch(base + '/app/api/sheet-calls', { method: 'post', contentType: 'application/json', muteHttpExceptions: true,
      payload: JSON.stringify({ secret: secret, days: blocks.map(function (b) { return b.date; }) }) });
    var out = JSON.parse(res.getContentText());
    if (!out.ok) return { ok: false, error: out.error };

    // the hidden links: row → { b: { id, sig }, d: { id, sig } }; heading rows of days sent by the portal: "portalDay"
    var links = {}, sentDays = {};
    sh.createDeveloperMetadataFinder().withKey('portal').find().forEach(function (md) {
      var r = md.getLocation().getRow().getRow();
      if (r < first + blocks[0].from - 1) { md.remove(); return; }          // older days: no longer needed
      try { links[r] = { md: md, v: JSON.parse(md.getValue()) }; } catch (e) { md.remove(); }
    });
    sh.createDeveloperMetadataFinder().withKey('portalDay').find().forEach(function (md) { sentDays[md.getLocation().getRow().getRow()] = true; });

    var stats = { f: 0, e: 0, added: 0 };
    blocks.slice().reverse().forEach(function (b) {                         // bottom up: added rows do not move the days above
      if (late()) { partial = true; return; }                                 // Google stops a run after 6 minutes: the next run goes on
      var top = first + b.from, rows = [];
      for (var i = b.from; i <= b.to; i++) {
        var c = cells[i], r = first + i;
        rows.push({ r: r, a: c[0], b: c[1], d: c[3], e: c[4], f: c[5], link: links[r] ? links[r].v : null });
      }
      var sent = !!sentDays[top - 1];
      var plan = planSync_(rows, out.calls.filter(function (c) { return c.date === b.date; }), sent);
      plan.cells.forEach(function (x) { sh.getRange(x.r, x.col).setNumberFormat('@').setValue(x.value); stats[x.col === 6 ? 'f' : 'e']++; });
      // links: the Tool Drive rows always (E and F follow their call); the details lines only in days sent by the portal (needed to add new calls)
      plan.links.forEach(function (x) {
        var v = sent ? x.value : (x.value.d ? { d: x.value.d } : null);
        if (!v || late()) { if (v) partial = true; return; }
        setLink_(sh, links, x.r, v);
      });
      if (late()) { partial = true; return; }                                 // add new calls only after the whole day is linked
      // new calls: after the last B line / the last D line of the block; a row is added at the end of the block when needed
      var end = first + b.to, lastB = top - 1, lastD = top - 1;
      rows.forEach(function (x) { if (x.a || x.b) lastB = x.r; if (x.d || x.e || x.f) lastD = x.r; });
      var num = rows.reduce(function (m, x) { return /^\d+$/.test(x.a) ? Math.max(m, +x.a) : m; }, 0);
      var room = function (row) { if (row > end) { sh.insertRowAfter(end); end++; } return row; };
      plan.addB.forEach(function (c) {
        var r = room(++lastB);
        sh.getRange(r, 1, 1, 2).setNumberFormat('@').setValues([[String(++num), c.line]]);
        setLink_(sh, links, r, Object.assign({}, links[r] ? links[r].v : {}, { b: { id: c.id, sig: c.sig } }));
        stats.added++;
      });
      plan.addD.forEach(function (c) {
        var r = room(++lastD);
        sh.getRange(r, 4, 1, 3).setNumberFormat('@').setValues([[c.tdLine, c.line, wantF_(c, '') || '']]);
        setLink_(sh, links, r, Object.assign({}, links[r] ? links[r].v : {}, { d: { id: c.id, sig: c.sig } }));
      });
    });
    return { ok: true, changedF: stats.f, changedE: stats.e, added: stats.added, days: blocks.length, seconds: Math.round((Date.now() - t0) / 1000),
      more: partial ? 'not finished: the next run (in 5 minutes) goes on' : undefined };
  } finally { lock.releaseLock(); }
}
function setLink_(sh, links, r, v) {
  var s = JSON.stringify(v);
  if (links[r] && JSON.stringify(links[r].v) === s) return;
  if (links[r] && links[r].md) { links[r].md.setValue(s); links[r].v = v; return; }
  var range = sh.getRange(r + ':' + r);
  if (links[r]) range.getDeveloperMetadata().forEach(function (m) { if (m.getKey() === 'portal') m.remove(); });   // added in this run
  range.addDeveloperMetadata('portal', s);
  links[r] = { md: null, v: v };
}

/**
 * What to change in one day block. rows: [{ r, a, b, d, e, f, link: { b: { id, sig }, d: { id, sig } } | null }];
 * calls: the portal's calls of that day; canAdd: the day was written by the portal (new calls may be added).
 * Returns { cells: [{ r, col, value }], links: [{ r, value }], addB: [call], addD: [call] }.
 */
function planSync_(rows, calls, canAdd) {
  var byId = {}, out = { cells: [], links: [], addB: [], addD: [] }, used = { b: {}, d: {} };
  calls.forEach(function (c) { byId[c.id] = c; });
  var nextOf = function (id) {        // a call rescheduled in Call Pilots: its new call
    var n = calls.filter(function (c) { return c.prev === id; }).pop();
    return n ? (n.status === 'Rescheduled' ? nextOf(n.id) || n : n) : null;
  };
  var linked = function (l) {
    if (!l) return null;
    var c = byId[l.id];
    if (!c || c.status === 'Rescheduled') c = nextOf(l.id) || c;
    return c || null;
  };
  // 1. rows that already know their call; 2. the others by time and name (calls not taken yet)
  rows.forEach(function (x) {
    var l = x.link || {};
    x.cb = linked(l.b); x.cd = linked(l.d);
    if (x.cb) used.b[x.cb.id] = 1;
    if (x.cd) used.d[x.cd.id] = 1;
  });
  rows.forEach(function (x) {
    if (!x.cb && x.b) { x.cb = matchCall_(x.b, calls.filter(function (c) { return !used.b[c.id]; })); if (x.cb) used.b[x.cb.id] = 1; }
    if (!x.cd && x.d) { x.cd = matchCall_(x.d, calls.filter(function (c) { return !used.d[c.id]; })); if (x.cd) used.d[x.cd.id] = 1; }
  });
  rows.forEach(function (x) {
    var l = x.link || {}, v = {};
    if (x.cb) v.b = { id: x.cb.id, sig: l.b && l.b.id === x.cb.id ? l.b.sig : x.cb.sig };
    if (x.cd) {
      var known = l.d && l.d.id === x.cd.id ? l.d.sig : (l.d ? '' : x.cd.sig);     // a new link: E is the pasted line, as it is
      if (known !== x.cd.sig && x.cd.line !== x.e) out.cells.push({ r: x.r, col: 5, value: x.cd.line });
      v.d = { id: x.cd.id, sig: x.cd.sig };
      var want = wantF_(x.cd, x.f);
      if (want !== null && want !== x.f) out.cells.push({ r: x.r, col: 6, value: want });
    }
    if ((v.b || v.d) && JSON.stringify(v) !== JSON.stringify(x.link || {})) out.links.push({ r: x.r, value: v });
  });
  if (canAdd) calls.forEach(function (c) {
    if (used.b[c.id] || used.d[c.id] || c.status === 'Cancelled' || c.status === 'Rescheduled') return;
    out.addB.push(c);
    if (SHEET_TEAM.test(c.team || '')) out.addD.push(c);
  });
  return out;
}

/** Day blocks in the rows read: { date: "2026-12-10", from, to } (row indexes inside cells). */
function dayBlocks_(cells) {
  var out = [], cur = null;
  for (var i = 0; i < cells.length; i++) {
    var a = String(cells[i][0] || '').trim(), b = String(cells[i][1] || '').trim();
    var m = /^(\d{1,2})\/(\d{1,2})\/(\d{4})\b/.exec(b);
    if (m || DAY_HEADING.test(a) || DAY_HEADING.test(b)) {
      if (cur) out.push(cur);
      cur = m ? { date: m[3] + '-' + ('0' + m[1]).slice(-2) + '-' + ('0' + m[2]).slice(-2), from: i + 1, to: i } : null;
      continue;
    }
    if (cur) cur.to = i;
  }
  if (cur) out.push(cur);
  return out.filter(function (x) { return x.to >= x.from; });
}
function dayDiff_(a, b) { return Math.round((Date.parse(a + 'T00:00:00Z') - Date.parse(b + 'T00:00:00Z')) / 86400000); }

/** "Mathew kodavalli (United Kingdom) - 7:45 (Dhruva)" or a details line → the call at 7:45 (AM or PM) with the closest name, or null. */
function matchCall_(line, calls) {
  var t = /(\d{1,2})[:.](\d{2})/.exec(line);
  if (!t) return null;
  var min = ((+t[1]) * 60 + (+t[2])) % 720;
  // the name: before the time, up to the first dash ("Name (UK) – Interview – Client – 2:45 PM", "Name (UK) - 7:45")
  var name = line.slice(0, t.index).split(/\s[-–—]+\s|[–—]/)[0].replace(/\([^)]*\)/g, ' ');
  var best = null, score = 0;
  calls.forEach(function (c) {
    var p = String(c.time || '').split(':');
    if (p.length < 2 || ((+p[0]) * 60 + (+p[1])) % 720 !== min) return;
    var s = nameScore_(name, c.name);
    if (s > score) { best = c; score = s; }
  });
  return best;
}
function words_(s) { return String(s || '').toLowerCase().replace(/[^a-z ]/g, ' ').split(/\s+/).filter(Boolean); }
/** 0 = another person; higher = closer. Every word of the shorter name is in the other one (prefix or initial), or same first name. */
function nameScore_(a, b) {
  var A = words_(a), B = words_(b);
  if (!A.length || !B.length) return 0;
  if (A.join('') === B.join('')) return 100;
  var S = A.length <= B.length ? A : B, L = S === A ? B : A, hit = 0;
  S.forEach(function (w) {
    if (L.some(function (x) { return x === w || (w.length === 1 || x.length === 1 ? x[0] === w[0] : (w.length >= 3 && x.indexOf(w) === 0) || (x.length >= 3 && w.indexOf(x) === 0)); })) hit++;
  });
  if (hit === S.length) return 10 + hit;
  return A[0] === B[0] ? 5 : 0;
}
/** "Karthik N" and "Karthik Nimmala", "Pradeep Anna" and "Pradeep": the same person. */
function samePerson_(a, b) {
  var clean = function (s) { return words_(s).filter(function (w) { return ['anna', 'annaya', 'garu', 'sir'].indexOf(w) < 0; }); };
  var A = clean(a), B = clean(b);
  if (!A.length || !B.length) return false;
  if (A.join('') === B.join('')) return true;
  return A[0] === B[0] && (A.length < 2 || B.length < 2 || A[1][0] === B[1][0]);
}
/** What F should show for this call (null: leave F as it is). */
function wantF_(call, f) {
  if (call.status === 'Cancelled') return 'Cancelled';
  if (call.status === 'Rescheduled') return null;
  if (call.td) return f && samePerson_(f, call.td) ? null : call.td;
  if (call.support) return 'Support needed';
  return null;
}
