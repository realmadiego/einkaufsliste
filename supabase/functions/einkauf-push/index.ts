// Edge Function «einkauf-push»: verschickt Web-Push-Mitteilungen bei neuen Artikeln.
// In Supabase «Verify JWT» für diese Funktion ausschalten. Geschützt ist sie durch den geheimen Listenschlüssel.
// Es müssen keine Geheimnisse eingetragen werden: Das Schlüsselpaar entsteht beim ersten Aufruf.
const env = (n: string) => Deno.env.get(n) ?? "";
const secret = () => {
  try { const k = JSON.parse(env("SUPABASE_SECRET_KEYS")); if (k.default) return k.default as string; } catch { /* älteres Projekt */ }
  return env("SUPABASE_SERVICE_ROLE_KEY");
};
const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "content-type, apikey, authorization", "access-control-allow-methods": "POST, OPTIONS" };
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...CORS, "content-type": "application/json" } });

async function rpc(fn: string, body: unknown) {
  const k = secret(), headers: Record<string, string> = { "content-type": "application/json", apikey: k };
  if (k.startsWith("ey")) headers.authorization = "Bearer " + k;
  const r = await fetch(env("SUPABASE_URL") + "/rest/v1/rpc/" + fn, { method: "POST", headers, body: JSON.stringify(body) });
  const t = await r.text();
  if (!r.ok) throw new Error(fn + " " + r.status + " " + t.slice(0, 200));
  return t ? JSON.parse(t) : null;
}

const enc = new TextEncoder();
const b64 = (b: ArrayBuffer | Uint8Array) => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const unb64 = (s: string) => Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
const join = (...p: Uint8Array[]) => { const o = new Uint8Array(p.reduce((n, x) => n + x.length, 0)); let i = 0; for (const x of p) { o.set(x, i); i += x.length; } return o; };

async function keys() {
  let jwk = await rpc("einkauf_push_key", {});
  if (!jwk) {
    const p = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]) as CryptoKeyPair;
    const { kty, crv, x, y, d } = await crypto.subtle.exportKey("jwk", p.privateKey);
    jwk = await rpc("einkauf_push_key", { p_new: { kty, crv, x, y, d } });
  }
  return { jwk, pub: b64(join(new Uint8Array([4]), unb64(jwk.x), unb64(jwk.y))) };
}

async function hkdf(salt: Uint8Array, ikm: Uint8Array, info: Uint8Array, len: number) {
  const k = await crypto.subtle.importKey("raw", ikm, "HKDF", false, ["deriveBits"]);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt, info }, k, len * 8));
}

// Verschlüsselung nach RFC 8291 (aes128gcm)
async function seal(sub: Sub, text: string) {
  const ua = unb64(sub.keys.p256dh), auth = unb64(sub.keys.auth), salt = crypto.getRandomValues(new Uint8Array(16));
  const eph = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]) as CryptoKeyPair;
  const as = new Uint8Array(await crypto.subtle.exportKey("raw", eph.publicKey));
  const peer = await crypto.subtle.importKey("raw", ua, { name: "ECDH", namedCurve: "P-256" }, false, []);
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: "ECDH", public: peer }, eph.privateKey, 256));
  const ikm = await hkdf(auth, shared, join(enc.encode("WebPush: info\0"), ua, as), 32);
  const cek = await hkdf(salt, ikm, enc.encode("Content-Encoding: aes128gcm\0"), 16);
  const nonce = await hkdf(salt, ikm, enc.encode("Content-Encoding: nonce\0"), 12);
  const k = await crypto.subtle.importKey("raw", cek, "AES-GCM", false, ["encrypt"]);
  const body = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, k, join(enc.encode(text), new Uint8Array([2]))));
  return join(salt, new Uint8Array([0, 0, 16, 0, as.length]), as, body);
}

type Sub = { endpoint: string; keys: { p256dh: string; auth: string } };
// Nur echte Push-Dienste von Google, Apple, Mozilla und Microsoft
const okHost = (h: string) => h === "fcm.googleapis.com" || h === "updates.push.services.mozilla.com" || h.endsWith(".push.apple.com") || h.endsWith(".notify.windows.com");
function clean(s: any): Sub | null {
  try {
    const u = new URL(s.endpoint);
    if (u.protocol !== "https:" || u.port || !okHost(u.hostname)) return null;
    if (unb64(s.keys.p256dh).length !== 65 || unb64(s.keys.auth).length !== 16) return null;
    return { endpoint: u.href, keys: { p256dh: s.keys.p256dh, auth: s.keys.auth } };
  } catch { return null; }
}

