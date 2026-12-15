// Rozbor stránky inzerátu na text, cenu, plochu, izby a telefóny – bez siete, dá sa otestovať (rozbor_test.ts).
const ENT: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", euro: "€", ndash: "–", mdash: "—" };
export function dekoduj(s: string) {
  return s.replace(/&(#x[0-9a-f]+|#\d+|[a-z]+);/gi, (m, k: string) => {
    if (k[0] === "#") { const n = k[1] === "x" || k[1] === "X" ? parseInt(k.slice(2), 16) : parseInt(k.slice(1), 10); return Number.isFinite(n) ? String.fromCodePoint(n) : m; }
    return ENT[k.toLowerCase()] ?? m;
  });
}
export function text(html: string) {
  return dekoduj(html.replace(/<(script|style|noscript|svg|template)[\s\S]*?<\/\1>/gi, " ").replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/(p|div|li|h\d|tr)>/gi, "\n").replace(/<[^>]+>/g, " ")).replace(/[ \t ]+/g, " ").replace(/\n\s*\n+/g, "\n").trim();
}
function meta(h: string, nazov: string) {
  const re = new RegExp(`<meta[^>]+(?:property|name)=["']${nazov}["'][^>]*>`, "i"), m = h.match(re);
  const c = m && m[0].match(/content=["']([^"']*)["']/i);
  return c ? dekoduj(c[1]).trim() : "";
}
function blok(h: string, re: RegExp) { const m = h.match(re); return m ? text(m[1]) : ""; }
function cisloSk(s: string) { const n = Number(String(s).replace(/[^\d,.]/g, "").replace(/\s/g, "").replace(",", ".")); return Number.isFinite(n) && n > 0 ? n : null; }
function cena(t: string) {
  const m = t.match(/(\d{1,3}(?:[ . ]\d{3})+|\d{4,9})\s*(?:,-)?\s*(?:€|eur\b)/i);
  return m ? cisloSk(m[1].replace(/[ . ]/g, "")) : null;
}
function plocha(t: string) {
  const m = t.match(/(\d{1,4}(?:[.,]\d{1,2})?)\s*(?:m2|m²|m\^2|metrov štvorcových)/i);
  return m ? cisloSk(m[1]) : null;
}
function izby(t: string) {
  const m = t.match(/(\d)\s*[-–]?\s*izb/i) || t.match(/\b(jedno|dvoj|troj|štvor|päť)izb/i);
  if (!m) return null;
  const s: Record<string, number> = { jedno: 1, dvoj: 2, troj: 3, "štvor": 4, "päť": 5 };
  return s[m[1].toLowerCase()] ?? Number(m[1]);
}
function telefony(t: string) {
  const v = new Set<string>();
  for (const m of t.matchAll(/(?:\+|00)?421[\s/-]?9\d{2}[\s/-]?\d{3}[\s/-]?\d{3}|\b09\d{2}[\s/-]?\d{3}[\s/-]?\d{3}\b/g)) {
    v.add(m[0].replace(/\D/g, "").replace(/^(00)?421/, "0"));
  }
  return [...v].slice(0, 5);
}
function jsonLd(h: string) {
  const out: { nazov?: string; popis?: string; cena?: number | null } = {};
  for (const m of h.matchAll(/<script[^>]+application\/ld\+json[^>]*>([\s\S]*?)<\/script>/gi)) {
    try {
      const d = JSON.parse(m[1]); const zoz = Array.isArray(d) ? d : d["@graph"] || [d];
      for (const o of zoz) {
        if (!out.popis && typeof o?.description === "string" && o.description.length > 40) out.popis = text(o.description);
        if (!out.nazov && typeof o?.name === "string") out.nazov = text(o.name);
        const p = o?.offers?.price ?? o?.price; if (!out.cena && p) out.cena = cisloSk(String(p));
      }
    } catch { /* nevadí */ }
  }
  return out;
}


export function rozober(h: string) {
  const ld = jsonLd(h);
  const titul = blok(h, /<h1[^>]*class=["'][^"']*nadpisdetail[^"']*["'][^>]*>([\s\S]*?)<\/h1>/i) || meta(h, "og:title") || ld.nazov ||
    blok(h, /<h1[^>]*>([\s\S]*?)<\/h1>/i) || blok(h, /<title[^>]*>([\s\S]*?)<\/title>/i);
  // popis: Bazoš, TopReality, JSON-LD, inak meta popis a text stránky
  let popis = blok(h, /<div[^>]*class=["'][^"']*popisdetail[^"']*["'][^>]*>([\s\S]*?)<\/div>/i) ||
    blok(h, /<div[^>]*class=["'][^"']*\bdescription\b[^"']*["'][^>]*>([\s\S]*?)<\/div>/i) || ld.popis || "";
  const kratky = meta(h, "og:description") || meta(h, "description");
  if (!popis || popis.length < kratky.length) popis = kratky || popis;
  const telo3 = text(h.replace(/<(header|nav|footer)[\s\S]*?<\/\1>/gi, " "));
  const vsetko = [titul, popis, telo3].join("\n");
  const parametre = blok(h, /<div[^>]*class=["'][^"']*listadvlevo[^"']*["'][^>]*>([\s\S]*?)<\/div>\s*<\/div>/i);
  return {
    titul: titul.slice(0, 300), popis: popis.slice(0, 6000), text: telo3.slice(0, 4000),
    cena: ld.cena || cena([parametre, titul, popis].join("\n")) || cena(telo3),
    plocha: plocha([titul, popis].join("\n")), izby: izby([titul, popis].join("\n")),
    telefony: telefony([titul, popis, parametre].join("\n")),
    dlzka: vsetko.length,
  };
}
