# Interview Operations Portal (TTOP + Call Pilots + Coordinator)

One app that hosts three portals with one Google sign-in, one Supabase database
(TTOP's tables) and one set of roles.

- **TTOP Portal** (`portals/ttop/`): the technical team's portal, unchanged.
  Its page is served byte-for-byte and its API functions run as they did on
  Vercel. Its data is protected by TTOP's own row-level security.
- **Call Pilots Operations Portal** (`portals/callpilots/`): the
  portal where the Pradeep Anna Team and the HYD team drive interview calls.
  It works on TTOP's interviews and incentives: a Call Pilots handler is the
  interview's **Tool Drive**. Every read and write goes through the `cp_*` SQL
  functions in `supabase/migrations/20261125000001_callpilots.sql`.
  The old Apps Script version is kept at the git tag `pre-callpilots-rewrite`.
  Plan and status: `docs/CALLPILOTS_PLAN.md`.
- **Coordinator Portal** (`portals/coordinator/`): one place for the
  coordinator: Candidates (bulk edit, duplicates, merge and unmerge, history),
  Interviews (add with the round-sequence check, Backfilled rounds, Date
  Pending, Paste & Import of the interview details and the Tool Drive list),
  Closures (paste & import, salary parsing) and Incentives (views, month
  close and reopen, CSV for payroll), plus the alerts shown at every login.
  Same data and incentive engine as TTOP; every read and write goes through
  the `co_*` SQL functions in `supabase/migrations/20261209000001_coordinator.sql`.
  Every change to candidates, interviews, closures and incentives is kept in
  `audit_log` (who, when, old and new value).

```
 /             home: Google sign-in; super admin Dashboard and People
 /ttop/        TTOP Portal   (+ /api/config, /api/interview-inbox…, /api/push-alerts, /sw.js, /manifest.json, /icons/…)
 /callpilots/  Call Pilots   (old /dhruva/ and /call-pilots/ links redirect here)
 /coordinator/ Coordinator Portal
```

## Roles

| Role | Portals | TTOP | Call Pilots | Coordinator |
|---|---|---|---|---|
| **Super admin** | All | Admin | Admin: everyone's data, Add and Assign Interviews | Yes |
| **Admin** | The ones ticked | Admin | Admin | When ticked |
| **User** | The ones ticked | Sees their own candidates | Handler: only their own calls and incentives | When ticked (full Coordinator view) |

How it is enforced:
- **Entry:** the server checks `app_users` before serving `/ttop/`, `/callpilots/` or `/coordinator/`.
- **TTOP:** the People list writes TTOP's own approval/admin flags through
  database triggers, so TTOP's RLS enforces it even for direct Supabase calls.
- **Call Pilots:** every `cp_*` function checks the caller's `app_users` row
  (from the login email in the Supabase JWT): handlers get their own rows only
  (matched by `interviews.tool_drive_member_id`, never by first name); admin-only
  functions refuse other callers. Nothing is granted to `anon`.
- **Coordinator:** every `co_*` function checks that the caller's `app_users`
  row has `coordinator` ticked (People page > Access > Coordinator) or is a
  super admin. Nothing is granted to `anon`.

## Super admin home

- **Dashboard:** one click into each portal; today's TTOP interviews and Call
  Pilots calls per team; reschedule requests and calls not updated; incentives
  this month per team and handler; recent activity from both portals.
- **People:** everyone with access, role, portals and last sign-in; people who
  signed in with Google but have no access yet (give access or block).

## Setup

Use **TTOP's existing Supabase project**. Do **not** run TTOP's
`reset_and_setup_DELETES_ALL_DATA.sql` on it: that file wipes the database.

1. **Database** (Supabase → SQL Editor, on a test project or branch first), in order:
   `20261124000004_combined_app.sql`, `20261124000006_admin_dashboard.sql`
   (both already run on the live project), then `20261125000001_callpilots.sql`.
   The last one only adds columns and functions, renames the portal id
   `dhruva` → `callpilots`, and marks Call Pilots handlers from the old user
   list (read the notice for anyone it could not match).
2. **Vercel environment variables** (see `.env.example`): TTOP's
   (`SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`,
   `CRON_SECRET`, `DB_*`, `VAPID_*`) plus `APP_SECRET`, `PUBLIC_URL`,
   `SUPER_ADMIN_EMAILS`.
3. **Google sign-in:** Supabase → Authentication → URL Configuration: the Site
   URL is the Vercel address and `https://<address>/` is in Redirect URLs.
4. **Deploy** to Vercel (Framework preset *Other*, no build command).
   `vercel.json` sends every request to `api/index.js` (Mumbai region).
5. **TTOP's schedules** (inbox, phone alerts) keep running unchanged. The Coverage Desk sync was removed on 2026-12-11. The Google Doc sync is back since 2026-12-12 (6 AM / 6 PM IST, `20261212000002_doc_sync_on.sql`): it brings into TTOP only Round 2 and above and technical 1st rounds of 60 minutes, matches candidates without creating them, and updates a call already in TTOP instead of adding it again. When the Coordinator saves a day in Paste & Import, a call already in TTOP that day is updated, every other Scheduled call of that day moves to Date Pending (not shown in the Coordinator's Date Pending list), and the sync leaves that day alone. Since 2026-12-12 interviews are added only in the Coordinator portal: TTOP's Add Interview page, pasted-list import and Email review page, and Call Pilots' Add Interviews page were removed (old links open Interviews / Calls).
   Also since 2026-12-12 candidates and assessments are added and updated only in the Coordinator portal (run `20261209000015_coordinator_import_assessments.sql`): Candidates → **⬆ Import Excel** adds the new candidates of a sheet and updates the ones already there (same email, phone or name, after a preview), the candidate form has the extra details (experience, domains, joining date, clients, visa), and there is an **Assessments** page. TTOP shows candidates and assessments read-only, and TTOP and Call Pilots no longer delete interviews; their Edit keeps the candidate and round fixed (status, prep, feedback, date, time and Tool Drive are still updated there). Admins see the Google Doc sync runs on TTOP → **Doc Sync**. TTOP's menu is one short list (Dashboard, Interviews with a List / Calendar switch, Candidates, Assessments, Closers, Incentives; admins also Team, Doc Sync, Activity Log, Settings); My calls and Reports open from the Dashboard, and the Clients and Promotion check pages were removed (their tables and data are kept).
   Merging two candidate records (since 2026-12-13, run `20261209000016_coordinator_merge_nobody.sql`): a round step incentive that is under both records with no person on one copy (blank or "Record missing"), unpaid and untouched, no longer blocks the merge - the copy with a person is kept and unmerge puts the other back. Paid, approved or reviewed copies, or two different people, still block it.
   Backfilled rounds (since 2026-12-13, run `20261213000001_incentive_backfilled_person.sql`): a round added later as Backfilled (for example a November round) with a Tool Drive person now gets the step into the next round (was "Record missing"); with no person the step stays "Record missing". The file recalculates only candidates with such a round; paid, reviewed, waiting-for-approval and closed-month incentives are not changed.
   TTOP **Assign Calls** (admins, since 2026-12-13, run `20261213000002_team_whatsapp_name.sql`): pick the Tool Drive and two supports for each call of a day (saved at once) and copy the WhatsApp message ("@name ... Please be available for the tool drive", "*AND ME*" / "*I will be available*" for yourself). Our team is the admin's own team (else Development), and only its people are offered; a call whose Tool Drive is from another team (HYD, Pradeep Anna, ...) is shown fixed and left out of the message. The @name is each person's WhatsApp name (Assign Calls → WhatsApp names; empty = portal name).
   **Android app (APK)**: see [docs/ANDROID_APP.md](docs/ANDROID_APP.md). TTOP is packaged with PWABuilder as a Trusted Web Activity that opens `/ttop/`; set `ANDROID_PACKAGE` and `ANDROID_SHA256` in Vercel so `/.well-known/assetlinks.json` lets it open full screen. Alerts are the existing phone alerts.
   **Candidate preparation alerts** (since 2026-12-13, run `20261213000003_prep_changed_at.sql`): every Technical POC gets a phone alert for their candidates' upcoming technical calls: prep Pending → "start preparing", again every 12 hours; prep In Progress → 6 hours after the change "check the preparation", again every 6 hours; Done stops it. One alert per POC; tapping it opens TTOP (`/ttop/#prep`) with a card per candidate to change the prep status.
   **More phone alerts** (since 2026-12-13, run `20261213000004_notifications.sql`, then add the coordinators to `alert_roles`): Technical POCs get a new candidate assigned, a new interview for their candidate (connect for prep) and assessment calls (add the documents, every 12 hours until ✓ Done). The `coordinator` role gets candidates needing a Technical POC, interviews added today (10 AM and 2 PM), new assessment calls and calls with the same client and round as another candidate. The `callpilots` role gets new candidates without a Recruiter POC, today's calls still to assign (10 AM, 2 PM, 6 PM) and Support needed. Call Pilots has its own **🔔 Phone alerts** switch (bottom of the menu). Rules in portals/ttop/api/_lib/notify.js.
   **Who has alerts on** (since 2026-12-14, run `20261214000001_alerts_status.sql`): Technical POCs without phone alerts on a device see a "Turn on phone alerts" card on the Dashboard until they do; admins see an **Alerts on** column (✓ devices / ✗ Off) on the Team page. Prep reminders are only recorded once a POC has a device, so the first one comes as soon as alerts are on.
   **Alert cards** (since 2026-12-14, run `20261214000002_alert_ack.sql`): every time TTOP opens (and when a phone alert is tapped) a popup shows a swipeable card per open alert: prep status buttons, assessment ✓ Done (also stops the phone reminder), new candidate, and for admins candidates needing a Technical POC (Assign to me), same client and round, new assessments and today's counts. "Got it" on news cards is remembered on that device.
   **Onsite calls** (since 2026-12-14, run `20261214000003_onsite_calls.sql`): the Doc sync reads the Google Doc as HTML, and a line highlighted in cyan / light blue (or saying "on site") is an onsite call (`interviews.onsite`). Onsite calls are always brought in: also on a day the Coordinator saved, also 1st rounds, and with no time they keep their date (Date Pending). The Coordinator's day list no longer moves them to Date Pending. TTOP **Onsite Calls** lists them day by day.
6. **After you sign off on the new Call Pilots portal:** run
   `supabase/migrations/20261126000001_callpilots_archive.sql`. It moves the old
   Apps Script data (`gs_*`) into the schema `archive_dhruva` (nothing deleted),
   unschedules the old every-minute job `iop-app-minute`, and drops the
   Dhruva-only app tables. Delete the archive later with
   `supabase/drop_archive_dhruva_AFTER_SIGNOFF.sql`.

`npm install && npm run check && npm start` runs the same app locally against
the same Supabase project.

## Tests

`npm test` runs every suite: TTOP (`portals/ttop/test`), Call Pilots
(`portals/callpilots/test`), Coordinator (`portals/coordinator/test`) and the
app (`test/`).