// Seiten der App: Titel für Neuigkeiten und Erinnerungen
const PAGES: Record<string, [string, string]> = {
  einkauf: ["Neu auf der Einkaufsliste", "Erinnerung: Einkauf"],
  diego: ["Neu auf Diegos To-do-Liste", "Erinnerung für Diego"],
  laura: ["Neu auf Lauras To-do-Liste", "Erinnerung für Laura"],
};
const HELLO: Record<string, string> = { einkauf: "der Einkaufsliste", diego: "Diegos To-do-Liste", laura: "Lauras To-do-Liste" };
const pageOf = (p: unknown) => typeof p === "string" && p in PAGES ? p : "einkauf";

async function push(sub: Sub, title: string, body: string, page = "einkauf") {
  const { jwk, pub } = await keys();
  const head = b64(enc.encode(JSON.stringify({ typ: "JWT", alg: "ES256" }))) + "." +
    b64(enc.encode(JSON.stringify({ aud: new URL(sub.endpoint).origin, exp: Math.floor(Date.now() / 1000) + 43200, sub: "https://realmadiego.github.io/einkaufsliste/" })));
  const k = await crypto.subtle.importKey("jwk", jwk, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const sig = b64(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, k, enc.encode(head)));
  const r = await fetch(sub.endpoint, {
    method: "POST", body: await seal(sub, JSON.stringify({ title, body, page })),
    headers: { authorization: `vapid t=${head}.${sig}, k=${pub}`, "content-encoding": "aes128gcm", "content-type": "application/octet-stream", ttl: "86400", urgency: "high" },
  });
  if (r.status === 404 || r.status === 410) await rpc("einkauf_push_drop", { p_endpoint: sub.endpoint });
  if (!r.ok) console.error("push", r.status, (await r.text()).slice(0, 200));
  return r.status;
}

async function later(key: string) {
  await new Promise((r) => setTimeout(r, 15000));
  const jobs = await rpc("einkauf_push_take", { p_key: key });
  await Promise.all(jobs.map(({ sub, names, page }: { sub: Sub; names: string[]; page?: string }) => {
    const rest = names.length - 6;
    const p = pageOf(page);
    return push(sub, PAGES[p][0], names.slice(0, 6).join(", ") + (rest > 0 ? ` und ${rest} weitere` : ""), p);
  }));
}

async function due() {
  const jobs = await rpc("einkauf_push_due", {});
  await Promise.all(jobs.map(({ sub, page, name, note }: { sub: Sub; page: string; name: string; note?: string }) => {
    const p = pageOf(page);
    return push(sub, PAGES[p][1], name + (note ? "\n" + note : ""), p).catch((e) => console.error(String(e)));
  }));
  return jobs.length;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  try {
    const b = await req.json();
    if (b.action === "key") return reply({ key: (await keys()).pub, v: await rpc("einkauf_push_version", {}).catch(() => 1) });
    // Kommt jede Minute von pg_cron. Verschickt nur, was fällig ist, darum braucht es keinen Schlüssel.
    if (b.action === "due") return reply({ sent: await due() });
    if (typeof b.list !== "string" || !/^[a-z0-9]{32}$/.test(b.list) || typeof b.device !== "string" || !/^[a-z0-9]{8,40}$/.test(b.device)) return reply({ error: "ungueltig" }, 400);
    if (b.action === "off") { await rpc("einkauf_push_sub", { p_key: b.list, p_device: b.device, p_sub: null }); return reply({ ok: true }); }
    if (b.action === "on") {
      const sub = clean(b.sub);
      if (!sub) return reply({ error: "ungueltiges Abo" }, 400);
      await rpc("einkauf_push_sub", { p_key: b.list, p_device: b.device, p_sub: sub, ...(Array.isArray(b.pages) ? { p_pages: b.pages.filter((p: unknown) => typeof p === "string" && p in PAGES) } : {}) });
      const p = pageOf(b.page);
      return reply({ ok: true, status: b.hello ? await push(sub, "Mitteilungen sind eingeschaltet", `Du erfährst hier, wenn etwas Neues auf ${HELLO[p]} steht.`, p) : 0 });
    }
    if (b.action === "news" && Array.isArray(b.ids)) {
      await rpc("einkauf_push_queue", { p_key: b.list, p_device: b.device, p_ids: b.ids.filter((x: unknown) => typeof x === "string").slice(0, 200) });
      // @ts-ignore EdgeRuntime gibt es nur bei Supabase
      EdgeRuntime.waitUntil(later(b.list).catch((e) => console.error(String(e))));
      return reply({ ok: true });
    }
    return reply({ error: "unbekannt" }, 400);
  } catch (e) { console.error(String(e)); return reply({ error: "Fehler" }, 500); }
});
