// Verschickt die tägliche Einladung zur Tagesbesprechung und Hinweise auf zugeteilte Aufgaben als Web-Push.
// "due" darf jeder auslösen: Was fällig ist, entscheidet allein die Datenbank, und jede Familie wird pro Tag nur einmal vergeben.
import webpush from "npm:web-push@3.6.7";

const ORIGIN = "https://marcelsystemsafari.github.io";
const cors = {
  "Access-Control-Allow-Origin": ORIGIN,
  "Access-Control-Allow-Headers": "content-type, apikey",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

async function db(fn: string, args: unknown) {
  const secret = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")!)["default"];
  const r = await fetch(Deno.env.get("SUPABASE_URL") + "/rest/v1/rpc/" + fn, {
    method: "POST", headers: { apikey: secret, "Content-Type": "application/json" }, body: JSON.stringify(args),
  });
  const t = await r.text();
  if (!r.ok) throw new Error(fn + " " + r.status + " " + t.slice(0, 200));
  return t ? JSON.parse(t) : null;
}

type Keys = { publicKey: string; privateKey: string };
let keys: Keys | null = null;
// Das Schlüsselpaar entsteht beim ersten Aufruf und bleibt in der Datenbank, nur für den Server lesbar.
async function vapid(): Promise<Keys> {
  if (!keys) keys = await db("fd_server_key", { p_name: "vapid", p_new: null }) ?? await db("fd_server_key", { p_name: "vapid", p_new: webpush.generateVAPIDKeys() });
  return keys!;
}

type Sub = { endpoint: string; p256dh: string; auth: string };
async function send(s: Sub, title: string, body: string): Promise<number> {
  const k = await vapid();
  const d = webpush.generateRequestDetails(
    { endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
    JSON.stringify({ title, body, url: "./" }),
    { vapidDetails: { subject: ORIGIN + "/familien-dashboard/", ...k }, TTL: 3 * 3600, urgency: "high" },
  );
  const headers = Object.fromEntries(Object.entries(d.headers).filter(([h]) => h !== "Content-Length").map(([h, v]) => [h, String(v)]));
  let status = 0;
  for (let i = 0; i < 2; i++) {
    try {
      const r = await fetch(d.endpoint, { method: "POST", headers, body: d.body, redirect: "manual", signal: AbortSignal.timeout(10_000) });
      status = r.status;
      const text = await r.text();
      if (status >= 400) console.error("push", status, text.slice(0, 200));
    } catch (e) { console.error("push", String(e)); }
    if (status && status < 500) break;
  }
  if (status === 404 || status === 410) await db("fd_push_drop", { p_endpoint: s.endpoint });
  return status;
}

const n = (x: number, one: string, many: string) => x + " " + (x === 1 ? one : many);

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  try {
    if (req.method === "GET") return json({ publicKey: (await vapid()).publicKey });
    if (req.method !== "POST") return json({ error: "method" }, 405);
    const b = await req.json().catch(() => ({}));
    if (b.action === "hello") {
      if (!/^[a-f0-9]{32}$/.test(b.token || "") || typeof b.endpoint !== "string") return json({ error: "bad_request" }, 400);
      const s = await db("fd_push_one", { p_token: b.token, p_endpoint: b.endpoint });
      if (!s) return json({ error: "unknown_device" }, 404);
      const status = await send(s, "Mitteilungen sind an", `Ab jetzt laden wir euch jeden Tag um ${s.planTime} Uhr zur Tagesbesprechung ein.`);
      return json({ ok: status >= 200 && status < 300, status });
    }
    if (b.action === "assigned") {
      if (!/^[a-f0-9]{32}$/.test(b.token || "") || !/^[a-f0-9-]{36}$/.test(b.id || "")) return json({ error: "bad_request" }, 400);
      const m = await db("fd_push_notice", { p_token: b.token, p_id: b.id, p_by: String(b.by || "") });
      if (!m) return json({ sent: 0 });
      const text = [m.title, [m.day, m.time && m.time + " Uhr"].filter(Boolean).join(", "), m.by && "von " + m.by].filter(Boolean).join(" · ");
      const res = await Promise.all(m.subs.map((s: Sub) => send(s, m.both ? "Neu für euch beide" : "Neu für dich", text).catch((e) => { console.error(String(e)); return 0; })));
      return json({ sent: res.filter((s) => s >= 200 && s < 300).length, tried: res.length });
    }
    if (b.action === "due") {
      let sent = 0, failed = 0;
      for (const f of await db("fd_push_claim", {})) {
        const parts = [f.today ? n(f.today, "Aufgabe", "Aufgaben") + " für heute" : "Heute ist noch frei"];
        if (f.late) parts.push(f.late + " von vorher offen");
        const res = await Promise.all((f.subs || []).map((s: Sub) => send(s, "Zeit für eure Tagesbesprechung", parts.join(", ") + ". Wer macht was?").catch((e) => { console.error(String(e)); return 0; })));
        for (const s of res) if (s >= 200 && s < 300) sent++; else failed++;
      }
      return json({ sent, failed });
    }
    return json({ error: "bad_request" }, 400);
  } catch (e) { console.error(String(e)); return json({ error: "server" }, 500); }
});
