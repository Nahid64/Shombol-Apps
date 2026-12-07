// Edit the values below, commit, and let GitHub Actions rebuild the APK.
window.APP_CONFIG = {
  // Supabase project (Project Settings -> API). The publishable key is safe to ship in the app.
  SUPABASE_URL: "https://rlwlrchdwclbishenmvq.supabase.co",
  SUPABASE_ANON_KEY: "sb_publishable_5jP0JFQdc8r7dGnhVYI7pg_A_FQhxqE",

  // Fallback only: the real login-address setting is read from Supabase (table app_config) when the app opens.
  AUTH_DOMAIN: "gmail.com",

  // Where customers send the subscription payment
  PAYMENT_NUMBERS: { bKash: "01756475499", Nagad: "01756475499" },
  PAYMENT_METHODS: ["bKash", "Nagad"],
  PAYMENT_ACCOUNT_TYPE: "Personal",   // shown next to the number, e.g. Personal / Agent / Merchant

  // Public link of version.json (see docs/RELEASE_GUIDE.md). Leave empty to switch update notices off.
  UPDATE_JSON_URL: "",
  SUPPORT_PHONE: ""
};
