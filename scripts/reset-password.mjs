#!/usr/bin/env node
// Reset a Spots user's password (logins use hidden username@spots.app emails,
// so Supabase's reset emails can't reach anyone).
//
//   node scripts/reset-password.mjs <username> <new-password>
//
// Reads SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY from .env next to this repo's
// README. The service role key bypasses all security rules: keep it in .env only
// (.env is git-ignored). Never put it in config.js or anywhere on the website.

import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const DOMAIN = "spots.app";
const root = join(dirname(fileURLToPath(import.meta.url)), "..");

function loadEnv() {
  let text;
  try { text = readFileSync(join(root, ".env"), "utf8"); }
  catch { fail(`No .env file found at ${join(root, ".env")}. See the README.`); }
  const env = {};
  for (const line of text.split(/\r?\n/)) {
    const m = line.match(/^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*$/);
    if (m) env[m[1]] = m[2].replace(/^(['"])(.*)\1$/, "$2");
  }
  return env;
}

function fail(msg) { console.error("Error: " + msg); process.exit(1); }

const [rawUser, password] = process.argv.slice(2);
if (!rawUser || !password) fail("usage: node scripts/reset-password.mjs <username> <new-password>");
const username = rawUser.trim().replace(/^@/, "").toLowerCase();
if (!/^[a-z0-9_]{3,20}$/.test(username)) fail(`"${rawUser}" isn't a valid username (3–20 letters, numbers or _).`);
if (password.length < 8) fail("the new password needs at least 8 characters.");

const env = loadEnv();
const url = (env.SUPABASE_URL || "").replace(/\/+$/, "");
const key = env.SUPABASE_SERVICE_ROLE_KEY || "";
if (!url || !key) fail("set SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY in .env.");
if (key.startsWith("sb_publishable_")) fail("that's the publishable key. Use the service_role / secret key here.");

const headers = { apikey: key, Authorization: `Bearer ${key}`, "Content-Type": "application/json" };
async function call(path, opts = {}) {
  const r = await fetch(url + path, { ...opts, headers });
  const body = await r.text();
  if (!r.ok) fail(`${opts.method || "GET"} ${path} → ${r.status} ${body}`);
  return body ? JSON.parse(body) : null;
}

// Find the account: profiles.username first, then the auth users list by email.
const email = `${username}@${DOMAIN}`;
let id = (await call(`/rest/v1/profiles?select=id&username=eq.${encodeURIComponent(username)}`))[0]?.id;
for (let page = 1; !id; page++) {
  const { users = [] } = await call(`/auth/v1/admin/users?page=${page}&per_page=1000`);
  id = users.find((u) => (u.email || "").toLowerCase() === email)?.id;
  if (users.length < 1000) break;
}
if (!id) fail(`no account with username @${username}.`);

await call(`/auth/v1/admin/users/${id}`, { method: "PUT", body: JSON.stringify({ password }) });
console.log(`Password for @${username} updated. They can log in with it now.`);
