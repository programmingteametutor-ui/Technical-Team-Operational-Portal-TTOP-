// TTOP Portal: Coverage Desk -> TTOP interviews sync.
// Coverage Desk (a separate app) keeps the day's calls in its own MySQL database: candidate, company,
// date, time, round, duration, the driving person (= Tool Drive) and a Rescheduled / Cancelled tag.
// This job reads those calls (READ ONLY) and brings TTOP's interviews up to date:
//   - a call that is already in TTOP updates its interview: date, time, duration, Tool Drive, and
//     Cancelled / Rescheduled;
//   - a call that is not in TTOP yet is added as a new interview (a new candidate or client is
//     created, and the card asks to check it, same as the Google Doc sync).
// Each call is remembered (coverage_sync_links), so the next run updates the same interview. A value is
// only sent again when it changes in Coverage Desk, so an edit made in TTOP afterwards is kept.
// TTOP's own database rules still run, so incentives follow the changes (round progression, Tool Drive).
//
// Called every 30 minutes by Supabase pg_cron (supabase/migrations/20261207000003_coverage_sync_schedule.sql)
// or from the "Coverage Desk" buttons on TTOP's Auto Sync page (admins only).
// Preview without changing anything: /api/sync-coverage?dry=1
//
// Environment variables (Vercel > Project > Settings > Environment Variables), the same database
// values Coverage Desk uses (its DB_HOST, DB_PORT, ...). A SELECT-only MySQL user is best:
//   CD_DB_HOST, CD_DB_PORT, CD_DB_USER, CD_DB_PASSWORD, CD_DB_NAME, CD_DB_CA_CERT (optional)
//   SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, CRON_SECRET   already used by the doc sync
'use strict';
const { h } = require('./sync-doc');
const { rest, all, listDays, allowed, candFind, clientCanon, clientsAll, nm, clean, tcase, istDate, istStamp, pad } = h;

/* ---------- Coverage Desk values -> TTOP values ---------- */
const WORDS = { first: 1, second: 2, third: 3, fourth: 4, fifth: 5 };
// "1st", "2nd Round", "Round 3", "Final", "Loop"; empty = Round 1. Anything else (e.g. "Assessment") = null (not synced).
function cdRound(t) {
  const s = String(t || '').toLowerCase().trim();
  if (!s) return 'Round 1';
  if (/final/.test(s)) return 'Final';
  if (/\bloop\b/.test(s)) return 'Loop';
  const d = /(\d{1,2})/.exec(s); if (d && +d[1] >= 1 && +d[1] <= 20) return 'Round ' + (+d[1]);
  const w = /\b(first|second|third|fourth|fifth)\b/.exec(s); if (w) return 'Round ' + WORDS[w[1]];
  return null;
}
// "2:00 PM", "2 pm", "14:30" -> "14:00" / "14:30"; anything else -> ''
function cdTime(t) {
  const s = String(t || '');
  const a = /(\d{1,2})(?:\s*[:.]\s*(\d{2}))?\s*([ap])\.?\s*m\b/i.exec(s);
  if (a) { let hr = +a[1]; const p = a[3].toLowerCase(); if (hr > 12) return ''; if (p == 'p' && hr < 12) hr += 12; if (p == 'a' && hr == 12) hr = 0; return pad(hr) + ':' + (a[2] || '00') }
  const b = /^\s*([01]?\d|2[0-3]):([0-5]\d)\b/.exec(s); return b ? pad(+b[1]) + ':' + b[2] : '';
}
// "30 mins", "1 hr", "1.5 hrs", "1 hr 30 mins", "45" -> minutes (5..600), default 60
function cdDur(t) {
  const s = String(t || ''), hr = /(\d+(?:\.\d+)?)\s*(?:h|hrs?|hours?)\b/i.exec(s), mn = /(\d+)\s*m(?:in|ins|inutes?)?\b/i.exec(s);
  let m = (hr ? Math.round(hr[1] * 60) : 0) + (mn ? +mn[1] : 0);
  if (!m && /^\s*\d+\s*$/.test(s)) m = +s;
  return m >= 5 && m <= 600 ? m : 60;
}
const cdStatus = s => /cancel/i.test(s || '') ? 'Cancelled' : /resched/i.test(s || '') ? 'Rescheduled' : '';
// Tool Drive / Technical POC as a team member's full name when it clearly is one; otherwise as written
// (TTOP also understands aliases and team names such as "HYD Team").
function member(v, team) {
  const s = String(v || '').trim(); if (!s) return null;
  const ex = team.find(t => nm(t.name) == nm(s)); if (ex) return ex;
  const f = team.filter(t => nm(t.name.split(' ')[0]) == nm(s)); return f.length == 1 ? f[0] : null;
}
const tdName = (v, team) => { const s = String(v || '').trim(); if (!s) return ''; const m = member(s, team); return m ? m.name : s };
const addDays = (d, n) => new Date(Date.parse(d + 'T00:00:00Z') + n * 864e5).toISOString().slice(0, 10);

