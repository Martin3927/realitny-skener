// Podpis na diaľku (stránka podpis.html a aplikácia).
//   akcia "pripravit" { id, pozvat }      (maklér, Authorization) → odtlačok a počet strán PDF, pozvánky e-mailom
//   akcia "pozvat"    { id, strana_id }   (maklér)                → pozvánku znova jednému človeku
//   akcia "poslat_pdf" { id }             (maklér)                → podpísané PDF znova všetkým e-mailom
//   akcia "kod"       { t }               (podpisujúci, odkaz)    → 6-miestny overovací kód na e-mail (platí 15 minút)
//   akcia "dokoncit"  { t } alebo { id }  (podpisujúci / maklér)  → keď podpísali všetci: podpísané PDF so záznamom o podpise
//   akcia "cron"      (x-kluc)                                    → dokončí podpísané dokumenty, ktoré stránka nestihla
// Beží so service role; podpisujúceho overuje odkaz, makléra jeho prihlásenie (práva overí databáza – podpis_detail).
// E-mail cez SMTP (port 465) ako ostatné funkcie – volá sa s ?forceFunctionRegion=eu-central-1 (schránka berie len EÚ).
import { createClient } from "jsr:@supabase/supabase-js@2";
import nodemailer from "npm:nodemailer@6.9.16";
import { PDFDocument } from "npm:pdf-lib@1.17.1";
import { APP_URL, kodPekne, nazovKanc, zostavPdf } from "./zaznam.ts";
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const odpoved = (stav: number, telo: unknown) =>
  new Response(JSON.stringify(telo), { status: stav, headers: { ...CORS, "Content-Type": "application/json; charset=utf-8" } });

// deno-lint-ignore no-explicit-any
type Any = any;

