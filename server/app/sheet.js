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

/* A call written the way the sheet's lines are written (for calls added later and for column E when a call changes):
   details  "Tara Singh (UK) – Interview – Auralia - Data Analyst – 2:45 PM IST – Duration: 30 Mins (1st Round)"
   list     "Tara Singh (UK) - 2:45 (Dhruva)" */
function countryCode(loc) {
  const l = String(loc || "").trim().toLowerCase();
  if (!l || /\b(us|usa|united states|america)\b/.test(l)) return "";
  if (/\b(uk|united kingdom|england|scotland|wales|britain|london)\b/.test(l)) return "UK";
  if (/\b(ireland|ir|ie|dublin)\b/.test(l)) return "IR";
  return String(loc).trim();
}
function time12(t, ampm) {
  const [h, m] = String(t || "").split(":").map(Number);
  if (isNaN(h)) return "";
  return (h % 12 || 12) + ":" + String(m || 0).padStart(2, "0") + (ampm ? (h < 12 ? " AM" : " PM") : "");
}
function roundText(r) {
  if (r === "Final") return "Final Round";
  const n = +String(r || "").replace(/\D/g, "");
  if (!n) return r || "";
  return n + (n % 100 >= 11 && n % 100 <= 13 ? "th" : ["th", "st", "nd", "rd"][n % 10] || "th") + " Round";
}
function detailsLine(c) {
  const cc = countryCode(c.loc);
  return c.name + (cc ? " (" + cc + ")" : "") + " – " + (c.type || "Interview") + " – " + c.client + (c.role ? " - " + c.role : "") +
    (c.time ? " – " + time12(c.time, true) + " IST" : "") + " – Duration: " + (c.dur || 60) + " Mins (" + roundText(c.round) + ")";
}
function toolDriveLine(c) {
  const cc = countryCode(c.loc);
  return c.name + (cc ? " (" + cc + ")" : "") + " - " + time12(c.time, false) + (c.td ? " (" + c.td + ")" : "");
}

/** Same key, compared without leaking its length or content through timing. */
function sameKey(a, b) {
  const x = Buffer.from(String(a || "")), y = Buffer.from(String(b || ""));
  return x.length === y.length && x.length > 0 && require("crypto").timingSafeEqual(x, y);
}

function createSheetSync({ url, secret, fetchImpl, log, rest }) {
  const f = fetchImpl || fetch;
  return {
    configured: () => !!(url && secret),
    /**
     * The sheet's script asks every 5 minutes for the calls of the list days it shows (POST /app/api/sheet-calls,
     * { secret, days: ["2026-12-10", …] }), to keep column F (Tool Drive) in step with the portal.
     * Answer: [{ date, name, time: "HH:MM", td, status, support }] for every call of those days.
     */
    async calls(body) {
      if (!secret) { const e = new Error("SHEET_SYNC_SECRET is not set"); e.status = 503; throw e; }
      if (!sameKey(body && body.secret, secret)) { const e = new Error("Wrong key"); e.status = 401; throw e; }
      const days = [...new Set((Array.isArray(body.days) ? body.days : []).map(String))].filter(d => /^\d{4}-\d{2}-\d{2}$/.test(d)).slice(0, 14);
      if (!days.length) return { ok: true, calls: [] };
      const iv = await rest("GET", "interviews?select=id,candidate_id,client_id,interview_date,interview_time,interview_status,tool_drive,tool_drive_member_id," +
        "co_flags,call_team,call_type,duration_minutes,round,role,rescheduled_from&interview_date=in.(" + days.join(",") + ")&order=interview_date,interview_time,id");
      const byIds = async (table, cols, list) => {
        const m = new Map(), ids = [...new Set(list.filter(x => x != null))];
        for (let i = 0; i < ids.length; i += 150) (await rest("GET", table + "?select=" + cols + "&id=in.(" + ids.slice(i, i + 150).join(",") + ")")).forEach(r => m.set(r.id, r));
        return m;
      };
      const cands = await byIds("candidates", "id,name,location", iv.map(x => x.candidate_id));
      const clients = await byIds("clients", "id,name", iv.map(x => x.client_id));
      const members = await byIds("team_members", "id,call_pilot_team", iv.map(x => x.tool_drive_member_id));
      return { ok: true, calls: iv.map(x => {
        const c = cands.get(x.candidate_id) || {}, m = members.get(x.tool_drive_member_id) || {};
        const call = { id: x.id, date: x.interview_date, name: c.name || "", loc: c.location || "", time: String(x.interview_time || "").slice(0, 5),
          td: x.tool_drive || "", status: x.interview_status, support: (x.co_flags || []).includes("support_needed"),
          team: x.call_team || m.call_pilot_team || "", client: (clients.get(x.client_id) || {}).name || "", role: x.role || "", round: x.round || "",
          type: x.call_type || "Interview", dur: x.duration_minutes || 60, prev: x.rescheduled_from || null };
        return Object.assign(call, { line: detailsLine(call), tdLine: toolDriveLine(call), sig: [call.time, call.client, call.role, call.round, call.type, call.dur].join("|") });
      }) };
    },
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

module.exports = { createSheetSync, checkDay, sameKey, detailsLine, toolDriveLine };
