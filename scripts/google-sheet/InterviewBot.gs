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
