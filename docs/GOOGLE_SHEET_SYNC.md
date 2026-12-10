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
- **When it sends:** only when the button is pressed. Saving calls in the portal does not send anything.

The setup below takes about 5 minutes. It needs a Google account that can edit the sheet and access to the Vercel project.

## 1. Add the script to the sheet

1. Open the **Call Tracker** sheet, then **Extensions → Apps Script**.
2. Delete what is in `Code.gs`, then paste the whole of [`scripts/google-sheet/InterviewBot.gs`](../scripts/google-sheet/InterviewBot.gs).
3. Press **Save** (the disk icon).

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
3. Choose **Deploy**, then **Authorize access**, and allow it with the account that edits the sheet.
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

## If something goes wrong

| Message | What to do |
|---|---|
| "The Google Sheet is not connected yet" | Step 4 is not done, or Vercel was not redeployed after adding the variables. |
| "Wrong key" | `SECRET` in the script properties and `SHEET_SYNC_SECRET` in Vercel differ. |
| "did not answer properly. Check its deployment" | **Who has access** is not **Anyone**, or the URL is not the `/exec` one. |
| "Tab "InterviewBot 2026" not found" | The tab was renamed. Change `TAB` at the top of the script and redeploy it (step 6). |

## 6. Changing the script later

Paste the new code, then **Deploy → Manage deployments**. Edit (the pencil) the existing deployment, set **Version** to **New version**, and choose **Deploy**.

This keeps the URL, so Vercel does not need changing. **New deployment** would make a new URL.
