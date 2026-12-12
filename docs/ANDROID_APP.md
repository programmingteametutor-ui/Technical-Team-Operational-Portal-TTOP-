# TTOP as an Android app (APK)

The APK is a **Trusted Web Activity**: a small Android app that opens the live TTOP site full screen
(no browser bar). Everything inside is the same portal, so every deploy shows up in the app at once:
no new APK is needed unless the name or icon changes.

Notifications are the portal's existing phone alerts (Web Push): a technical call in 10 minutes, a call
with no Tool Drive, reminders. In the app they arrive like message notifications: on the lock screen and
as a pop-up at the top of the screen, with **Got it / Snooze** on alarms.

Needs on the phone: Android 7 or later and **Google Chrome** installed and up to date (the app uses Chrome inside).

## 1. Make the APK (PWABuilder, about 5 minutes, nothing to install)

1. Open **https://www.pwabuilder.com** and enter the TTOP address: `https://<your-site>/ttop/`. Press **Start**.
2. Press **Package for stores** → **Android** → **Generate Package** → **Options**:
   - **Package ID**: a fixed id for the app, for example `com.yourcompany.ttop` (never change it later).
   - **App name** `TTOP Portal`, **Launcher name** `TTOP`.
   - **Start URL**: `/ttop/`
   - **Notification delegation**: **on** (the portal's alerts show as the app's notifications).
   - **Signing key**: **Create new**. Fill in the name / organisation fields.
3. **Download**. The zip contains:
   - `*.apk` (the app to install; use the `-signed.apk` file),
   - `signing.keystore` and `signing-key-info.txt` (**keep both safe**, outside git: an update of the app
     must be signed with the same key),
   - `assetlinks.json` (step 2 needs two values from it).

## 2. Let the site trust the app (Vercel, once)

Open `assetlinks.json` from the zip. In **Vercel → the project → Settings → Environment Variables** add:

| Name | Value (from assetlinks.json) |
|---|---|
| `ANDROID_PACKAGE` | `package_name`, e.g. `com.yourcompany.ttop` |
| `ANDROID_SHA256` | the `sha256_cert_fingerprints` value, e.g. `AB:CD:…` (several: comma separated) |

Redeploy. Check `https://<your-site>/.well-known/assetlinks.json`: it must show the package name and the
fingerprint. Without this the app still works, but with a small browser bar at the top.

## 3. Install on a phone

1. Send the `-signed.apk` file to the phone (WhatsApp to yourself, Google Drive, USB).
2. Open it. Android asks to allow installing from that app (**Install unknown apps**): allow it, then **Install**.
   (Play Protect may warn because the app is not from the Play Store: choose **Install anyway**.)
3. Open **TTOP**, sign in.
4. Tap your **name / initials at the top right → 📱 Install app & phone alerts → 🔔 Turn on phone alerts**, allow notifications, then **Send test** (also at the bottom of Dashboard → My calls).
   Switch on **Alarms on this device** for the repeating call alarms.
5. For the pop-up and lock screen: phone **Settings → Apps → TTOP → Notifications**: allow, and turn on
   **Pop on screen** (or "Floating notifications") and **Lock screen**. Some phones (Xiaomi, Oppo, Vivo,
   Samsung) also need **Battery → Unrestricted** for TTOP and Chrome so alerts arrive while the phone sleeps.

## Updating

- Portal changes: nothing to do, the app always opens the live site.
- New icon or name: make the APK again in PWABuilder with **the same Package ID and the existing
  signing key** (Options → Signing key → Use mine → upload `signing.keystore`), then install it over the old one.
