// Podpísané PDF: pôvodný dokument + strana „Záznam o elektronickom podpise“ a pätička na každej strane.
import { PDFDocument, PDFFont, PDFPage, rgb } from "npm:pdf-lib@1.17.1";
import fontkit from "npm:@pdf-lib/fontkit@1.1.1";
import { PISMO, PISMO_TUCNE } from "./pismo.ts";

// deno-lint-ignore no-explicit-any
type Any = any;
export const APP_URL = (Deno.env.get("APP_URL") || "https://app.realitnytypek.sk/").replace(/\/?$/, "/");
export const kodPekne = (k: string) => k.slice(0, 4) + "-" + k.slice(4);
export const DRUH: Record<string, string> = { sprostredkovanie: "Dohoda o sprostredkovaní", rezervacna: "Rezervačná dohoda", ine: "Dokument" };
export const nazovKanc = (k: Any) => String(k?.nazov || k?.firma || "Realitná kancelária");
export function casSk(iso: string | null | undefined, sekundy = false) {
  if (!iso) return "—";
  return new Date(iso).toLocaleString("sk-SK", {
    timeZone: "Europe/Bratislava", day: "numeric", month: "numeric", year: "numeric", hour: "2-digit", minute: "2-digit",
    ...(sekundy ? { second: "2-digit" } : {}),
  });
}
export function zBase64(b64: string) {
  const s = atob(b64);
  const u = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) u[i] = s.charCodeAt(i);
  return u;
}

const POVOLENE = /[^ -~ -ſ–—‘-„•…€№™←-↓✓✔]/g;
const cisty = (t: unknown) => String(t ?? "").replace(/[\r\n\t]+/g, " ").replace(POVOLENE, "").trim();
function zalom(text: string, f: PDFFont, vel: number, sirka: number) {
  const riadky: string[] = [];
  for (const odsek of String(text).split("\n")) {
    let r = "";
    for (const slovo of cisty(odsek).split(/\s+/).filter(Boolean)) {
      const skus = r ? r + " " + slovo : slovo;
      if (f.widthOfTextAtSize(skus, vel) <= sirka) { r = skus; continue; }
      if (r) riadky.push(r);
      // dlhé slovo (odtlačok, zariadenie) po znakoch
      let kus = "";
      for (const z of slovo) {
        if (f.widthOfTextAtSize(kus + z, vel) > sirka) { riadky.push(kus); kus = ""; }
        kus += z;
      }
      r = kus;
    }
    riadky.push(r);
  }
  return riadky;
}
const UDALOST: Record<string, string> = {
  vytvorene: "Dokument pripravený", odoslane: "Odoslaný na podpis", pozvanka: "Odkaz poslaný", otvorene: "Odkaz otvorený",
  kod: "Overovací kód poslaný", zly_kod: "Nesprávny kód", overene: "Totožnosť overená kódom", podpisane: "Podpísané",
  zrusene: "Zrušené", dokoncene: "Dokončené", odoslane_pdf: "Podpísané PDF odoslané",
};
function zariadenieKratko(ua: string | null) {
  if (!ua) return "neznáme";
  const os = /iPhone|iPad/.test(ua) ? "iPhone/iPad" : /Android/.test(ua) ? "Android" : /Windows/.test(ua) ? "Windows" : /Mac OS X|Macintosh/.test(ua) ? "Mac" : /Linux/.test(ua) ? "Linux" : "";
  const pr = /Edg\//.test(ua) ? "Edge" : /SamsungBrowser/.test(ua) ? "Samsung Internet" : /CriOS|Chrome\//.test(ua) ? "Chrome" : /FxiOS|Firefox\//.test(ua) ? "Firefox" : /Safari\//.test(ua) ? "Safari" : "";
  return [os, pr].filter(Boolean).join(", ") || "iné";
}

