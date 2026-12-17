// More phone alerts (2026-12-13), sent from the 5-minute push-alerts run after the call alarms and prep reminders.
//   Technical POC   n-pocnew  a candidate assigned to them (once)
//                   n-pocint  a new interview for their candidate: connect for prep (once)
//                   n-asm     an assessment call: add the documents (every 12 h until "✓ Done" on the alert)
//   coordinator     n-copoc   candidates with a Round 2+ call or a technical 1st round of 60+ min and no Technical POC (every 12 h)
//                   n-coday   interviews added today: technical and 1st round counts (10:00 AM and 2:00 PM IST)
//                   n-coasm   a new assessment call (once)
//                   n-cosim   a new call with the same client and round as another candidate's open call (once)
//   callpilots      n-cprec   a new candidate with no Recruiter POC (every 12 h, for 3 days)
//                   n-cpasg   today's calls that still need a Tool Drive (10:00 AM, 2:00 PM, 6:00 PM IST)
//                   n-cpsup   a call marked "Support needed" (once)
// People are reached by the email of their devices (push_subscriptions.email): a Technical POC by their team-member
// email, the coordinators by alert_roles. One notification per person and kind per run; push_sends remembers each
// item (kind, ref, user) so nothing repeats before its time.
'use strict';

const H = 3600e3, NEW_MS = 6 * H, AGAIN = 12 * H;
const sp = s => String(s || '').toLowerCase().replace(/\s+/g, ' ').trim();
const pad = n => String(n).padStart(2, '0');
function startMs(date, time) {
  const t = String(time || '').slice(0, 5); if (!/^\d{4}-\d{2}-\d{2}$/.test(date || '') || !/^\d{2}:\d{2}$/.test(t)) return NaN;
  let ms = Date.parse(date + 'T' + t + ':00+05:30'); if (t < '06:00') ms += 864e5; return ms;
}
const istDate = ms => new Date(ms + 5.5 * H).toISOString().slice(0, 10);
const istHour = ms => new Date(ms + 5.5 * H).getUTCHours() + new Date(ms + 5.5 * H).getUTCMinutes() / 60;
const listDay = ms => istDate(ms - 6 * H);                 // a call before 06:00 belongs to the day before
const tm12 = t => { const m = /^(\d{1,2}):(\d{2})/.exec(t || ''); if (!m) return ''; const h = +m[1]; return ((h % 12) || 12) + ':' + m[2] + (h >= 12 ? ' PM' : ' AM') };
const dShort = d => { if (!d) return 'date pending'; const x = new Date(d + 'T00:00:00Z'); return ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'][x.getUTCDay()] + ' ' + x.getUTCDate() + ' ' + ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][x.getUTCMonth()] };
const when = i => i.interview_date ? dShort(i.interview_date) + ' ' + tm12(i.interview_time) : 'date pending';
const isTech = i => i.round != 'Round 1' || !!i.is_technical;
const isOpen = i => i.interview_status == 'Scheduled' || i.interview_status == 'Date Pending';
const isAsm = i => /assess/i.test(i.interview_type || '') || i.source == 'Assessment Based' || !!i.assessment_id;
// needs a Technical POC: Round 2 and above, or a technical 1st round (says technical, or longer than 60 minutes)
const needsPoc = i => i.round != 'Round 1' || !!i.is_technical || /technical/i.test(i.interview_type || '') || (+i.duration_minutes || 0) > 60;
const CP_TEAMS = ['HYD', 'Pradeep Anna'];
const teamOfTd = td => CP_TEAMS.find(t => sp(td).startsWith(sp(t))) || '';
const support = i => /support needed/i.test(i.tool_drive || '');
// a Call Pilots call still to assign: nobody and a Call Pilots team, or the team itself as a placeholder ("HYD Team")
const cpToAssign = i => !support(i) && ((!String(i.tool_drive || '').trim() && CP_TEAMS.includes(i.call_team)) || (/\bteam\b/i.test(i.tool_drive || '') && !!teamOfTd(i.tool_drive)));

// Pure: everything due now. Returns [{kind, user, email, items:[{ref, n, line}], payload}]
function plan({ now, interviews, cands, team, roles, subs, sends, acks }) {
  const byEmail = new Map(); (subs || []).forEach(s => { const e = sp(s.email); if (e && !byEmail.has(e)) byEmail.set(e, s.user_id) });
  const memberById = new Map(team.map(t => [t.id, t])), candById = new Map(cands.map(c => [c.id, c]));
  const S = new Map((sends || []).map(x => [x.kind + '|' + x.ref + '|' + x.user_id, x]));
  const done = new Set((acks || []).filter(a => a.action == 'ack').map(a => a.kind + '|' + a.ref + '|' + a.user_id));
  const roleUsers = r => (roles || []).filter(x => x.role == r).map(x => sp(x.email)).filter(e => byEmail.has(e)).map(e => ({ user: byEmail.get(e), email: e }));
  const pocOf = c => { const m = c && memberById.get(c.technical_poc_id), e = m && sp(m.email); return e && byEmail.has(e) ? { user: byEmail.get(e), email: e } : null };
  const out = new Map();
  // add an item: once (gap 0) or again after `gap` ms; start: never before this time
  const add = (kind, who, ref, line, gap) => {
    if (!who) return;
    const k = kind + '|' + ref + '|' + who.user; if (done.has(k)) return;
    const st = S.get(k); if (st && (!gap || now - Date.parse(st.last_at) < gap)) return;
    const key = kind + '|' + who.user + (kind == 'n-asm' ? '|' + ref : '');          // one alert per assessment call (each has its own ✓ Done)
    if (!out.has(key)) out.set(key, { kind, user: who.user, email: who.email, items: [] });
    out.get(key).items.push({ ref, n: st ? (+st.n || 0) + 1 : 1, line });
  };
  const isNew = t => { const x = Date.parse(t); return x > now - NEW_MS && x <= now + 60e3 };
  const live = interviews.filter(i => isOpen(i) && !i.backfilled);
  const upcoming = i => i.interview_status == 'Date Pending' || !(startMs(i.interview_date, i.interview_time) < now);
  const C = id => candById.get(id) || {};
  const iline = i => [C(i.candidate_id).name, i.client, i.round, when(i)].filter(Boolean).join(' · ');

  // ---- Technical POCs ----
  cands.forEach(c => { if (c.technical_poc_id && isNew(c.poc_assigned_at) && !c.merged_into) add('n-pocnew', pocOf(c), c.id + '|' + c.technical_poc_id, c.name, 0) });
  live.forEach(i => { if (isNew(i.created_at) && upcoming(i)) add('n-pocint', pocOf(C(i.candidate_id)), String(i.id), iline(i), 0) });
  live.forEach(i => { if (isAsm(i) && i.interview_status == 'Scheduled' && upcoming(i)) add('n-asm', pocOf(C(i.candidate_id)), String(i.id), iline(i) + (i.interview_type ? ' · ' + i.interview_type : ''), AGAIN) });

  // ---- coordinator ----
  const co = roleUsers('coordinator');
  const noPoc = new Map();
  live.forEach(i => { const c = C(i.candidate_id); if (c.id && !c.technical_poc_id && !c.merged_into && c.active !== false && needsPoc(i) && upcoming(i) && !noPoc.has(c.id)) noPoc.set(c.id, iline(i)) });
  co.forEach(u => noPoc.forEach((line, id) => add('n-copoc', u, String(id), line, AGAIN)));
  const today = istDate(now), h = istHour(now), slot = [10, 14].find(x => h >= x && h < x + 0.5);
  if (slot != null) {
    const added = interviews.filter(i => !i.backfilled && istDate(Date.parse(i.created_at)) == today), tech = added.filter(isTech).length, r1 = added.length - tech;
    co.forEach(u => add('n-coday', u, today + '|' + slot, `${tech} technical · ${r1} 1st round (${added.length} in all)`, 0));
  }
  live.forEach(i => { if (isNew(i.created_at) && isAsm(i)) co.forEach(u => add('n-coasm', u, String(i.id), iline(i) + (i.interview_type ? ' · ' + i.interview_type : ''), 0)) });
  live.forEach(i => {
    if (!isNew(i.created_at) || !upcoming(i)) return;
    const others = live.filter(x => x.id != i.id && x.client_id == i.client_id && x.round == i.round && x.candidate_id != i.candidate_id && upcoming(x));
    if (others.length) co.forEach(u => add('n-cosim', u, String(i.id), `${iline(i)} · also ${[...new Set(others.map(x => C(x.candidate_id).name).filter(Boolean))].join(', ')}`, 0));
  });

  // ---- Call Pilots coordinator ----
  const cp = roleUsers('callpilots');
  cands.forEach(c => { const t = Date.parse(c.created_at); if (!c.recruiter_poc_id && !c.merged_into && c.active !== false && t > now - 3 * 864e5) cp.forEach(u => add('n-cprec', u, String(c.id), c.name, AGAIN)) });
  const cslot = [10, 14, 18].find(x => h >= x && h < x + 0.5);
  if (cslot != null) {
    const d = listDay(now), L = live.filter(i => i.interview_status == 'Scheduled' && i.interview_date == d && cpToAssign(i) && upcoming(i));
    if (L.length) {
      const per = CP_TEAMS.map(t => [t, L.filter(i => (i.call_team || teamOfTd(i.tool_drive)) == t).length]).filter(x => x[1]).map(x => x[0] + ' ' + x[1]).join(' · ');
      cp.forEach(u => add('n-cpasg', u, d + '|' + cslot, `${L.length} call${L.length == 1 ? '' : 's'} today still need a Tool Drive${per ? ': ' + per : ''}`, 0));
    }
  }
  live.forEach(i => { if (support(i) && i.interview_status == 'Scheduled' && upcoming(i)) cp.forEach(u => add('n-cpsup', u, String(i.id), iline(i) + ' · ' + i.tool_drive, 0)) });

  return [...out.values()].map(x => ({ ...x, payload: payload(x) }));
}

const TXT = {
  'n-pocnew': n => [n == 1 ? '👤 New candidate assigned to you' : `👤 ${n} new candidates assigned to you`, '/ttop/'],
  'n-pocint': n => [n == 1 ? '📅 New interview for your candidate: connect for preparation' : `📅 ${n} new interviews for your candidates: connect for preparation`, '/ttop/#prep'],
  'n-asm': n => [n == 1 ? '📎 Assessment call: add the documents' : `📎 ${n} assessment calls: add the documents`, '/ttop/#prep'],
  'n-copoc': n => [n == 1 ? '🧑‍💻 A candidate needs a Technical POC' : `🧑‍💻 ${n} candidates need a Technical POC`, '/coordinator/#candidates'],
  'n-coday': () => ['📊 Interviews added today', '/coordinator/#interviews'],
  'n-coasm': n => [n == 1 ? '📝 Assessment through an interview' : `📝 ${n} assessments through interviews`, '/coordinator/#interviews'],
  'n-cosim': n => [n == 1 ? '🔁 Same client and round as another candidate' : `🔁 ${n} calls with the same client and round as other candidates`, '/coordinator/#interviews'],
  'n-cprec': n => [n == 1 ? '👥 A new candidate needs a Recruiter POC' : `👥 ${n} new candidates need a Recruiter POC`, '/callpilots/'],   // the alert cards there pick the Recruiter POC
  'n-cpasg': () => ['⇄ Assign today\'s interviews', '/callpilots/#assign'],
  'n-cpsup': n => [n == 1 ? '🆘 Support needed on a call' : `🆘 Support needed on ${n} calls`, '/callpilots/#assign'],
};
function payload(x) {
  const n = x.items.length, [title, url] = TXT[x.kind](n), L = x.items.map(i => i.line);
  const p = { title, body: L.slice(0, 4).join('\n') + (n > 4 ? `\n+${n - 4} more` : ''), tag: x.kind == 'n-asm' ? 'n-asm-' + x.items[0].ref : x.kind, url, requireInteraction: x.kind != 'n-coday', vibrate: [200, 100, 200] };
  if (x.kind == 'n-asm') p.body += '\nTap ✓ Done when the documents are added.';
  return p;
}

const KINDS = Object.keys(TXT);
async function run(D, P) {
  const now = D.now(), yday = istDate(now - 864e5), since = new Date(now - NEW_MS).toISOString(), c3 = new Date(now - 3 * 864e5).toISOString();
  const roles = await D.sb('alert_roles?select=role,email').catch(() => []) || [];
  const subs = await D.sb('push_subscriptions?select=id,user_id,endpoint,p256dh,auth,email') || [];
  if (!subs.length) return { notify: 0 };
  const sel = 'id,candidate_id,client_id,interview_date,interview_time,round,is_technical,interview_type,duration_minutes,interview_status,tool_drive,call_team,assessment_id,source,backfilled,created_at,client:clients(name)';
  const a = await D.sbAll('interviews', sel, `interview_date=gte.${yday}&interview_status=in.(Scheduled,%22Date%20Pending%22)`);
  const dayStart = new Date(Date.parse(istDate(now) + 'T00:00:00+05:30')).toISOString(), from = dayStart < since ? dayStart : since;   // today's adds (counts) and the last 6 hours
  const b = await D.sbAll('interviews', sel, `created_at=gte.${encodeURIComponent(from)}`);
  const pend = await D.sbAll('interviews', sel, 'interview_status=eq.Date%20Pending&interview_date=is.null').catch(() => []);
  const byId = new Map(); [...a, ...b, ...pend].forEach(i => { i.client = i.client && typeof i.client == 'object' ? i.client.name || '' : i.client || ''; byId.set(i.id, i) });
  const interviews = [...byId.values()];
  const ids = [...new Set(interviews.map(i => i.candidate_id))], cands = [], seen = new Set();
  const csel = 'id,name,technical_poc_id,recruiter_poc_id,created_at,poc_assigned_at,merged_into,active';
  for (let k = 0; k < ids.length; k += 200) (await D.sb(`candidates?select=${csel}&id=${P.inList(ids.slice(k, k + 200))}`) || []).forEach(c => { seen.add(c.id); cands.push(c) });
  (await D.sb(`candidates?select=${csel}&or=(created_at.gte.${encodeURIComponent(c3)},poc_assigned_at.gte.${encodeURIComponent(since)})`) || []).forEach(c => { if (!seen.has(c.id)) cands.push(c) });
  const team = await D.sbAll('team_members', 'id,name,email');
  const day = new Date(now - 3 * 864e5).toISOString();
  const sends = await D.sb(`push_sends?select=kind,ref,user_id,n,last_at&kind=in.(${KINDS.join(',')})&last_at=gte.${encodeURIComponent(day)}`) || [];
  const acks = await D.sb(`push_ack?select=kind,ref,user_id,action&kind=eq.n-asm&at=gte.${encodeURIComponent(new Date(now - 60 * 864e5).toISOString())}`) || [];
  const list = plan({ now, interviews, cands, team, roles, subs, sends, acks });
  const dead = new Set(); let sent = 0;
  for (const x of list) {
    try { await D.sb('push_sends?on_conflict=kind,ref,user_id', { method: 'POST', body: x.items.map(i => ({ kind: x.kind, ref: i.ref, user_id: x.user, n: i.n, last_at: new Date(now).toISOString() })), prefer: 'resolution=merge-duplicates,return=minimal' }) } catch (e) { continue }
    const p = { ...x.payload };
    // "✓ Done" on an assessment alert stops it: one signed token per assessment call
    if (x.kind == 'n-asm' && process.env.CRON_SECRET) {
      p.tok = P.sign(process.env.CRON_SECRET, { k: 'n-asm', r: x.items[0].ref, u: x.user, e: now + 7 * 864e5 }); p.actions = [{ action: 'ack', title: '✓ Done' }];
    }
    sent += await P.deliver(D, subs.filter(s => s.user_id == x.user), p, dead);
  }
  if (dead.size) await D.sb(`push_subscriptions?id=${P.inList([...dead])}`, { method: 'DELETE' }).catch(() => {});
  return { notify: list.length, notifySent: sent };
}

module.exports = { plan, payload, run, needsPoc, isAsm, cpToAssign, KINDS };
