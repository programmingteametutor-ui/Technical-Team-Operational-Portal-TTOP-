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

/* ======================= Column F follows the portal (every 5 minutes) =======================
 * Run installTrigger() once from the editor (Run ▶). Every 5 minutes, syncToolDrives() asks the portal for the calls
 * of the days shown in the tab (7 days back to 7 days ahead) and sets column F of each Tool Drive row (column D):
 *   the call's Tool Drive person · "Cancelled" for a cancelled call · "Support needed" when nobody has it and it needs support.
 * F is left as it is when it already names the same person ("Karthik N" for Karthik Nimmala, "Pradeep Anna" for Pradeep),
 * for rescheduled calls, and when no call matches the row. Only column F is written.
 * Script properties: PORTAL_URL = the portal's address (for example https://….vercel.app), SECRET as above.
 */
var SYNC_DAYS = 7, SYNC_ROWS = 2500;

function installTrigger() {
  ScriptApp.getProjectTriggers().forEach(function (t) { if (t.getHandlerFunction() === 'syncToolDrives') ScriptApp.deleteTrigger(t); });
  ScriptApp.newTrigger('syncToolDrives').timeBased().everyMinutes(5).create();
  Logger.log('Column F sync: every 5 minutes. First run now: ' + JSON.stringify(syncToolDrives()));
}

function syncToolDrives() {
  var props = PropertiesService.getScriptProperties(), base = String(props.getProperty('PORTAL_URL') || '').replace(/\/+$/, ''), secret = props.getProperty('SECRET');
  if (!base || !secret) return { ok: false, error: 'Set PORTAL_URL and SECRET in the script properties' };
  var lock = LockService.getScriptLock();
  if (!lock.tryLock(20000)) return { ok: false, error: 'busy' };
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
    var changed = 0;
    blocks.forEach(function (b) {
      var calls = out.calls.filter(function (c) { return c.date === b.date; }), col = [], any = false;
      for (var r = b.from; r <= b.to; r++) {
        var f = cells[r][5], want = null, m = cells[r][3] ? matchCall_(cells[r][3], calls) : null;
        if (m) want = wantF_(m, f);
        if (want !== null && want !== f) { any = true; changed++; }
        col.push([want !== null ? want : f]);
      }
      if (any) sh.getRange(first + b.from, 6, col.length, 1).setNumberFormat('@').setValues(col);
    });
    return { ok: true, changed: changed, days: blocks.length };
  } finally { lock.releaseLock(); }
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

/** "Mathew kodavalli (United Kingdom) - 7:45 (Dhruva)" → the call at 7:45 (AM or PM) with the closest name, or null. */
function matchCall_(line, calls) {
  var t = /(\d{1,2})[:.](\d{2})/.exec(line);
  if (!t) return null;
  var min = ((+t[1]) * 60 + (+t[2])) % 720;
  var name = line.slice(0, t.index).replace(/\([^)]*\)/g, ' ').replace(/[-–—:]+\s*$/, '');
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
