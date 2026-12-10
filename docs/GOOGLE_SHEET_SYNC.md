# Send to Google Sheet: one-time setup

The Coordinator Portal has a **📤 Send to Google Sheet** button in **Interviews → Paste & Import**.
Pressing it writes that day into the **Call Tracker** sheet, tab **InterviewBot 2026**, in the layout the tab already uses:

| Column | What is written |
|---|---|
| B (first row) | The day heading, for example `12/10/2026 Thursday` |
| A | 1, 2, 3 … one per interview details line |
| B | Each interview details line exactly as pasted, in the pasted order (also lines the portal could not read) |
| D | Each line of the **Pradeep Anna** Tool Drive list as pasted, in its own order |
| E | The interview details line of that call (empty when no details line matches) |
| F | The Tool Drive person, as written in the list |

- **Where it goes:** a new day is added at the bottom, after two empty rows.
- **Sending the same day again:** if that day is already in the tab (same heading in column B), its block is replaced where it is, not added twice.
- **What is never touched:** other days, other tabs and the summary at the top.
- **When it sends:** the day is written only when the button is pressed. After that, column F follows Tool Drive changes made in the portal by itself, every 5 minutes (step 6).

The setup below takes about 5 minutes. It needs a Google account that can edit the sheet and access to the Vercel project.

## 1. Make a separate script project

Do **not** use the sheet's own **Extensions → Apps Script**. The Interview Bot already lives there, with more than 50 saved properties, and it must stay as it is.

1. Go to [script.google.com](https://script.google.com) with the account that edits the sheet, and choose **New project**.
2. Rename the project (top left) to `Portal → Call Tracker sync`.
3. Delete the empty `myFunction` in `Code.gs`, then paste the whole of [`scripts/google-sheet/InterviewBot.gs`](../scripts/google-sheet/InterviewBot.gs).
4. Press **Save** (the disk icon). The script opens the sheet by its ID, which is already at the top of the file (`SHEET_ID`).

## 2. Set the key

1. In Apps Script, open **Project Settings** (the gear on the left).
2. Under **Script properties**, choose **Add script property**.
3. Set **Property** to `SECRET`, and **Value** to a long random key. Keep the key; step 4 needs the same one.
4. Choose **Save script properties**.

## 3. Deploy it as a web app

1. Choose **Deploy → New deployment**. At **Select type** (the gear), choose **Web app**.
2. Fill in the deployment settings:
   - **Description:** `Portal sync`
   - **Execute as:** **Me**. The script writes to the sheet with your access.
   - **Who has access:** **Anyone**. The portal's server has no Google login; the key from step 2 is what protects it.
3. Choose **Deploy**, then **Authorize access**, and allow it with the account that edits the sheet. Google asks for access to "all your spreadsheets", because the script opens the sheet by its ID; it only writes to the **InterviewBot 2026** tab.
   - If Google shows "Google hasn't verified this app": choose **Advanced → Go to … (unsafe)**. The script is your own.
4. Copy the **Web app URL**. It ends in `/exec`.

## 4. Give the portal the address and the key

1. In Vercel, open the project, then **Settings → Environment Variables**.
2. Add two variables:
   - `SHEET_SYNC_URL`: the Web app URL from step 3
   - `SHEET_SYNC_SECRET`: the same key as in step 2
3. **Redeploy** the latest deployment so the server reads them.

## 5. Try it

1. In the Coordinator Portal, open **Interviews → Paste & Import**.
2. Paste the day's interview details and Tool Drive list.
3. Press **📤 Send to Google Sheet**. The window shows the day, the line counts and the first rows.
4. Press **Send**. The message says the row where the day starts.
5. Check the tab. Sending the same day again replaces it.

## 6. Column F follows the portal (every 5 minutes)

After a day is in the tab, column F keeps up with Tool Drive changes made anywhere in the portal: Call Pilots Assign, the Coordinator edit window, TTOP.

Every 5 minutes, the script asks the portal for the calls of the days shown in the tab, from 7 days back to 7 days ahead. It finds the call for each Tool Drive row (column D) by its time and name, then sets F:

| The call in the portal | Column F |
|---|---|
| Has a Tool Drive person | That person. If F already names the same person in a shorter form (`Karthik N` for Karthik Nimmala, `Pradeep Anna` for Pradeep), F is left as it is. |
| Cancelled | `Cancelled` |
| Nobody on it, marked Support needed | `Support needed` |
| Rescheduled, nobody on it, or no call found for the row | F is not changed |

Only column F is written. Columns A–E, other days and other tabs are never changed.

Setup, in the same script project:

1. Paste the latest [`InterviewBot.gs`](../scripts/google-sheet/InterviewBot.gs) and save.
2. Go to **Project Settings → Script properties** and add **`PORTAL_URL`**: the portal's address, for example `https://your-portal.vercel.app`. Use the address only, with no `/coordinator/` at the end.
3. In the editor, choose **`installTrigger`** in the function list at the top, then press **Run ▶**.
   - Allow the new permissions (connecting to an external service, running on a schedule).
   - The log shows the first run, for example `{"ok":true,"changed":3,"days":4}`.
4. Update the web app deployment as in step 7, so **Send to Google Sheet** runs the latest code too.

Check it: **Triggers** (the clock icon on the left) lists `syncToolDrives` every 5 minutes. **Executions** shows each run.

## If something goes wrong

| Message | What to do |
|---|---|
| "The Google Sheet is not connected yet" | Step 4 is not done, or Vercel was not redeployed after adding the variables. |
| "Wrong key" | `SECRET` in the script properties and `SHEET_SYNC_SECRET` in Vercel differ. |
| "did not answer properly. Check its deployment" | **Who has access** is not **Anyone**, or the URL is not the `/exec` one. |
| Column F does not change | Look under **Executions**. "Set PORTAL_URL and SECRET": add them (step 6). "Wrong key": `SECRET` differs from `SHEET_SYNC_SECRET` in Vercel. A row whose time or name differs a lot from the portal's call is left as it is. |
| "Tab "InterviewBot 2026" not found" | The tab was renamed. Change `TAB` at the top of the script and redeploy it (step 7). |

## 7. Changing the script later

Paste the new code, then **Deploy → Manage deployments**. Edit (the pencil) the existing deployment, set **Version** to **New version**, and choose **Deploy**.

This keeps the URL, so Vercel does not need changing. **New deployment** would make a new URL.
