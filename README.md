# SHOMBOL (সম্বল)
Shop manager for Bangladesh: stock, invoices (Pending / Confirmed / Partial / Cancelled), parcels (Entered / Handed over /
On the way / Delivered, live Steadfast), customers with dues, ledger, costs, reports, cloud memory, English / বাংলা.
Native Android shell (WebView) + web UI in `app/src/main/assets/index.html`.

## 1. Supabase setup (do these in order)
1. **Backup first**: Table Editor -> `subscriptions` -> Export CSV. Keep the file.
2. Best: create a SECOND free Supabase project and try everything there first.
3. Authentication -> Providers -> **Email**: Enable ON, **Confirm email OFF**, Minimum password length **8**.
   Providers -> **Phone**: leave OFF (SMS providers cost money). Authentication -> Rate Limits: keep sign-in/sign-up limits ON.
4. SQL Editor -> run `supabase/shombol_v3.sql` (it only ADDS tables/functions; your old data is not touched).
5. Put your project URL + publishable key in `app/src/main/assets/config.js`. `AUTH_DOMAIN` must equal the `auth_domain`
   row in table `app_config` (default `phone.shombol.app`). If sign-up says the address is rejected, change it in both places.
6. Never put the `service_role` key anywhere in this repository.

## 2. How accounts work
* Login = mobile number + password (Supabase Auth; the number becomes an internal address like `8801XXXXXXXXX@phone.shombol.app`; no SMS, no cost).
* One active device: a new login signs the old device out (enforced in the database, `accounts.active_session`).
* New numbers get a 14-day trial once; deleting the account or reinstalling never restarts it (`trial_registry`).
* Old-version (PIN) users tap "Used the old version?" once, enter their old PIN and choose a password.
  Paid plans keep their exact expiry; free/expired users get one 14-day migration trial.
* Password recovery is admin-assisted (see the guide at the bottom of the SQL). SMS recovery would need a paid SMS provider and is NOT enabled.
* Cloud memory: trial and paid users sync automatically. After a plan ends nothing is deleted; restoring still works, saving changes needs a plan.
  Retention setting: `app_config.retention_days` (365). Nothing is removed automatically.

## 3. Admin work (Table Editor)
* Approve/reject payment: `payment_requests` -> status dropdown. Plans: 3 months ৳499, 6 months ৳799, 1 year ৳1,899 (table `plans`).
* Suspend an account: `accounts.status`.  Logs: `account_log`, `subscription_events`, `payment_audit`.

## 4. Build the APK (GitHub Actions)
Keep the repository **private** and turn on two-factor authentication on your GitHub account.
Actions tab -> "Build SHOMBOL APK" -> run -> Artifacts -> `SHOMBOL-debug-apk`.
This is still a DEBUG build. A signed release APK + AAB is the next step (needs your keystore stored in GitHub Secrets).
