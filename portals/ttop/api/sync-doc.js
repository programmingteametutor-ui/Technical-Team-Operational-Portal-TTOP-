// TTOP Portal: automatic Google Doc -> TTOP sync (back on 2026-12-12).
// Called at 6:00 AM and 6:00 PM IST by Supabase pg_cron (supabase/migrations/20261212000002_doc_sync_on.sql).
// It reads the Google Doc as plain text and brings into TTOP only Round 2 and above, and 1st rounds that say
// technical (coding, developer, system design ...) or are longer than 60 minutes. Every other 1st round is left out.
// Never a duplicate:
//   * a candidate is only matched, never created (a name not in the portal, or matching several, is reported);
//   * the same candidate at the same date and time (any client spelling), or the same candidate, client and round
//     at that date and time, is "already in TTOP";
//   * the same candidate, client and round still open gets the doc's date and time (Date Pending or Scheduled),
//     a Completed one is left alone; only a line that says "resched" makes a rescheduled copy;
//   * a day the Coordinator saved (Coordinator > Paste & Import) is the Coordinator's: the sync does not touch it.
// Each run is recorded in sync_runs and the Activity Log.
//
// Environment variables (Vercel > Project > Settings > Environment Variables):
//   SUPABASE_URL                 (set by the Vercel Supabase integration)
//   SUPABASE_SERVICE_ROLE_KEY    (set by the Vercel Supabase integration; server-only, never in the browser)
//   CRON_SECRET                  any long random text; the same value goes into the doc sync schedule in supabase/reset_and_setup_DELETES_ALL_DATA.sql
//   TTOP_DOC_ID                  optional, defaults to the Sirian Interview Tracker doc
// Test without saving anything: /api/sync-doc?dry=1 (with the secret).

const DOC_ID = process.env.TTOP_DOC_ID || '18_X3ibtvERFdu1_A_LFIoB9_mU6DeR2EXguuOpJJsOo';
// Finds the Supabase settings under any name: SUPABASE_URL, NEXT_PUBLIC_SUPABASE_URL, or a prefixed
// name the Vercel integration may create (e.g. STORAGE_SUPABASE_URL, TTOP_SUPABASE_SERVICE_ROLE_KEY).
const envFind = (...ends) => { const e = process.env; for (const n of ends) if (e[n]) return e[n];
  for (const n of ends) { const k = Object.keys(e).find(k => k.endsWith('_' + n) && e[k]); if (k) return e[k] } return '' };
const SB_URL = envFind('SUPABASE_URL', 'NEXT_PUBLIC_SUPABASE_URL', 'SUPABASE_API_URL').replace(/\/$/, '');
const SB_KEY = envFind('SUPABASE_SERVICE_ROLE_KEY', 'SUPABASE_SERVICE_KEY', 'SERVICE_ROLE_KEY');
const SECRET = process.env.CRON_SECRET || '';

