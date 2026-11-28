// send-push: sends one notification row as a web push to every device of its user.
// Called by the notifications_push trigger (pg_net) with {"id": "<notification id>"}
// and the x-webhook-secret header. Also accepts a Database Webhook payload ({record: {id}}).
//
// Secrets (supabase secrets set): VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, WEBHOOK_SECRET,
// optional VAPID_SUBJECT. SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are provided by Supabase.
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2.49.4";

const env = (k: string) => Deno.env.get(k) ?? "";
const SECRET = env("WEBHOOK_SECRET");
webpush.setVapidDetails(
  env("VAPID_SUBJECT") || "https://alexislamont1992.github.io/spots/",
  env("VAPID_PUBLIC_KEY"),
  env("VAPID_PRIVATE_KEY"),
);
const db = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"), {
  auth: { persistSession: false },
});

function sameSecret(a: string, b: string): boolean {
  const x = new TextEncoder().encode(a), y = new TextEncoder().encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}
const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "POST only" });
  if (!SECRET || !sameSecret(req.headers.get("x-webhook-secret") ?? "", SECRET)) {
    return json(401, { error: "unauthorized" });
  }
  const body = await req.json().catch(() => ({}));
  const id = body?.id ?? body?.record?.id;
  if (typeof id !== "string") return json(400, { error: "missing notification id" });

  const { data: n, error } = await db.from("notifications")
    .select("id,user_id,plan_id,title,body,url").eq("id", id).maybeSingle();
  if (error) return json(500, { error: error.message });
  if (!n) return json(404, { error: "notification not found" });

  const { data: subs, error: e2 } = await db.from("push_subscriptions")
    .select("id,endpoint,p256dh,auth").eq("user_id", n.user_id);
  if (e2) return json(500, { error: e2.message });

  const payload = JSON.stringify({ id: n.id, title: n.title, body: n.body, url: n.url, tag: n.plan_id ?? n.id });
  let sent = 0;
  const removed: string[] = [], failed: { status?: number; message: string }[] = [];
  await Promise.all((subs ?? []).map(async (s) => {
    try {
      await webpush.sendNotification(
        { endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
        payload,
        { TTL: 60 * 60 * 24, urgency: "high" },
      );
      sent++;
    } catch (err) {
      const status = (err as { statusCode?: number }).statusCode;
      if (status === 404 || status === 410) {          // device unsubscribed or expired
        await db.from("push_subscriptions").delete().eq("id", s.id);
        removed.push(s.id);
      } else {
        failed.push({ status, message: String((err as Error).message ?? err).slice(0, 200) });
      }
    }
  }));
  if (failed.length) console.error("push failures", JSON.stringify({ id: n.id, failed }));
  return json(200, { id: n.id, devices: subs?.length ?? 0, sent, removed: removed.length, failed });
});
