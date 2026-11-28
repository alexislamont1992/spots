// Fill these in from Supabase: Project Settings → API (or the "Connect" button).
// The anon / publishable key is meant to be public: it only grants what the
// RLS policies in schema.sql allow. Never put the service_role / secret key here.
window.SPOTS_CONFIG = {
  SUPABASE_URL: "https://vprgwjephkxbxbfogdom.supabase.co",
  SUPABASE_ANON_KEY: "sb_publishable_oh9uIMJmpo2T7jkqPhiksg_68YygL-D",
  // Web push: the PUBLIC VAPID key only. The private key lives in Supabase secrets, never here.
  VAPID_PUBLIC_KEY: "BED6sM2joWyBYhEBcHUOszQOx7-DmGm0zJG08q7uEhcXo028ZNWyHb35LMqk-AP6Vxhl3Sk1z_BG4Y9HLLVXD-c",
};