/* ---------- Supabase REST (no dependencies) ---------- */
async function rest(path, { method = 'GET', body, prefer } = {}) {
  const r = await fetch(SB_URL + '/rest/v1/' + path, {
    method,
    headers: { apikey: SB_KEY, Authorization: 'Bearer ' + SB_KEY, 'Content-Type': 'application/json', 'x-ttop-writer': 'doc-sync', ...(prefer ? { Prefer: prefer } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body)
  });
  const t = await r.text(); let d = null; try { d = t ? JSON.parse(t) : null } catch (e) { d = t }
  if (!r.ok) { const e = new Error((d && d.message) || t || 'HTTP ' + r.status); e.code = d && d.code; throw e }
  return d;
}
async function all(table, select) {
  let out = [], from = 0;
  for (;;) { const d = await rest(`${table}?select=${select}&order=id&offset=${from}&limit=1000`); out = out.concat(d); if (d.length < 1000) return out; from += 1000 }
}

// days whose calls the Coordinator's list decides (Coordinator Portal > Paste & Import saves a day): the syncs
// do not add or change calls of these dates, so Coverage Desk / Google Doc copies do not come back.
// Before migration 20261209000012 the table is missing: no such day.
async function listDays(from) {
  try { return new Set((await rest(`co_list_days?select=day&day=gte.${from}&limit=1000`)).map(x => String(x.day).slice(0, 10))) }
  catch (e) { return new Set() }
}

/* ---------- Same helpers as the portal ---------- */
const pad = n => String(n).padStart(2, '0');
const nm = s => String(s || '').toLowerCase().replace(/\s+/g, ' ').trim();
const strip = s => String(s || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/\b(mr|mrs|ms|dr)\b\.?/g, ' ').replace(/[^a-z0-9 ]/g, ' ').replace(/\s+/g, ' ').trim();
const nk = s => strip(s).split(' ').filter(Boolean).sort().join(' ');
const tcase = s => s.replace(/\s+/g, ' ').trim().replace(/(^|\s)(\S)/g, (a, b, c) => b + c.toUpperCase());
const clean = s => (s == null ? s : String(s).replace(/[<>]/g, ''));
const SUF = /\b(inc|llc|ltd|limited|corp|corporation|co|company|technologies|technology|tech|group|pvt|plc|the)\b/g;
const ckey = s => strip(s).replace(SUF, ' ').replace(/ /g, '');
const dbKey = s => String(s || '').toLowerCase().replace(SUF, ' ').replace(/[^a-z0-9]+/g, '');
const rn = r => nm(String(r || '').replace(/\(.*$/, ''));
const roleEq = (a, b) => { const p = rn(a), q = rn(b); return !p || !q || p == q };
function lev(a, b) { if (a == b) return 0; if (Math.abs(a.length - b.length) > 2) return 9; const d = []; for (let i = 0; i <= a.length; i++) { d[i] = [i]; for (let j = 1; j <= b.length; j++)d[i][j] = i ? Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) : j } return d[a.length][b.length] }
const tokOk = (a, b) => b.startsWith(a) || (a.length >= 5 && b.length >= 5 && lev(a, b) <= 1);
function cover(A, B) { const used = new Set(); let strong = 0; for (const a of A) { let k = B.findIndex((b, i) => !used.has(i) && b == a); if (k < 0) k = B.findIndex((b, i) => !used.has(i) && tokOk(a, b)); if (k < 0) return 0; used.add(k); if (a.length >= 3 || B[k] == a) strong++ } return strong >= 1 }
function candFind(name, pool, hint) {
  const k = strip(name); if (!k) return {};
  const ex = pool.filter(c => strip(c.name) == k); if (ex.length) return { c: ex.find(c => hint && c.pocName == hint) || ex[0] };
  const kn = nk(name), nkm = pool.filter(c => nk(c.name) == kn); if (nkm.length == 1) return { c: nkm[0] };
  const ks = k.replace(/ /g, ''), ns = pool.filter(c => strip(c.name).replace(/ /g, '') == ks); if (ns.length == 1) return { c: ns[0] };
  const P = k.split(' '); if (P.length < 2) return {};
  const js = pool.filter(c => { const q = strip(c.name).replace(/ /g, ''); return ks.length >= 6 && q.length >= 6 && (q.startsWith(ks) || ks.startsWith(q)) }); if (js.length == 1) return { c: js[0] };
  let m = pool.filter(c => { const Q = strip(c.name).split(' '); return Q.length >= 2 && (cover(P, Q) || cover(Q, P)) });
  if (m.length > 1 && hint) { const h = m.filter(c => c.pocName == hint); if (h.length) m = h }
  if (m.length > 1) { const e = m.filter(c => strip(c.name).split(' ')[0] == P[0]); if (e.length == 1) m = e }
  return m.length == 1 ? { c: m[0] } : m.length ? { amb: m } : {};
}
/* Other names of a client (clients.aliases, set when two clients are merged): alias key -> client name */
let ALIAS = new Map();
async function clientsAll() {
  let cls; try { cls = await all('clients', 'id,name,aliases') } catch (e) { cls = await all('clients', 'id,name') }   // before the merge_clients SQL: no aliases yet
  ALIAS = new Map(); cls.forEach(c => (c.aliases || []).forEach(a => { const k = ckey(a); if (k) ALIAS.set(k, c.name) }));
  return cls;
}
function clientCanon(name, list) {
  const n = (name || '').trim(), k = ckey(n); if (!k) return n;
  const al = ALIAS.get(k);
  return list.find(c => nm(c) == nm(n)) || (al && list.includes(al) ? al : null) || list.find(c => ckey(c) == k || dbKey(c) == dbKey(n)) || (k.length >= 6 && list.find(c => { const q = ckey(c); return q.length >= 6 && lev(q, k) <= 1 })) || n;
}
const istDate = ms => new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Kolkata', year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date(ms));
const istStamp = d => new Intl.DateTimeFormat('en-IN', { timeZone: 'Asia/Kolkata', day: 'numeric', month: 'short', year: 'numeric', hour: 'numeric', minute: '2-digit', hour12: true }).format(d) + ' IST';

/* ---------- Doc as HTML: the text lines and which of them are highlighted (2026-12-14) ----------
   Onsite calls are highlighted in the doc (cyan / light blue). The plain-text export loses colours, so the doc is read
   as HTML: Google puts styles in classes (.c5{background-color:#00ffff}) or inline. Returns {text, hl:Set(line index)}. */
const ENT = { nbsp: ' ', amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", '#39': "'", ndash: '–', mdash: '—', rsquo: '’', lsquo: '‘', rdquo: '”', ldquo: '“', hellip: '…' };
const unent = t => t.replace(/&(#x[0-9a-f]+|#\d+|[a-z0-9]+);/gi, (m, k) => k[0] == '#' ? String.fromCodePoint(k[1] == 'x' || k[1] == 'X' ? parseInt(k.slice(2), 16) : +k.slice(1)) : ENT[k.toLowerCase()] != null ? ENT[k.toLowerCase()] : m);
function isBlueHl(c) {
  c = String(c || '').trim().toLowerCase(); let rgb = null, m;
  if ((m = /^#([0-9a-f]{3})$/.exec(c))) rgb = m[1].split('').map(x => parseInt(x + x, 16));
  else if ((m = /^#([0-9a-f]{6})$/.exec(c))) rgb = [0, 2, 4].map(i => parseInt(m[1].slice(i, i + 2), 16));
  else if ((m = /^rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/.exec(c))) rgb = [+m[1], +m[2], +m[3]];
  else if (/^(cyan|aqua|lightblue|skyblue|deepskyblue|lightcyan)$/.test(c)) return true;
  if (!rgb) return false;
  const [R, G, B] = rgb; return B >= 180 && R <= 170 && B - R >= 60;      // cyan #00ffff, light blue, sky blue (not white, not grey)
}
function docHtml(html) {
  const cls = {}; for (const st of html.match(/<style[^>]*>[\s\S]*?<\/style>/gi) || []) for (const m of st.matchAll(/\.([\w-]+)\s*\{([^}]*)\}/g)) cls[m[1]] = (cls[m[1]] || '') + ';' + m[2];
  const body = (/<body[^>]*>([\s\S]*)<\/body>/i.exec(html) || [, html])[1];
  const lines = [], hl = new Set();
  for (const blk of body.split(/<\/(?:p|li|h[1-6]|tr)>/i)) {
    let on = false;
    for (const m of blk.matchAll(/<span([^>]*)>([\s\S]*?)<\/span>/gi)) {
      const a = m[1], txt = unent(m[2].replace(/<[^>]+>/g, '')).trim(); if (!txt) continue;
      const style = ((/style="([^"]*)"/i.exec(a) || [])[1] || '') + ';' + ((/class="([^"]*)"/i.exec(a) || [])[1] || '').split(/\s+/).map(k => cls[k] || '').join(';');
      const bg = /background(?:-color)?\s*:\s*([^;]+)/i.exec(style); if (bg && isBlueHl(bg[1])) on = true;
    }
    const t = unent(blk.replace(/<br\s*\/?>/gi, '\n').replace(/<[^>]+>/g, '')).replace(/\u00a0/g, ' ');
    for (const ln of t.split('\n')) { if (on && ln.trim()) hl.add(lines.length); lines.push(ln) }
  }
  return { text: lines.join('\n'), hl };
}

/* ---------- Doc parser (same rules as "Import from Google Doc" in the portal) ---------- */
const prepOf = () => 'Pending';   // Prep always starts as Pending; the team updates it in the portal
const IVR = /\b(?:i?nterv[a-z]*|intrview\w*|intervew\w*)\b/i;
const TR = /(\d{1,2})(?:\s*[:.]\s*(\d{2}))?\s*([ap])\.?m\b/i, MO = 'jan feb mar apr may jun jul aug sep oct nov dec'.split(' '), CT = /^\(?(uk|ireland|us|usa|canada|australia|uae|india)\)?$/i;
// a 1st round counts only when its line says it is technical (technical / coding / system design ...)
const TECHW = /\btechnical\b|\btech\s*(?:round|call|interview|screen)|coding|\bcode\b|system\s*design|programming|developer|hacker\s*rank|codility|leet\s*code/i;
const bpNorm = l => l.replace(/\)\s*-(?=[^\s-])/g, ') - ').replace(/([A-Za-z])-(?=\s*\d{1,2}(?::\d{2}|\s*[ap]\.?m\b))/gi, '$1 - ').replace(/([^\s-])-[ \t]+(?=\S)/g, '$1 - ').replace(/(\s)-(?=[^\s-])/g, ' - ').replace(/[ \t]{2,}/g, ' ');
function parseDoc(text, team, clientNames, today, hl) {
  const pfind = n => team.find(t => nm(t.name) == nm(n) || nm(t.name.split(' ')[0]) == nm(n));
  const names = [...new Set(['gopi', 'pavan', 'kumar', 'kishore', 'vamsi', 'dilip', 'karthik', ...team.map(t => t.name.split(' ')[0].toLowerCase())])].map(x => x.replace(/[^a-z]/g, '')).filter(Boolean);
  const tre = new RegExp('(?:^|[^a-z])(' + names.join('|') + ')(?![a-z])', 'i'), sep = '\\s*(?:[–—-]{2,}|[–—]|\\s-\\s)\\s*';
  const rows = [], rmap = new Map(), clx = [...clientNames]; let date = today;
  text.split(/\r?\n/).forEach((ln, li) => {
    const onsite = !!(hl && hl.has(li)) || /\bon\s*-?\s*site\b/i.test(ln);
    ln = ln.replace(/^\s*[*•●◦-]\s+/, '').replace(/^\s*\d{1,3}\s*[.)]?\s*\t\s*/, '').replace(/^\s*\d{1,3}\s*[.)]\s+/, '').replace(/^\s*\d{1,3}\s{2,}(?=\S)/, '').trim(); ln = bpNorm(ln);
    const iv = IVR.test(ln) || (/\b(phn|phone|phonecall|call)\b/i.test(ln) && (TR.test(ln) || /waiting|invite|round|duration/i.test(ln)));
    const hd = /^([a-z]{3})[a-z]*\s+(\d{1,2})(?:st|nd|rd|th)?,?\s*(\d{4})?/i.exec(ln);
    if (hd && !iv && MO.includes(hd[1].toLowerCase())) { date = (hd[3] || today.slice(0, 4)) + '-' + pad(MO.indexOf(hd[1].toLowerCase()) + 1) + '-' + pad(+hd[2]); return }
    const m = new RegExp(sep).exec(ln); if (!iv || !m) return;
    const s0 = ln.slice(0, m.index), rest = ln.slice(m.index + m[0].length), par = [...s0.matchAll(/\(([^)]*)\)/g)].map(x => x[1].trim());
    // client = first segment after the candidate that is not "Interview", a country, a time, a duration or a round
    const isMeta = x => !x || IVR.test(x) || /^(?:phn|phone)?\s*(?:call|interview)s?$/i.test(x) || /^phn\b/i.test(x) || CT.test(x) || TR.test(x) || /^duration|round|^\d+\s*(?:mins?|hrs?)\b|elabor|eloborat|waiting|invit/i.test(x);
    const segs = rest.split(new RegExp(sep)).map(x => x.replace(/\s+/g, ' ').trim()), ci = segs.findIndex(x => !isMeta(x.replace(/\(.*$/, '').trim()));
    const raw = ci < 0 ? '' : segs[ci], dash = s => s.replace(/^[\s\-–—]+|[\s\-–—:,]+$/g, '').trim();
    let c2 = dash(raw.replace(/\(.*$/, '')), role2 = '';
    { const pr = [...raw.matchAll(/\(([^)]*)\)/g)].map(x => x[1].trim()).find(x => x && !isMeta(x) && x.split(' ').length >= 2); if (pr) role2 = pr }   // "Client-(Role)"
    { const m = /^(.+?)-(?=[A-Z][a-z])(.+)$/.exec(c2); if (m && m[2].trim().split(/\s+/).length >= 2) { c2 = dash(m[1]); role2 = role2 || dash(m[2]) } }   // "client-Role Name"
    if (!role2 && ci >= 0) { const nx = (segs[ci + 1] || '').replace(/\(.*$/, '').trim(); if (nx && !isMeta(nx) && !/\d{1,2}(?::\d{2})?\s*[ap]\.?m/i.test(nx)) role2 = dash(nx) }   // "Client - Role - time"
    const client = clientCanon(c2 == c2.toLowerCase() ? tcase(c2) : c2, clx);
    const tt = TR.exec(rest), hr = /(\d+(?:\.\d+)?)\s*(?:hrs?|hours?)\b/i.exec(rest), mn = /(\d+)\s*min/i.exec(rest), mins = (hr ? hr[1] * 60 : 0) + (mn ? +mn[1] : 0);
    const rd = /final/i.test(rest) ? 'Final' : /\bloop\b/i.test(rest) ? 'Loop' : (x => x ? 'Round ' + x[1] : '')(/(\d)\s*(?:st|nd|rd|th)?\s*round/i.exec(rest));
    const tdm = tre.exec(rest), notes = tdm ? rest.slice(tdm.index + tdm[0].length).replace(/\d{1,2}\/\d{1,2}(\/\d{2,4})?/g, '').replace(/^[\s>\-–—→]+|[\s>\-–—→]+$/g, '').trim() : '';
    const type = /\bon\s*-?site/i.test(rest) ? 'Onsite' : /coding/i.test(rest) ? 'Coding' : /system design/i.test(rest) ? 'System Design' : /technical/i.test(rest) ? 'Technical' : /director/i.test(rest) ? 'Director' : /\b(vp|cto|ceo|head|leadership)\b/i.test(rest) ? 'Leadership' : /manager|panel/i.test(rest) ? 'Hiring Manager' : 'Technical';
    const pcs = ln.split(new RegExp(sep)).map(x => x.trim()), isCall = pcs.some(x => /^(?:phn|phone)?\s*call$/i.test(x) || /^(?:phn|phone)\b/i.test(x));
    const ex_ = [...rest.matchAll(/\(([^)]*)\)/g)].map(x => x[1].trim()).filter(x => x && !/round|^(?:loop|final)$|^\d+\s*mins?\b/i.test(x) && !/^el[ao]bor/i.test(x) && !CT.test(x));
    let time = ''; if (tt) { let h = +tt[1]; const p = tt[3].toLowerCase(); if (p == 'p' && h < 12) h += 12; if (p == 'a' && h == 12) h = 0; time = pad(h) + ':' + (tt[2] || '00') }
    const r = {
      cand: tcase(s0.replace(/\(.*$/, '').replace(/[\s-]*(?:phn\s*|phone\s*)?i?nterv\w*\s*$/i, '').replace(/[\s\-–—]+$/, '')), role: par.find(x => !CT.test(x) && !IVR.test(x)) || role2 || '', loc: par.find(x => CT.test(x)) || '',
      client, date, time, dur: mins || 60, round: rd, type: onsite ? 'Onsite' : type, onsite, mins, t1: TECHW.test(role2 ? rest.split(role2).join(' ') : rest), poc: tdm ? (pfind(tdm[1]) || { name: tcase(tdm[1]) }).name : '', prep: prepOf(rest),
      notes: [notes, isCall ? 'Phone call' : '', ...ex_].filter(Boolean).join(' · ')
    };
    const key = nm(r.cand) + '|' + nm(r.client) + '|' + date + '|' + time, o = rmap.get(key);
    if (o) { if (!o.mins) o.mins = r.mins; if (!o.poc) o.poc = r.poc; if (r.prep == 'Done') o.prep = 'Done'; if (r.onsite) o.onsite = true; if (!o.notes) o.notes = r.notes; if (!o.round) o.round = r.round; if (r.t1) o.t1 = true }
    else { rows.push(r); rmap.set(key, r); if (!clx.includes(r.client)) clx.push(r.client) }
  });
  // a 1st round is a technical call only when its Doc line says "technical" (or coding, system design ...).
  // Only Round 2 and above, and 1st rounds that say technical OR are longer than 60 minutes (as written in
  // the line), are imported: r.keep. Every other 1st round stays out of the portal.
  rows.forEach(r => { if (!r.round) r.round = 'Round 1'; r.tech = r.round == 'Round 1' && (!!r.t1 || r.mins > 60); r.keep = r.round != 'Round 1' || r.tech || !!r.onsite; delete r.t1; delete r.mins });
  return rows;
}


/* ---------- Who is calling: cron secret or a signed-in admin ---------- */
async function allowed(req) {
  const h = String(req.headers.authorization || ''), tok = h.replace(/^Bearer\s+/i, '');
  if (SECRET && (tok === SECRET || (req.query && req.query.key === SECRET))) return 'cron';
  if (!tok) return null;
  try {
    const u = await fetch(SB_URL + '/auth/v1/user', { headers: { apikey: SB_KEY, Authorization: 'Bearer ' + tok } });
    if (!u.ok) return null; const user = await u.json();
    const p = await rest(`profiles?select=role,approved&id=eq.${user.id}`);
    return p[0] && p[0].role == 'admin' && p[0].approved ? 'admin:' + (user.email || '') : null;
  } catch (e) { return null }
}

/* A doc line with only a first name ("Sujith") matches a full-name candidate ("Sujith Koneru")
   when exactly one such candidate already interviewed with the same client, or is the only one with that POC. */
function oneWord(row, C, I, CL) {
  const w = strip(row.cand).split(' '); if (w.length != 1 || w[0].length < 3) return undefined;
  const pool = C.filter(x => { const t = strip(x.name).split(' '); return t.length > 1 && t.includes(w[0]) });
  if (!pool.length) return undefined;
  const cn = clientCanon(row.client, CL.map(x => x.name)), cl = CL.find(x => x.name == cn);
  if (cl) { const h = pool.filter(x => I.some(i => i.candidate_id == x.id && i.client_id == cl.id)); if (h.length == 1) return h[0]; if (h.length > 1) return undefined }
  if (row.poc) { const p = pool.filter(x => x.pocName == row.poc); if (p.length == 1) return p[0] }
  return undefined;
}

/* ---------- The sync ---------- */
async function runSync(dry) {
  const now = new Date(), today = istDate(Date.now() - 6 * 3600e3), sheetDate = istDate(Date.now());
  // HTML first (it keeps the highlight colours of onsite calls); plain text when that fails
  let text = '', hl = null;
  try { const h = await fetch(`https://docs.google.com/document/d/${DOC_ID}/export?format=html`, { redirect: 'follow' }), b = await h.text();
    if (h.ok && /<body/i.test(b) && !/accounts\.google\.com|ServiceLogin/i.test(b.slice(0, 3000))) { const d = docHtml(b); text = d.text; hl = d.hl } } catch (e) { }
  if (!text) {
    const r = await fetch(`https://docs.google.com/document/d/${DOC_ID}/export?format=txt`, { redirect: 'follow' });
    text = (await r.text()).replace(/^﻿/, '');
    if (!r.ok || /<html/i.test(text.slice(0, 1000))) throw new Error('Could not read the Google Doc. In the doc, click Share > General access > "Anyone with the link" (Viewer).');
  }

  const [team, cls, cands, ivs, seenRows, coDays] = await Promise.all([
    all('team_members', 'id,name'), clientsAll(), all('candidates', 'id,name,technical_poc_id'),
    all('interviews', 'id,candidate_id,client_id,role,round,interview_date,interview_time,interview_status,onsite').catch(() => all('interviews', 'id,candidate_id,client_id,role,round,interview_date,interview_time,interview_status')),
    rest('doc_sync_lines?select=key&limit=100000'), listDays(today)
  ]);
  const tName = id => (team.find(t => t.id == id) || {}).name || '';
  const C = cands.map(c => ({ ...c, pocName: tName(c.technical_poc_id) })), CL = cls.slice(), I = ivs.map(x => ({ ...x, interview_time: (x.interview_time || '').slice(0, 5) }));
  const seen = new Set(seenRows.map(x => x.key)), rows = parseDoc(text, team, CL.map(c => c.name), today, hl);
  const roleList = [...new Set(I.map(x => String(x.role || '').trim()).filter(Boolean))];
  let fake = -1; const S = { lines: rows.length, added: 0, updated: 0, rescheduled: 0, already: 0, noCand: 0, newClients: 0, pending: 0, review: 0, held: 0, old: 0, r1: 0, failed: 0, errors: [] };
  // A new client is created and flagged on the interview (interviews.import_check), shown on its card in TTOP.
  const seenAdd = [], plans = [], skippedLines = [];

  for (const row of rows) {
    // only interviews from today onwards: older lines in the doc are never imported or sent to review
    if (row.date && row.date < today) { S.old++; continue }
    // a day saved from the Coordinator's list: its calls come from that list only (the line is not marked as seen)
    // (onsite calls are always brought in, also on a Coordinator day: the Coordinator's list does not move them)
    if (row.date && coDays.has(row.date) && !row.onsite) { S.coordinator = (S.coordinator || 0) + 1; continue }
    // 1st rounds that do not say technical and are 60 minutes or shorter are not imported (not marked as
    // seen either, so the line is imported once the doc says "technical" or more than 60 min)
    if (!row.keep) { S.r1++; continue }
    if (row.onsite) S.onsite = (S.onsite || 0) + 1;
    const key = [nk(row.cand), ckey(row.client), row.round, row.date, row.time].join('|');
    if (seen.has(key)) { S.already++; continue }
    if (!row.cand || !row.client || !row.date) { S.skipped = (S.skipped || 0) + 1; skippedLines.push((row.cand || '?') + ' · ' + (row.client || '?') + ': ' + (!row.client ? 'client' : !row.cand ? 'candidate' : 'date') + ' is missing in the doc line'); seen.add(key); seenAdd.push({ key, action: 'skipped' }); continue }

    // candidate: matched only (same matching as the portal), never created here, so no second record of a person
    const cm = candFind(row.cand, C, row.poc), c = cm.c || oneWord(row, C, I, CL);
    if (!c) { S.noCand++; skippedLines.push(row.cand + ' · ' + row.client + ': ' + (cm.amb ? 'several candidates match (' + cm.amb.map(x => x.name).join(', ') + ')' : 'candidate not in the portal yet')); continue }
    // client: matched to an existing client first (same name, "Inc/Ltd" ignored, small spelling slips); a client that is still new is created
    const cn = clientCanon(row.client, CL.map(x => x.name)); let cl = CL.find(x => x.name == cn), newClient = false;
    if (!cl) {
      if (dry) cl = { id: fake--, name: cn };
      else { try { cl = (await rest('clients', { method: 'POST', body: { name: clean(cn) }, prefer: 'return=representation' }))[0] } catch (e) { const f = (await all('clients', 'id,name')).find(x => nm(x.name) == nm(cn) || ckey(x.name) == ckey(cn)); if (!f) { S.failed++; S.errors.push(cn + ': ' + e.message); continue } cl = f } }
      CL.push(cl); S.newClients++; newClient = true;
    }
    // role: a role not used on any interview yet is left empty and kept in the notes ("Role in list: ...")
    const roleNew = !!clean(row.role) && !roleList.some(q => nm(q) == nm(row.role));
    const noT = !row.time, live = x => !['Rescheduled', 'Cancelled'].includes(x.interview_status);
    // an onsite call with no time keeps its date (Date Pending with the date), so it shows on that day's Onsite Calls
    const keepDate = noT && row.onsite && !!row.date;
    const markOnsite = async x => { if (row.onsite && x && x.id > 0 && !x.onsite && 'onsite' in x) { if (!dry) await rest(`interviews?id=eq.${x.id}`, { method: 'PATCH', body: { onsite: true } }); x.onsite = true; S.onsiteMarked = (S.onsiteMarked || 0) + 1 } };
    const mine = I.filter(x => x.candidate_id == c.id && x.client_id == cl.id && x.round == row.round);
    // already in TTOP: this round at this date and time (any status), or any open call of the candidate at that date and time
    { const ex = mine.find(x => keepDate ? x.interview_date == row.date && !x.interview_time : noT ? !x.interview_date : x.interview_date == row.date && x.interview_time == row.time)
        || (!noT && I.find(x => x.candidate_id == c.id && live(x) && x.interview_date == row.date && x.interview_time == row.time));
      if (ex) { await markOnsite(ex); S.already++; seen.add(key); seenAdd.push({ key, action: 'already', interview_id: ex.id > 0 ? ex.id : null }); continue } }

    const act = mine.filter(x => live(x) && roleEq(x.role, row.role)), status = noT ? 'Date Pending' : row.date < today ? 'Completed' : 'Scheduled';
    const x = row.round == 'Loop' ? null : act.find(q => q.interview_status != 'Completed') || act[0];
    const rs = x && !noT && /resched/i.test(row.notes || '') && ['Scheduled', 'Date Pending', 'Completed'].includes(x.interview_status) ? x : null;
    if (x && !rs) {
      // the same round is already in TTOP: a Completed one is left alone, an open one gets the doc's date and time
      if (x.interview_status == 'Completed' || noT) { await markOnsite(x); S.already++; seen.add(key); seenAdd.push({ key, action: 'already', interview_id: x.id > 0 ? x.id : null }); continue }
      if (!dry && x.id > 0) await rest(`interviews?id=eq.${x.id}`, { method: 'PATCH', body: { interview_date: row.date, interview_time: row.time, interview_status: status, ...(row.onsite && 'onsite' in x ? { onsite: true } : {}) } });
      Object.assign(x, { interview_date: row.date, interview_time: row.time, interview_status: status });
      S.updated++; seen.add(key); seenAdd.push({ key, action: 'updated', interview_id: x.id > 0 ? x.id : null }); continue;
    }
    const chk = newClient ? { newClient: true, src: 'Google Doc' } : null;
    const body = {
      candidate_id: c.id, role: roleNew ? null : clean(row.role) || null, client_id: cl.id, interview_date: noT && !keepDate ? null : row.date, interview_time: noT ? null : row.time,
      duration_minutes: row.dur, round: row.round, interview_type: row.type, source: 'Direct', prep_status: row.prep, interview_status: status,
      notes: clean([row.notes, noT ? 'Time not in doc (' + row.date + ')' : '', roleNew ? 'Role in list: ' + clean(row.role) : ''].filter(Boolean).join(' · ')) || null, rescheduled_from: rs ? rs.id : null, sheet_date: sheetDate,
      ...(row.tech ? { is_technical: true, marked_technical_by: 'Google Doc' } : {}),
      ...(chk ? { import_check: chk } : {}),
      ...(row.onsite ? { onsite: true } : {})
    };
    const ph = { id: 0, candidate_id: c.id, client_id: cl.id, role: roleNew ? '' : row.role, round: row.round, interview_date: body.interview_date, interview_time: body.interview_time || '', interview_status: status };
    I.push(ph); seen.add(key);
    plans.push({ row, key, body, ph, rs, chk });
  }

  // insert new interviews in batches (falls back to one at a time if a batch is refused)
  const done = (p, id) => {
    p.ph.id = id; S.added++; if (p.rs) { S.rescheduled++ } if (!p.body.interview_date) S.pending++;
    seenAdd.push({ key: p.key, action: p.rs ? 'rescheduled' : 'added', interview_id: id > 0 ? id : null });
    if (p.chk) S.toCheck = (S.toCheck || 0) + 1;
  };
  // rows marked technical carry two extra columns: keep them together so batches have matching keys
  const shape = p => (p.row.tech ? 4 : 0) + (p.chk ? 2 : 0) + (p.row.onsite ? 1 : 0);
  plans.sort((a, b) => shape(a) - shape(b));
  for (let i = 0; i < plans.length;) {
    let j = i; while (j < plans.length && j - i < 200 && shape(plans[j]) == shape(plans[i])) j++;
    const ch = plans.slice(i, j); i = j;
    if (dry) { ch.forEach(p => done(p, fake--)); continue }
    let ok = false;
    try { const d = await rest('interviews?select=id', { method: 'POST', body: ch.map(p => p.body), prefer: 'return=representation' }); if (d && d.length == ch.length) { ch.forEach((p, j) => done(p, d[j].id)); ok = true } } catch (e) { }
    if (!ok) for (const p of ch) {
      try { const d = await rest('interviews?select=id', { method: 'POST', body: p.body, prefer: 'return=representation' }); done(p, d[0].id) }
      catch (e0) {
        // technical calls part not in the database yet: add the interview without the technical mark
        // optional columns not in the database yet (technical mark, import check): add without them
        let e = e0;
        if (/is_technical|marked_technical|import_check|onsite/.test(e0.message || '')) {
          const { is_technical, marked_technical_by, import_check, onsite, ...b2 } = p.body;
          try { const d = await rest('interviews?select=id', { method: 'POST', body: b2, prefer: 'return=representation' }); done(p, d[0].id); continue } catch (e1) { e = e1 }
        }
        S.failed++; S.errors.push(p.row.cand + ' · ' + p.row.client + ': ' + e.message); seenAdd.push({ key: p.key, action: 'failed' })
      }
    }
  }
  if (!dry) {
    for (const p of plans) if (p.rs && p.ph.id > 0) await rest(`interviews?id=eq.${p.rs.id}`, { method: 'PATCH', body: { interview_status: 'Rescheduled' } });
    for (let i = 0; i < seenAdd.length; i += 500) await rest('doc_sync_lines?on_conflict=key', { method: 'POST', body: seenAdd.slice(i, i + 500).map(x => ({ interview_id: null, ...x, run_at: now.toISOString() })), prefer: 'resolution=ignore-duplicates,return=minimal' });
  }
  S.review = S.toCheck || 0;   // interviews whose card asks for a check
  if (skippedLines.length) S.errors.push(...skippedLines.slice(0, 10).map(x => 'Not imported: ' + x));
  return { S, now, sample: dry ? rows.slice(0, 15) : undefined };
}

const summary = (S, when) => [
  `Sheet updated at ${when}`,
  `New interviews: ${S.added}${S.rescheduled ? ` (${S.rescheduled} rescheduled)` : ''} · Date / time updated: ${S.updated} · Already in TTOP: ${S.already}`,
  `Date pending: ${S.pending} · New clients to check: ${S.review}${S.noCand ? ` · Candidate not in the portal: ${S.noCand}` : ''}${S.coordinator ? ` · Left to the Coordinator's list: ${S.coordinator}` : ''}${S.onsite ? ` · Onsite calls: ${S.onsite}` : ''}${S.r1 ? ` · 1st rounds left out (not technical / under 60 min): ${S.r1}` : ''}${S.skipped ? ` · Not imported: ${S.skipped}` : ''}${S.failed ? ` · Failed: ${S.failed}` : ''}`
].join('\n');

module.exports = async (req, res) => {
  const dry = !!(req.query && (req.query.dry == '1' || req.query.dry == 'true'));
  if (!SB_URL || !SB_KEY) return res.status(500).json({ ok: false, error: [!SB_URL && 'SUPABASE_URL', !SB_KEY && 'SUPABASE_SERVICE_ROLE_KEY'].filter(Boolean).join(' and ') + ' not found in Vercel. Add it under Project > Settings > Environment Variables (Production), then Redeploy.' });
  if (/^eyJ/.test(SB_KEY)) { try { const role = JSON.parse(Buffer.from(SB_KEY.split('.')[1], 'base64').toString()).role; if (role && role !== 'service_role') return res.status(500).json({ ok: false, error: 'SUPABASE_SERVICE_ROLE_KEY holds the "' + role + '" key. Use the service_role key from Supabase > Project Settings > API.' }) } catch (e) { } }
  const who = await allowed(req);
  if (!who) return res.status(401).json({ ok: false, error: 'Not allowed' });
  const started = new Date();
  try {
    const { S, sample } = await runSync(dry), when = istStamp(started), msg = summary(S, when);
    if (!dry) {
      await rest('sync_runs', { method: 'POST', body: { ok: true, added: S.added, updated: S.updated, skipped: S.already, new_candidates: 0, review: S.review, failed: S.failed, triggered_by: who, message: msg, error: S.errors.slice(0, 20).join('\n') || null }, prefer: 'return=minimal' });
      await rest('activity_log', { method: 'POST', body: { actor_email: 'auto-sync', actor_name: 'Auto sync', action: `Doc sync (${when}): ${S.added} added, ${S.updated} updated, ${S.already} already in TTOP, ${S.noCand} not in the portal` }, prefer: 'return=minimal' }).catch(() => { });
    }
    return res.status(200).json({ ok: true, dry, when, ...S, message: msg, sample });
  } catch (e) {
    const when = istStamp(started);
    if (!dry) {
      await rest('sync_runs', { method: 'POST', body: { ok: false, triggered_by: who, error: e.message, message: `Sheet update FAILED at ${when}\n${e.message}` }, prefer: 'return=minimal' }).catch(() => { });
    }
    return res.status(500).json({ ok: false, when, error: e.message });
  }
};
module.exports.parseDoc = parseDoc;
module.exports.docHtml = docHtml;
module.exports.isBlueHl = isBlueHl;
// Allow up to 60 seconds (older Vercel projects stop functions after 10 seconds by default)
module.exports.config = { maxDuration: 60 };
module.exports.runSync = runSync;   // for tests