export async function zostavPdf(d: Any, povodne: Uint8Array, odtPovodny: string) {
  const doc = await PDFDocument.load(povodne, { ignoreEncryption: true, updateMetadata: false });
  doc.registerFontkit(fontkit);
  const f = await doc.embedFont(zBase64(PISMO), { subset: true });
  const fb = await doc.embedFont(zBase64(PISMO_TUCNE), { subset: true });
  const povodnych = doc.getPageCount();
  const W = 595.28, H = 841.89, M = 50, S = W - 2 * M;
  const INK = rgb(0.118, 0.165, 0.208), SIVA = rgb(0.36, 0.42, 0.48), ZLATA = rgb(0.859, 0.584, 0.133), CIARA = rgb(0.86, 0.84, 0.8);
  let p: PDFPage = doc.addPage([W, H]);
  let y = H - M;
  const nove = () => { p = doc.addPage([W, H]); y = H - M; };
  const miesto = (h: number) => { if (y - h < M + 20) nove(); };
  const text = (t: string, o: { vel?: number; tucne?: boolean; farba?: Any; x?: number; sirka?: number; medzera?: number } = {}) => {
    const vel = o.vel ?? 9.5, font = o.tucne ? fb : f, x = o.x ?? M;
    for (const r of zalom(t, font, vel, o.sirka ?? S - (x - M))) {
      miesto(vel + 3);
      p.drawText(r, { x, y: y - vel, size: vel, font, color: o.farba ?? INK });
      y -= vel + (o.medzera ?? 3.5);
    }
  };
  const riadok = (popis: string, hodnota: string) => {
    const vel = 9.5, sirkaP = 150;
    const rr = zalom(hodnota, f, vel, S - sirkaP);
    miesto(rr.length * (vel + 3.5) + 2);
    p.drawText(cisty(popis), { x: M, y: y - vel, size: vel, font: f, color: SIVA });
    for (const r of rr) { p.drawText(r, { x: M + sirkaP, y: y - vel, size: vel, font: fb, color: INK }); y -= vel + 3.5; }
    y -= 2;
  };
  const kanc = nazovKanc(d.kanc), kod = kodPekne(d.kod);

  // hlavička
  p.drawRectangle({ x: M, y: y - 3, width: S, height: 3, color: ZLATA });
  y -= 18;
  text("Záznam o elektronickom podpise", { vel: 18, tucne: true, medzera: 6 });
  text(kanc + " · vyhotovené v aplikácii Realitný týpek", { vel: 9.5, farba: SIVA, medzera: 10 });
  riadok("Dokument", d.nazov);
  riadok("Druh", DRUH[d.druh] || "Dokument");
  riadok("Strán dokumentu", String(povodnych));
  riadok("Odoslaný na podpis", casSk(d.odoslane, true));
  const posledny = (d.strany || []).map((s: Any) => s.podpisane).filter(Boolean).sort().pop();
  riadok("Podpísali všetci", casSk(posledny, true));
  riadok("Odtlačok (SHA-256)", odtPovodny.replace(/(.{8})/g, "$1 ").trim());
  riadok("Kód pravosti", kod);
  riadok("Overenie pravosti", APP_URL.replace(/^https?:\/\//, "") + "podpis.html?over=" + d.kod);
  if (d.makler?.meno) riadok("Maklér", [d.makler.meno, d.makler.telefon, d.makler.email].filter(Boolean).join(" · "));
  y -= 6;

  // podpisujúci
  text("Podpisujúci", { vel: 12, tucne: true, medzera: 8 });
  for (const s of d.strany || []) {
    miesto(150);
    p.drawLine({ start: { x: M, y }, end: { x: M + S, y }, thickness: 0.6, color: CIARA });
    y -= 10;
    const hore = y;
    text(s.meno, { vel: 11.5, tucne: true, sirka: S - 220, medzera: 5 });
    const pod = (t: string) => text(t, { vel: 9, sirka: S - 220, farba: INK, medzera: 3 });
    pod("E-mail: " + s.email + (s.telefon ? " · tel. " + s.telefon : ""));
    pod("Totožnosť overená jednorazovým kódom zaslaným na tento e-mail: " + casSk(s.overene || s.podpisane, true));
    pod("Podpísané: " + casSk(s.podpisane, true));
    pod("IP adresa: " + (s.ip || "neznáma") + " · zariadenie: " + zariadenieKratko(s.zariadenie));
    pod("Potvrdil(a), že si dokument prečítal(a) a súhlasí s jeho obsahom.");
    const dole = y;
    // podpis vpravo
    if (s.podpis && String(s.podpis).startsWith("data:image/png;base64,")) {
      try {
        const img = await doc.embedPng(zBase64(String(s.podpis).split(",")[1]));
        const k = Math.min(190 / img.width, 62 / img.height, 1.5);
        const w = img.width * k, h = img.height * k, xx = M + S - 200 + (200 - w) / 2;
        p.drawImage(img, { x: xx, y: hore - 8 - h, width: w, height: h });
        p.drawLine({ start: { x: M + S - 200, y: hore - 74 }, end: { x: M + S, y: hore - 74 }, thickness: 0.5, color: SIVA });
        p.drawText("podpis", { x: M + S - 200, y: hore - 84, size: 7.5, font: f, color: SIVA });
      } catch { /* poškodený obrázok podpisu – záznam ostáva */ }
    }
    y = Math.min(dole, hore - 90) - 6;
  }

  // priebeh
  y -= 6;
  miesto(60);
  text("Priebeh podpisovania", { vel: 12, tucne: true, medzera: 6 });
  const mena = new Map((d.strany || []).map((s: Any) => [s.id, s.meno]));
  for (const z of d.zaznam || []) {
    const kto = z.strana_id ? String(mena.get(z.strana_id) || "") : "";
    text(casSk(z.cas, true) + "  ·  " + (UDALOST[z.udalost] || z.udalost) + (kto ? " – " + kto : "") + (z.ip ? "  ·  IP " + z.ip : "") +
      (z.detail && !["vytvorene", "dokoncene"].includes(z.udalost) ? "  ·  " + z.detail : ""), { vel: 8.2, farba: SIVA, medzera: 2.6 });
  }
  y -= 8;
  text("Ide o jednoduchý elektronický podpis podľa nariadenia (EÚ) č. 910/2014 (eIDAS). Tento záznam je neoddeliteľnou súčasťou " +
    "dokumentu. Pôvodný dokument sa po odoslaní na podpis nedal zmeniť – zhodu potvrdzuje odtlačok (SHA-256) pôvodného PDF uvedený vyššie. " +
    "Pravosť podpísaného PDF overíte kódom " + kod + " na adrese uvedenej vyššie.", { vel: 8, farba: SIVA, medzera: 2.6 });

  // pätička na každej strane
  const spolu = doc.getPageCount();
  doc.getPages().forEach((str, i) => {
    const mb = str.getMediaBox();
    str.drawText(cisty("Podpísané elektronicky · " + kanc + " · kód " + kod + " · strana " + (i + 1) + "/" + spolu),
      { x: mb.x + 22, y: mb.y + 9, size: 6.5, font: f, color: rgb(0.5, 0.5, 0.5) });
  });
  doc.setTitle(cisty(d.nazov) + " (podpísané)");
  doc.setProducer("Realitný týpek");
  doc.setCreator("Realitný týpek – podpis na diaľku");
  return await doc.save();
}

