// Prečíta inzerát z vloženého odkazu (Bazoš, Nehnuteľnosti.sk, TopReality, web realitky…) a vráti jeho text,
// aby skener v aplikácii našiel podobné inzeráty (ten istý byt na inom portáli, rovnaký predajca). 15. 12. 2026.
// Volá ju prihlásený maklér s prístupom k skeneru. Stiahne len verejnú stránku – žiadne prihlasovanie ani „zobraz číslo“.
import { createClient } from "jsr:@supabase/supabase-js@2";

const CORS = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS" };
const MAX_BAJTOV = 3_000_000;

import { rozober } from "./rozbor.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: CORS });
  const json = (o: unknown, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });
  if (req.method !== "POST") return json({ chyba: "Nepovolené" }, 405);
  const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  const { data: u } = await db.auth.getUser(token);
  if (!u?.user) return json({ chyba: "Prihláste sa znova." }, 401);
  const { data: m } = await db.from("makleri").select("aktivny, rola, pristup").eq("id", u.user.id).maybeSingle();
  if (!m?.aktivny || (m.rola !== "admin" && !(m.pristup || []).includes("inzeraty"))) return json({ chyba: "Nemáte prístup k skeneru." }, 403);

  let telo: { url?: string } = {};
  try { telo = await req.json(); } catch { /* nič */ }
  let adr: URL;
  try { adr = new URL(String(telo.url || "").trim().replace(/^(?!https?:\/\/)/i, "https://")); } catch { return json({ chyba: "Toto nie je platný odkaz." }, 400); }
  const host = adr.hostname.toLowerCase();
  // len verejné weby – žiadne adresy IP, localhost ani vnútorné siete
  if (!/^https?:$/.test(adr.protocol) || (adr.port && !["80", "443"].includes(adr.port)) || /^[\d.]+$/.test(host) || host.includes(":") ||
      !host.includes(".") || /(^|\.)(localhost|local|internal|lan|home|supabase\.co|supabase\.in)$/.test(host)) {
    return json({ chyba: "Tento odkaz sa nedá prečítať." }, 400);
  }

  let h = "";
  try {
    const ctrl = new AbortController(); const t = setTimeout(() => ctrl.abort(), 12_000);
    const r = await fetch(adr.href, { signal: ctrl.signal, redirect: "follow", headers: {
      "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36",
      "Accept": "text/html,application/xhtml+xml", "Accept-Language": "sk-SK,sk;q=0.9,cs;q=0.7" } });
    clearTimeout(t);
    if (!r.ok) return json({ chyba: r.status === 404 || r.status === 410 ? "Inzerát na portáli už nie je (stránka neexistuje)." : "Portál stránku nevydal (chyba " + r.status + ")." }, 200);
    const typ = r.headers.get("content-type") || "";
    if (typ && !/html|xml|text/i.test(typ)) return json({ chyba: "Odkaz nevedie na stránku s inzerátom." }, 200);
    const telo2 = new Uint8Array(await r.arrayBuffer()).slice(0, MAX_BAJTOV);
    const cs = (typ.match(/charset=([\w-]+)/i) || [])[1] || "utf-8";
    try { h = new TextDecoder(cs).decode(telo2); } catch { h = new TextDecoder("utf-8").decode(telo2); }
  } catch (e) {
    return json({ chyba: (e as Error)?.name === "AbortError" ? "Portál neodpovedal včas – skúste o chvíľu." : "Stránku sa nepodarilo stiahnuť." }, 200);
  }

  return json({ ok: true, url: adr.href, host, ...rozober(h) });
});
