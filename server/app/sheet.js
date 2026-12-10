"use strict";
/**
 * Coordinator Portal → Google Sheet ("Send to Google Sheet" in Interviews > Paste & Import).
 *
 * The page sends one list day: { date: "2026-12-10", title: "12/10/2026 Thursday", rows: [[A, B, C, D, E, F], …] }.
 * This module checks it and passes it to the Apps Script web app of the sheet (scripts/google-sheet/InterviewBot.gs),
 * which writes the day's block in the "InterviewBot 2026" tab. The shared key stays on the server.
 *
 * Settings (Vercel → Project → Settings → Environment Variables):
 *   SHEET_SYNC_URL     the web app address of the Apps Script (…/exec)
 *   SHEET_SYNC_SECRET  the same key as SECRET in the script's properties
 */
const MAX_ROWS = 400, MAX_CELL = 2000;

function checkDay(body) {
  const b = body || {};
  if (!/^\d{4}-\d{2}-\d{2}$/.test(String(b.date || ""))) throw new Error("Missing or wrong date");
  if (!/^\d{1,2}\/\d{1,2}\/\d{4} [A-Z][a-z]+day$/.test(String(b.title || ""))) throw new Error("Missing or wrong day heading");
  if (!Array.isArray(b.rows) || !b.rows.length) throw new Error("Nothing to send");
  if (b.rows.length > MAX_ROWS) throw new Error("Too many rows (" + b.rows.length + ")");
  const rows = b.rows.map((r, i) => {
    if (!Array.isArray(r) || r.length !== 6) throw new Error("Row " + (i + 1) + " is not six cells");
    return r.map(v => {
      const s = String(v == null ? "" : v);
      if (s.length > MAX_CELL) throw new Error("Row " + (i + 1) + " has a cell that is too long");
      return s;
    });
  });
  return { date: b.date, title: b.title, rows };
}

function createSheetSync({ url, secret, fetchImpl, log }) {
  const f = fetchImpl || fetch;
  return {
    configured: () => !!(url && secret),
    async send(user, body) {
      if (!url || !secret) { const e = new Error("The Google Sheet is not connected yet (SHEET_SYNC_URL / SHEET_SYNC_SECRET are not set)"); e.status = 503; throw e; }
      const day = checkDay(body);
      const ctl = new AbortController(), timer = setTimeout(() => ctl.abort(), 45000);
      let res, text;
      try {
        // Apps Script runs doPost on this request, then answers with a redirect to the result (fetch follows it)
        res = await f(url, { method: "POST", headers: { "Content-Type": "text/plain;charset=utf-8" }, redirect: "follow", signal: ctl.signal,
          body: JSON.stringify(Object.assign({ secret, by: user && user.email || "" }, day)) });
        text = await res.text();
      } catch (e) {
        const err = new Error(e.name === "AbortError" ? "The Google Sheet did not answer in time" : "Could not reach the Google Sheet: " + e.message); err.status = 502; throw err;
      } finally { clearTimeout(timer); }
      let out = null;
      try { out = JSON.parse(text); } catch (e) { /* an HTML page: the script is not deployed for "Anyone" or the address is wrong */ }
      if (!out) { if (log) log.error("[sheet] not JSON " + res.status + ": " + String(text).slice(0, 200)); const e = new Error("The Google Sheet script did not answer properly. Check its deployment (access: Anyone)."); e.status = 502; throw e; }
      if (!out.ok) { const e = new Error(out.error || "The Google Sheet refused the update"); e.status = 502; throw e; }
      return { ok: true, row: out.row, replaced: !!out.replaced, rows: day.rows.length };
    }
  };
}

module.exports = { createSheetSync, checkDay };