function esc(s: unknown) {
  return String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
}
function doBase64(u: Uint8Array) {
  let s = "";
  for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode(...u.subarray(i, i + 0x8000));
  return btoa(s);
}
async function sha256Hex(data: Uint8Array | string) {
  const b = typeof data === "string" ? new TextEncoder().encode(data) : data;
  const h = await crypto.subtle.digest("SHA-256", b);
  return Array.from(new Uint8Array(h)).map((x) => x.toString(16).padStart(2, "0")).join("");
}
function ipVolajuceho(req: Request) {
  const h = req.headers;
  return (h.get("cf-connecting-ip") || (h.get("x-forwarded-for") || "").split(",")[0] || h.get("x-real-ip") || "").trim().slice(0, 100) || null;
}
const nazovSuboru = (n: string) => (String(n).replace(/[\\/:*?"<>|\r\n]+/g, " ").replace(/\s+/g, " ").trim().slice(0, 90) || "dokument") + " (podpísané).pdf";

// ---------------------------------------------------------------- e-mail
type Priloha = { nazov: string; obsah: Uint8Array };
type Moznosti = { odMeno?: string; odpovedat?: string; prilohy?: Priloha[] };
async function posli(komu: string, predmet: string, html: string, o: Moznosti = {}) {
  const od = Deno.env.get("EMAIL_FROM") || Deno.env.get("SMTP_USER") || "";
  const odMeno = (o.odMeno || "Realitný týpek").replace(/["<>\r\n]/g, "").slice(0, 70);
  const odpovedat = o.odpovedat && /^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]+$/.test(o.odpovedat) ? o.odpovedat : "";
  const brevo = Deno.env.get("BREVO_API_KEY");
  if (brevo) {
    const r = await fetch("https://api.brevo.com/v3/smtp/email", {
      method: "POST",
      headers: { "api-key": brevo, "Content-Type": "application/json", accept: "application/json" },
      body: JSON.stringify({
        sender: { name: odMeno, email: od }, to: [{ email: komu }], subject: predmet, htmlContent: html,
        ...(odpovedat ? { replyTo: { email: odpovedat } } : {}),
        ...(o.prilohy?.length ? { attachment: o.prilohy.map((p) => ({ name: p.nazov, content: doBase64(p.obsah) })) } : {}),
      }),
    });
    if (!r.ok) throw new Error("Brevo " + r.status + ": " + (await r.text()).slice(0, 200));
    return;
  }
  const host = Deno.env.get("SMTP_HOST");
  if (!host) throw new Error("E-mail nie je nastavený");
  const t = nodemailer.createTransport({
    host, port: Number(Deno.env.get("SMTP_PORT") || 465), secure: (Deno.env.get("SMTP_SECURE") ?? "true") !== "false",
    auth: { user: Deno.env.get("SMTP_USER"), pass: Deno.env.get("SMTP_PASS") },
  });
  await t.sendMail({
    from: { name: odMeno, address: od }, to: komu, subject: predmet, html, ...(odpovedat ? { replyTo: odpovedat } : {}),
    ...(o.prilohy?.length ? { attachments: o.prilohy.map((p) => ({ filename: p.nazov, content: p.obsah, contentType: "application/pdf" })) } : {}),
  });
}
function obal(kanc: string, obsah: string) {
  return `<div style="font-family:Arial,sans-serif;max-width:560px;color:#1e2a35;line-height:1.55">
    <div style="border-bottom:3px solid #db9522;padding-bottom:8px;font-size:18px"><b>${esc(kanc)}</b></div>${obsah}
    <p style="color:#999;font-size:12px;margin-top:24px">Správu poslal systém Realitný týpek v mene realitnej kancelárie ${esc(kanc)}.</p></div>`;
}

// ---------------------------------------------------------------- pomocné k databáze
Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return odpoved(405, { chyba: "Nepovolená metóda." });
  const URL_DB = Deno.env.get("SUPABASE_URL")!;
  const db = createClient(URL_DB, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false, autoRefreshToken: false } });
  let telo: Any = {};
  try { telo = await req.json(); } catch { return odpoved(400, { chyba: "Neplatná požiadavka." }); }
  const akcia = String(telo.akcia || "");

  const stiahni = async (cesta: string) => {
    const { data, error } = await db.storage.from("podpisy").download(cesta);
    if (error || !data) throw new Error("PDF sa nepodarilo načítať: " + (error?.message || "prázdne"));
    return new Uint8Array(await data.arrayBuffer());
  };
  // maklér: prihlásenie + podpis_detail s jeho právami
  const detailMaklera = async (id: number) => {
    const token = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    if (!token) return null;
    const { data: u } = await db.auth.getUser(token);
    if (!u?.user) return null;
    const ja = createClient(URL_DB, Deno.env.get("SUPABASE_ANON_KEY")!, {
      auth: { persistSession: false, autoRefreshToken: false }, global: { headers: { Authorization: "Bearer " + token } },
    });
    const { data } = await ja.rpc("podpis_detail", { p_id: id });
    return data as Any;
  };
  const pozvi = async (d: Any, s: Any, kanc: Any, makler: Any) => {
    const odkaz = APP_URL + "podpis.html?t=" + s.token;
    const k = nazovKanc(kanc);
    const html = obal(k, `
      <p style="font-size:16px;margin:16px 0 0">Dobrý deň${s.meno ? ", " + esc(s.meno) : ""},</p>
      <p style="margin:10px 0 0">${makler?.meno ? esc(makler.meno) + " z " : ""}${esc(k)} vám posiela na podpis dokument <b>„${esc(d.nazov)}“</b>.</p>
      ${d.sprava ? `<p style="margin:12px 0 0;padding:10px 14px;background:#f7f5ef;border-radius:8px;white-space:pre-wrap">${esc(d.sprava)}</p>` : ""}
      <p style="margin:22px 0"><a href="${esc(odkaz)}" style="background:#db9522;color:#1e2a35;padding:12px 22px;border-radius:999px;text-decoration:none;font-weight:700">Prečítať a podpísať</a></p>
      <p style="margin:0;font-size:14px;color:#3a4b5a">Dokument si prečítate priamo v mobile alebo v počítači a podpíšete sa prstom (alebo myšou).
        Pred podpisom vám na tento e-mail pošleme overovací kód. Keď dokument podpíšu všetci, príde vám podpísané PDF.</p>
      ${makler?.telefon || makler?.email ? `<p style="margin:14px 0 0;font-size:14px;color:#3a4b5a">Otázky? ${esc(makler.meno || "Maklér")}: ${[makler.telefon, makler.email].filter(Boolean).map(esc).join(" · ")}</p>` : ""}
      <p style="color:#999;font-size:12px;margin-top:18px">Ak ste podpis nečakali, správu pokojne ignorujte – bez overovacieho kódu sa za vás podpísať nedá.</p>`);
    await posli(s.email, "Dokument na podpis: " + d.nazov, html, { odMeno: k, odpovedat: makler?.email });
    await db.rpc("_podpis_pozvanka", { p_strana: s.id, p_detail: "e-mailom z Týpka" });
  };
  const posliPdf = async (d: Any, pdf: Uint8Array) => {
    const k = nazovKanc(d.kanc), kod = kodPekne(d.kod), over = APP_URL + "podpis.html?over=" + d.kod;
    const komu: { email: string; meno: string }[] = (d.strany || []).map((s: Any) => ({ email: s.email, meno: s.meno }));
    if (d.makler?.email && !komu.some((x) => x.email.toLowerCase() === String(d.makler.email).toLowerCase())) komu.push({ email: d.makler.email, meno: d.makler.meno });
    const chyby: string[] = [];
    for (const x of komu) {
      const html = obal(k, `
        <p style="font-size:16px;margin:16px 0 0">Dobrý deň${x.meno ? ", " + esc(x.meno) : ""},</p>
        <p style="margin:10px 0 0">dokument <b>„${esc(d.nazov)}“</b> podpísali všetci. Podpísané PDF so záznamom o podpise je v prílohe – uložte si ho.</p>
        <p style="margin:12px 0 0;font-size:14px;color:#3a4b5a">Pravosť dokumentu overíte kódom <b>${esc(kod)}</b> na <a href="${esc(over)}" style="color:#8a5a2b">${esc(over.replace(/^https?:\/\//, ""))}</a>.</p>`);
      try { await posli(x.email, "Podpísané: " + d.nazov, html, { odMeno: k, odpovedat: d.makler?.email, prilohy: [{ nazov: nazovSuboru(d.nazov), obsah: pdf }] }); }
      catch (e) { chyby.push(x.email + ": " + String((e as Error).message || e).slice(0, 120)); }
    }
    await db.rpc("_podpis_pdf_odoslane", { p_id: d.id, p_detail: "e-mailom " + (komu.length - chyby.length) + " z " + komu.length + (chyby.length ? " (" + chyby.join("; ").slice(0, 200) + ")" : "") });
    return chyby;
  };

  // dokončenie: všetci podpísali → PDF, uloženie, e-maily
  const dokonci = async (id: number) => {
    const { data: zamok } = await db.rpc("_podpis_zamok", { p_id: id });
    if (!zamok) return { ok: false, caka: true };
    try {
      const { data: d, error } = await db.rpc("_podpis_na_dokoncenie", { p_id: id });
      if (error || !d) throw new Error(error?.message || "dokument sa nenašiel");
      if (!d.vsetci) throw new Error("ešte nepodpísali všetci");
      const povodne = await stiahni(d.subor);
      const odtPovodny = await sha256Hex(povodne);
      if (d.odtlacok && d.odtlacok !== odtPovodny) throw new Error("pôvodné PDF sa nezhoduje s odtlačkom pri odoslaní");
      const pdf = await zostavPdf(d, povodne, odtPovodny);
      const odt = await sha256Hex(pdf);
      const cesta = d.kancelaria_id + "/" + d.token + "/podpisany.pdf";
      const nahraj = async (bucket: string, c: string) => {
        const { error: e } = await db.storage.from(bucket).upload(c, new Blob([pdf], { type: "application/pdf" }), { upsert: true, contentType: "application/pdf" });
        if (e) throw new Error(bucket + ": " + e.message);
      };
      await nahraj("podpisy", cesta);
      let ponukaCesta: string | null = null, obchodCesta: string | null = null;
      if (d.nehnutelnost_id && d.ponuka_makler) {
        ponukaCesta = d.ponuka_makler + "/podpis-" + d.kod + ".pdf";
        try { await nahraj("ponuky-dokumenty", ponukaCesta); } catch { ponukaCesta = null; }
      }
      if (d.obchod_id) {
        obchodCesta = d.kancelaria_id + "/" + d.obchod_id + "/podpis-" + d.kod + ".pdf";
        try { await nahraj("obchody", obchodCesta); } catch { obchodCesta = null; }
      }
      const { error: eD } = await db.rpc("_podpis_dokoncene", { p_id: id, p: {
        subor: cesta, odtlacok: odt, odtlacok_povodny: odtPovodny, stran: null, velkost: povodne.length, ponuka_cesta: ponukaCesta, obchod_cesta: obchodCesta,
      } });
      if (eD) throw new Error(eD.message);
      const chyby = await posliPdf(d, pdf);
      return { ok: true, odtlacok: odt, chyby };
    } catch (e) {
      const msg = String((e as Error).message || e).slice(0, 400);
      await db.rpc("_podpis_chyba", { p_id: id, p_chyba: msg });
      console.error("podpis-dokoncit", id, msg);
      return { ok: false, chyba: "Podpísané PDF sa nepodarilo pripraviť – skúsime to znova o pár minút." };
    }
  };

  try {
    // ---------------------------------------------------- overovací kód
    if (akcia === "kod") {
      const t = String(telo.t || "");
      if (!/^[0-9a-f]{40,64}$/.test(t)) return odpoved(400, { chyba: "Odkaz nie je platný." });
      const n = new Uint32Array(1); crypto.getRandomValues(n);
      const kod = String(n[0] % 1000000).padStart(6, "0");
      const { data: r, error } = await db.rpc("_podpis_kod_ulozit", {
        p_token: t, p_hash: await sha256Hex(t + ":" + kod), p_ip: ipVolajuceho(req), p_zariadenie: (req.headers.get("user-agent") || "").slice(0, 300),
      });
      if (error) throw new Error(error.message);
      if (!r?.ok) return odpoved(400, { chyba: r?.chyba || "Kód sa nepodarilo pripraviť." });
      const k = nazovKanc(r.kanc);
      const html = obal(k, `
        <p style="font-size:16px;margin:16px 0 0">Dobrý deň${r.meno ? ", " + esc(r.meno) : ""},</p>
        <p style="margin:10px 0 0">váš overovací kód na podpis dokumentu „${esc(r.nazov)}“ je:</p>
        <p style="margin:16px 0;font-size:32px;letter-spacing:6px;font-weight:700">${kod.slice(0, 3)} ${kod.slice(3)}</p>
        <p style="margin:0;font-size:14px;color:#3a4b5a">Kód platí 15 minút. Nikomu ho nehovorte – ani maklérovi.
          Ak ste o kód nežiadali, e-mail pokojne ignorujte.</p>`);
      try {
        await posli(r.email, "Overovací kód: " + kod.slice(0, 3) + " " + kod.slice(3), html, { odMeno: k });
      } catch (e) {
        await db.from("podpisy_strany").update({ kod_posledny: null, kod_hash: null, kod_plati_do: null }).eq("token", t);
        console.error("podpis-kod", String((e as Error).message || e).slice(0, 200));
        return odpoved(502, { chyba: "Kód sa nepodarilo poslať. Skúste to o chvíľu znova." });
      }
      return odpoved(200, { ok: true, email: r.email_skryty });
    }

    // ---------------------------------------------------- dokončenie zo stránky podpisujúceho
    if (akcia === "dokoncit" && telo.t) {
      const t = String(telo.t || "");
      if (!/^[0-9a-f]{40,64}$/.test(t)) return odpoved(400, { chyba: "Odkaz nie je platný." });
      const { data: s } = await db.from("podpisy_strany").select("podpis_id").eq("token", t).maybeSingle();
      if (!s) return odpoved(404, { chyba: "Odkaz nie je platný." });
      return odpoved(200, await dokonci(s.podpis_id));
    }

    // ---------------------------------------------------- plánovač
    if (akcia === "cron") {
      const { data: n } = await db.from("nastavenia").select("hodnota").eq("kluc", "pripomienky_kluc_hash").maybeSingle();
      const kluc = req.headers.get("x-kluc") || "";
      if (!n?.hodnota || !kluc || (await sha256Hex(kluc)) !== String(n.hodnota).replace(/"/g, "")) return odpoved(401, { chyba: "Neoverené." });
      const { data: ids } = await db.rpc("_podpisy_na_dokoncenie");
      const vysledky = [];
      for (const id of (ids as Any[]) || []) vysledky.push({ id, ...(await dokonci(Number(id))) });
      return odpoved(200, { ok: true, vysledky });
    }

    // ---------------------------------------------------- maklér
    const id = Number(telo.id || 0);
    if (!id) return odpoved(400, { chyba: "Chýba dokument." });
    const d = await detailMaklera(id);
    if (!d) return odpoved(403, { chyba: "Dokument sa nenašiel alebo k nemu nemáš prístup." });

    if (akcia === "pripravit" || akcia === "pozvat") {
      const { data: plne } = await db.rpc("_podpis_na_dokoncenie", { p_id: id });
      if (akcia === "pripravit" && d.stav !== "priprava") {
        try {
          const pdf = await stiahni(d.subor);
          let stran: number | null = null;
          try { stran = (await PDFDocument.load(pdf, { ignoreEncryption: true, updateMetadata: false })).getPageCount(); } catch { stran = null; }
          await db.rpc("_podpis_pripraveny", { p_id: id, p_odtlacok: await sha256Hex(pdf), p_velkost: pdf.length, p_stran: stran });
        } catch (e) { console.error("podpis-pripravit", String((e as Error).message || e).slice(0, 200)); }
      }
      if (d.stav !== "caka") return odpoved(200, { ok: true, pozvane: 0 });
      const chyby: string[] = [];
      let pozvane = 0;
      const komu = (d.strany || []).filter((s: Any) => !s.podpisane &&
        (akcia === "pozvat" ? Number(s.id) === Number(telo.strana_id) : telo.pozvat && !s.pozvanka_odoslana));
      for (const s of komu) {
        try { await pozvi(d, s, plne?.kanc, plne?.makler); pozvane++; }
        catch (e) { chyby.push(s.meno + ": " + String((e as Error).message || e).slice(0, 120)); }
      }
      return odpoved(200, { ok: chyby.length === 0, pozvane, chyby });
    }
    if (akcia === "dokoncit") return odpoved(200, await dokonci(id));
    if (akcia === "poslat_pdf") {
      if (d.stav !== "podpisane" || !d.podpisany_subor) return odpoved(400, { chyba: "Dokument ešte nie je podpísaný." });
      const { data: plne } = await db.rpc("_podpis_na_dokoncenie", { p_id: id });
      const chyby = await posliPdf(plne, await stiahni(d.podpisany_subor));
      return odpoved(200, { ok: chyby.length === 0, chyby });
    }
    return odpoved(400, { chyba: "Neznáma akcia." });
  } catch (e) {
    console.error("podpis", akcia, String((e as Error).message || e).slice(0, 300));
    return odpoved(500, { chyba: "Niečo sa pokazilo. Skúste to o chvíľu znova." });
  }
});