/* ---------- Coverage Desk database (read only) ---------- */
async function readCallsMysql(from, to) {
  const e = process.env;
  if (!e.CD_DB_HOST || !e.CD_DB_USER || !e.CD_DB_NAME) throw new Error('Coverage Desk is not connected yet. In Vercel add CD_DB_HOST, CD_DB_PORT, CD_DB_USER, CD_DB_PASSWORD and CD_DB_NAME (the same database values Coverage Desk uses), then Redeploy.');
  const mysql = require('mysql2/promise');
  const db = await mysql.createConnection({
    host: e.CD_DB_HOST, port: +(e.CD_DB_PORT || 3306), user: e.CD_DB_USER, password: e.CD_DB_PASSWORD || '', database: e.CD_DB_NAME,
    ssl: e.CD_DB_CA_CERT ? { ca: e.CD_DB_CA_CERT.replace(/\\n/g, '\n') } : { rejectUnauthorized: false }, connectTimeout: 10000
  });
  try {
    await db.query('SET SESSION TRANSACTION READ ONLY');
    const sel = "SELECT c.id, DATE_FORMAT(c.call_date, '%Y-%m-%d') AS d, c.time_text AS time, c.candidate, c.company, c.round_text AS round, c.duration";
    try {
      const [rows] = await db.query({ sql: sel + `, c.role, c.technical_poc, c.is_onsite, cs.status, cdp.driving_person
          FROM calls c LEFT JOIN call_status cs ON cs.call_id = c.id LEFT JOIN call_driving_person cdp ON cdp.call_id = c.id
         WHERE c.call_date BETWEEN ? AND ? ORDER BY c.call_date, c.created_at`, timeout: 25000 }, [from, to]);
      return rows;
    } catch (er) {
      if (!/doesn't exist|Unknown column/i.test(er.message || '')) throw er;   // older Coverage Desk without the status / driving person tables
      const [rows] = await db.query({ sql: sel + " FROM calls c WHERE c.call_date BETWEEN ? AND ? ORDER BY c.call_date, c.created_at", timeout: 25000 }, [from, to]);
      return rows;
    }
  } finally { await db.end().catch(() => { }) }
}

/* ---------- The sync ---------- */
const FIELDS = ['interview_date', 'interview_time', 'duration_minutes', 'tool_drive'];
async function runCoverageSync({ dry = false, readCalls = readCallsMysql, from, to } = {}) {
  const today = istDate(Date.now() - 6 * 3600e3), sheetDate = istDate(Date.now()), now = new Date();
  from = from || addDays(today, -7); to = to || addDays(today, 60);
  const [calls, team, cls, cands, ivs, links, coDays] = await Promise.all([
    readCalls(from, to), all('team_members', 'id,name'), clientsAll(), all('candidates', 'id,name,technical_poc_id'),
    all('interviews', 'id,candidate_id,client_id,role,round,interview_date,interview_time,duration_minutes,interview_status,tool_drive'),
    all('coverage_sync_links', 'id,call_id,interview_id,last'), listDays(from)
  ]);
  const tName = id => (team.find(t => t.id == id) || {}).name || '';
  const C = cands.map(c => ({ ...c, pocName: tName(c.technical_poc_id) })), CL = cls.slice();
  const I = ivs.map(x => ({ ...x, interview_time: (x.interview_time || '').slice(0, 5) })), byId = new Map(I.map(x => [x.id, x]));
  const roleList = [...new Set(I.map(x => String(x.role || '').trim()).filter(Boolean))];
  const linkBy = new Map(links.map(l => [l.call_id, l])), taken = new Set(links.filter(l => l.interview_id).map(l => l.interview_id));
  const S = { from, to, calls: calls.length, updated: 0, added: 0, unchanged: 0, newCands: 0, newClients: 0, notAdded: 0, skipped: 0, failed: 0, roundDiffers: 0, errors: [], changes: [], notes: [] };
  const linkRows = []; let fake = -1;
  const label = (cand, cli, rd, d, t) => `${cand} · ${cli} · ${rd} · ${d}${t ? ' ' + t : ''}`;

  for (const call of calls) {
    const cand = tcase(String(call.candidate || '')), comp = String(call.company || '').replace(/\s+/g, ' ').trim(), round = cdRound(call.round);
    if (!cand || !comp || !call.d) { S.skipped++; S.notes.push(`Not synced: ${cand || '?'} · ${comp || '?'}: ${!comp ? 'company' : !cand ? 'candidate' : 'date'} missing in Coverage Desk`); continue }
    if (!round) { S.skipped++; S.notes.push(`Not synced: ${label(cand, comp, call.round, call.d)}: round "${call.round}" is not a TTOP round`); continue }
    // a day saved from the Coordinator's list: its calls come from that list only, Coverage Desk does not add or change them
    if (coDays.has(String(call.d).slice(0, 10))) { S.coordinator = (S.coordinator || 0) + 1; continue }
    const time = cdTime(call.time), st = cdStatus(call.status), td = tdName(call.driving_person, team);
    const want = { interview_date: call.d, interview_time: time || null, duration_minutes: cdDur(call.duration), tool_drive: td || null, interview_status: st || null };
    const link = linkBy.get(String(call.id));
    let x = link && link.interview_id ? byId.get(link.interview_id) : null;
    if (x && x.interview_date && coDays.has(String(x.interview_date).slice(0, 10))) { S.coordinator = (S.coordinator || 0) + 1; continue }   // its call is on a Coordinator day
    const pocM = member(call.technical_poc, team);
    let c = null, cl = null;
    if (!x) {
      c = candFind(cand, C, pocM ? pocM.name : '').c || null;
      const cn = clientCanon(comp, CL.map(k => k.name)); cl = CL.find(k => k.name == cn) || null;
      if (c && cl) {
        const pair = I.filter(i => i.candidate_id == c.id && i.client_id == cl.id && !taken.has(i.id)), mine = pair.filter(i => i.round == round);
        x = (time && mine.find(i => i.interview_date == call.d && i.interview_time == time)) || mine.find(i => i.interview_date == call.d)
          || mine.find(i => i.interview_status == 'Date Pending' && !i.interview_date)
          || pair.find(i => i.interview_date == call.d && (!time || i.interview_time == time)) || null;   // same day, other round in TTOP: never a second interview
      }
    }

    if (x) {
      const last = (link && link.last) || null, patch = {}, diff = {};
      for (const f of FIELDS) {
        const v = want[f]; if (v == null || v === '') continue;
        if ((f == 'interview_date' || f == 'interview_time') && !want.interview_time) continue;   // no time in Coverage Desk: date and time stay as they are
        if (last && last[f] === v) continue;          // unchanged in Coverage Desk since the last sync: a TTOP edit is kept
        const cur = x[f];
        if (f == 'tool_drive' ? nm(cur) != nm(v) : String(cur == null ? '' : cur) !== String(v)) { patch[f] = v; diff[f] = [cur == null ? '' : cur, v] }
      }
      // status: Cancelled / Rescheduled from Coverage Desk; a removed tag or a time for a Date Pending interview makes it Scheduled again
      const d = patch.interview_date || x.interview_date, base = d && d < today ? 'Completed' : 'Scheduled';
      let ns = null;
      if (st && !(last && last.interview_status === st) && x.interview_status != st) ns = st;
      else if (!st && last && last.interview_status && ['Cancelled', 'Rescheduled'].includes(x.interview_status) && x.interview_status == last.interview_status) ns = base;
      else if (!st && x.interview_status == 'Date Pending' && patch.interview_time) ns = base;
      if (ns) { patch.interview_status = ns; diff.interview_status = [x.interview_status, ns] }
      if (x.round != round) { S.roundDiffers++; S.notes.push(`Round differs (TTOP ${x.round}, Coverage Desk ${round}): ${label(cand, comp, x.round, x.interview_date || call.d, x.interview_time)} — not changed`) }
      const what = { id: x.id, call: label(cand, comp, round, call.d, time), changes: diff };
      if (Object.keys(patch).length) {
        if (!dry) {
          try { await rest(`interviews?id=eq.${x.id}`, { method: 'PATCH', body: patch }) }
          catch (e) { S.failed++; S.errors.push(what.call + ': ' + e.message); continue }
        }
        Object.assign(x, patch); S.updated++; S.changes.push(what);
      } else S.unchanged++;
      taken.add(x.id);
      linkRows.push({ call_id: String(call.id), interview_id: x.id > 0 ? x.id : null, last: want, action: Object.keys(patch).length ? 'updated' : 'same', run_at: now.toISOString() });
      continue;
    }

    // not in TTOP: a Cancelled or Rescheduled call is not added (its new call is)
    if (st) { S.notAdded++; continue }
    let newCand = false, newClient = false;
    if (!c) {
      const body = { name: clean(cand), technical_poc_id: pocM ? pocM.id : null };
      if (dry) c = { id: fake--, ...body };
      else {
        try { c = (await rest('candidates', { method: 'POST', body, prefer: 'return=representation' }))[0] }
        catch (e) { S.failed++; S.errors.push(cand + ': ' + e.message); continue }
      }
      c = { ...c, pocName: tName(c.technical_poc_id) }; C.push(c); S.newCands++; newCand = true;
    }
    if (!cl) {
      const cn = clientCanon(comp, CL.map(k => k.name));
      if (dry) cl = { id: fake--, name: cn };
      else {
        try { cl = (await rest('clients', { method: 'POST', body: { name: clean(cn) }, prefer: 'return=representation' }))[0] }
        catch (e) { S.failed++; S.errors.push(cn + ': ' + e.message); continue }
      }
      CL.push(cl); S.newClients++; newClient = true;
    }
    const same = I.filter(i => i.candidate_id == c.id && i.client_id == cl.id && i.round == round && i.round != 'Loop');
    const rs = same.find(i => i.interview_status == 'Rescheduled') || null, dupe = rs ? null : same.find(i => !['Cancelled', 'Rescheduled'].includes(i.interview_status)) || null;
    const role = clean(String(call.role || '').trim()), roleNew = !!role && !roleList.some(q => nm(q) == nm(role));
    const chk = Object.fromEntries(Object.entries({ newCandidate: newCand || undefined, newClient: newClient || undefined, dupe: dupe && dupe.id > 0 ? dupe.id : undefined, src: 'Coverage Desk' }).filter(e => e[1] !== undefined));
    const body = {
      candidate_id: c.id, client_id: cl.id, role: roleNew ? null : role || null,
      interview_date: time ? call.d : null, interview_time: time || null, duration_minutes: want.duration_minutes, round,
      interview_type: call.is_onsite ? 'Onsite' : 'Technical', source: 'Direct', prep_status: 'Pending',
      interview_status: !time ? 'Date Pending' : call.d < today ? 'Completed' : 'Scheduled', tool_drive: td || null,
      notes: clean(['Added from Coverage Desk', !time ? 'Time not in Coverage Desk (' + call.d + (call.time ? ': ' + call.time : '') + ')' : '', roleNew ? 'Role in list: ' + role : ''].filter(Boolean).join(' · ')),
      rescheduled_from: rs && rs.id > 0 ? rs.id : null, sheet_date: sheetDate, import_check: chk
    };
    let id = fake--;
    if (!dry) {
      try { id = (await rest('interviews?select=id', { method: 'POST', body, prefer: 'return=representation' }))[0].id }
      catch (e0) {
        let e = e0;
        if (/import_check/.test(e0.message || '')) { const { import_check, ...b2 } = body; try { id = (await rest('interviews?select=id', { method: 'POST', body: b2, prefer: 'return=representation' }))[0].id; e = null } catch (e1) { e = e1 } }
        if (e) { S.failed++; S.errors.push(label(cand, comp, round, call.d, time) + ': ' + e.message); continue }
      }
    }
    const ph = { id, candidate_id: c.id, client_id: cl.id, role: body.role || '', round, interview_date: body.interview_date, interview_time: body.interview_time || '', duration_minutes: body.duration_minutes, interview_status: body.interview_status, tool_drive: body.tool_drive };
    I.push(ph); byId.set(id, ph); taken.add(id); S.added++;
    S.changes.push({ id: id > 0 ? id : null, call: label(cand, comp, round, call.d, time), added: true, toolDrive: td || '', newCandidate: newCand, newClient });
    linkRows.push({ call_id: String(call.id), interview_id: id > 0 ? id : null, last: want, action: 'added', run_at: now.toISOString() });
  }

  if (!dry) for (let i = 0; i < linkRows.length; i += 500)
    await rest('coverage_sync_links?on_conflict=call_id', { method: 'POST', body: linkRows.slice(i, i + 500), prefer: 'resolution=merge-duplicates,return=minimal' });
  return { S, now };
}

const summary = (S, when) => [
  `Coverage Desk sync at ${when} (calls ${S.from} to ${S.to})`,
  `Interviews updated: ${S.updated} · Added: ${S.added} · Already up to date: ${S.unchanged}`,
  `New candidates: ${S.newCands} · New clients: ${S.newClients}${S.skipped ? ` · Not synced: ${S.skipped}` : ''}${S.coordinator ? ` · Coordinator days, left as they are: ${S.coordinator}` : ''}${S.roundDiffers ? ` · Round differs: ${S.roundDiffers}` : ''}${S.failed ? ` · Failed: ${S.failed}` : ''}`
].join('\n');

module.exports = async (req, res) => {
  const q = req.query || {}, dry = q.dry == '1' || q.dry == 'true';
  const who = await allowed(req);
  if (!who) return res.status(401).json({ ok: false, error: 'Not allowed' });
  const iso = v => /^\d{4}-\d\d-\d\d$/.test(String(v || '')) ? String(v) : undefined;
  const from = iso(q.from), to = iso(q.to);
  if (from && to && (Date.parse(to) - Date.parse(from)) / 864e5 > 180) return res.status(400).json({ ok: false, error: 'Pick a range of 180 days or less.' });
  const started = new Date();
  try {
    const { S } = await runCoverageSync({ dry, from, to }), when = istStamp(started), msg = summary(S, when);
    // a run that changed nothing is not logged (it runs every 30 minutes; each logged run reloads open portals)
    if (!dry && (S.updated || S.added || S.failed || who != 'cron')) {
      await rest('sync_runs', { method: 'POST', body: { ok: true, added: S.added, updated: S.updated, skipped: S.unchanged, new_candidates: S.newCands, review: S.newCands + S.newClients, failed: S.failed, triggered_by: 'coverage-desk:' + who, message: msg, error: S.errors.concat(S.notes).slice(0, 30).join('\n') || null }, prefer: 'return=minimal' }).catch(() => { });
      if (S.updated || S.added) await rest('activity_log', { method: 'POST', body: { actor_email: 'auto-sync', actor_name: 'Coverage Desk sync', action: `Coverage Desk sync (${when}): ${S.updated} interviews updated, ${S.added} added` }, prefer: 'return=minimal' }).catch(() => { });
    }
    return res.status(200).json({ ok: true, dry, when, ...S, changes: S.changes.slice(0, 300), notes: S.notes.slice(0, 100), message: msg });
  } catch (e) {
    const when = istStamp(started);
    if (!dry) await rest('sync_runs', { method: 'POST', body: { ok: false, triggered_by: 'coverage-desk:' + who, error: e.message, message: `Coverage Desk sync FAILED at ${when}\n${e.message}` }, prefer: 'return=minimal' }).catch(() => { });
    return res.status(500).json({ ok: false, when, error: e.message });
  }
};
module.exports.config = { maxDuration: 60 };
module.exports.runCoverageSync = runCoverageSync;   // for tests
module.exports.parts = { cdRound, cdTime, cdDur, cdStatus, tdName };
