# Release guide (everything can be done from an Android phone)

## A. Make the signing key ONCE (Termux)
A keystore is the permanent identity of the app. **If you lose it you can never update the installed app.** Back it up in two safe places.
1. Install **Termux** (from F-Droid). In Termux run:
   `pkg update && pkg install openjdk-17 -y`
2. Create the key (choose a strong password; write the answers on paper):
   `keytool -genkeypair -v -keystore shombol.jks -alias shombol -keyalg RSA -keysize 2048 -validity 10000`
3. Turn it into text: `base64 -w0 shombol.jks > shombol.jks.b64` then show it: `cat shombol.jks.b64` (long text; copy it).
4. GitHub (private repo) > Settings > Secrets and variables > Actions > New repository secret. Add four secrets:
   `KEYSTORE_BASE64` (the long text), `KEYSTORE_PASSWORD`, `KEY_ALIAS` (= shombol), `KEY_PASSWORD`.
5. Copy `shombol.jks` to two safe places (for example your own cloud drive + a second phone), then delete the .b64 text file.
   Never upload the keystore or its passwords to the repository, chat or e-mail.

## B. Build a signed release
Actions > **Release SHOMBOL (signed APK + AAB)** > Run workflow > type the version (for example 1.4.0) > Run.
When it is green: open the run > Artifacts > `SHOMBOL-release-apk` (customer APK) and `SHOMBOL-release-aab` (future Play Store).
The step "Check the APK signature" must be green. Do **not** give customers the debug build.

## C. Give the APK to customers (the repo is private, so GitHub links do not work for them)
Free option: Supabase > Storage > create a **public** bucket `downloads`, upload `SHOMBOL-release.apk` and a file `version.json`:
`{"version":"1.4.0","apk":"https://<project>.supabase.co/storage/v1/object/public/downloads/SHOMBOL-release.apk","notes":"What is new"}`
Put the public link of `version.json` in `app/src/main/assets/config.js` as `UPDATE_JSON_URL`. The app then tells users when a newer version exists.
(Public bucket = anyone with the link can download the APK; that is normal for a shop app and contains no secrets.)

## D. Weekly encrypted database backup
GitHub secrets: `SUPABASE_DB_URL` = Supabase > Connect > **Session pooler** connection string (the direct one is IPv6-only and GitHub cannot reach it);
`BACKUP_PASSPHRASE` = a long passphrase only you know. Actions > **Database backup** > Run workflow once to test.
Restore drill (do it once on a TEST project): download the artifact, `gpg -d shombol-db-DATE.tar.gpg | tar -x`, then run `backup/public.sql` in the test project.
The weekly run also stops the free project from pausing.

## E. Safety checklist
Private repository, 2-factor login on GitHub, no `service_role` key anywhere, keystore only in Secrets + your two backups.
