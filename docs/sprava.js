/* Realitný týpek – správa zákazníkov (vidí iba hlavný správca) */
(function () {
  "use strict";

  var CFG = window.SKENER_CONFIG;
  var sb = window.supabase.createClient(CFG.supabaseUrl, CFG.supabaseKey, { auth: { persistSession: true, autoRefreshToken: true } });

  var MODULY = [
    ["skener", "Realitný skener"], ["web", "Osobný web"], ["kancelaria", "Kancelária komplet"], ["ponuky", "Správa ponúk"],
    ["klienti_aml", "Klienti a AML"], ["dokumenty", "Dokumenty"], ["emailing", "Emailing"], ["ai", "AI"], ["pracovny_email", "Pracovný e-mail"],
    ["kontakty", "Kontakty z odhadov"],
  ];
  // účet len na kontakty z odhadov (migrácia 120): žiadny platený modul, platí sa za prevzaté kontakty z kreditu
  var PLATENE = ["skener", "web", "kancelaria", "ponuky", "klienti_aml", "dokumenty", "emailing", "ai", "pracovny_email"];
  function lenKontakty(z) { var m = z.moduly || []; return m.indexOf("kontakty") >= 0 && !m.some(function (x) { return PLATENE.indexOf(x) >= 0; }); }
  var MOD_N = {}; MODULY.forEach(function (m) { MOD_N[m[0]] = m[1]; });
  var STAVY = [["zaujemca", "Záujemca"], ["skusobna", "Skúšobná doba"], ["aktivny", "Platiaci"], ["pozastaveny", "Pozastavený"], ["zruseny", "Zrušený"], ["vlastna", "Vlastná kancelária Týpka (neplatí)"]];
  var TYP = { kancelaria: "Realitná kancelária", makler: "Samostatný maklér" };

  var S = { zak: [], platby: [], filter: { q: "", typ: "", produkt: "", stav: "pozornost_vsetci" } };
  // prepínače v zozname zákazníkov (typ zákazníka a objednaný produkt) – pamätajú si poslednú voľbu
  var F_TYP = [["", "Všetci"], ["kancelaria", "Realitné kancelárie"], ["makler", "Samostatní makléri"]];
  var F_PRODUKT = [["", "Všetko"], ["skener", "Skener"], ["web", "Web makléra"], ["oboje", "Skener aj web"], ["kontakty", "Len kontakty"]];
  try {
    var ulozeny = JSON.parse(localStorage.getItem("sprava-filter") || "{}");
    if (F_TYP.some(function (o) { return o[0] === ulozeny.typ; })) S.filter.typ = ulozeny.typ;
    if (F_PRODUKT.some(function (o) { return o[0] === ulozeny.produkt; })) S.filter.produkt = ulozeny.produkt;
  } catch (e) { /* bez pamäte */ }
  var $ = function (s, r) { return (r || document).querySelector(s); };

  function esc(s) { return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) { return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]; }); }
  function toast(t, chyba) {
    var e = $("#toast"); e.textContent = t; e.className = chyba ? "err" : ""; e.hidden = false;
    clearTimeout(toast.t); toast.t = setTimeout(function () { e.hidden = true; }, chyba ? 6000 : 3000);
  }
  function chybaText(e) { return (e && (e.message || e.error_description)) || String(e); }

  // ---------------------------------------------------------------- dátumy a peniaze
  function dnes() { var d = new Date(); return iso(d); }
  function iso(d) { return d.getFullYear() + "-" + String(d.getMonth() + 1).padStart(2, "0") + "-" + String(d.getDate()).padStart(2, "0"); }
  function zIso(s) { var p = String(s).split("-"); return new Date(+p[0], +p[1] - 1, +p[2]); }
  function plusDni(s, n) { var d = zIso(s || dnes()); d.setDate(d.getDate() + n); return iso(d); }
  function plusMes(s, n) { var d = zIso(s || dnes()); var den = d.getDate(); d.setDate(1); d.setMonth(d.getMonth() + n); var max = new Date(d.getFullYear(), d.getMonth() + 1, 0).getDate(); d.setDate(Math.min(den, max)); return iso(d); }
  function rozdielDni(s) { return Math.round((zIso(s) - zIso(dnes())) / 86400000); }
  function dat(s) { if (!s) return "–"; var p = String(s).slice(0, 10).split("-"); return +p[2] + ". " + +p[1] + ". " + p[0]; }
  function eur(n) { if (n == null || n === "") return "–"; return Number(n).toLocaleString("sk-SK", { minimumFractionDigits: Number(n) % 1 ? 2 : 0, maximumFractionDigits: 2 }) + " €"; }
  function dni(n) { n = Math.abs(n); return n === 1 ? "1 deň" : n < 5 ? n + " dni" : n + " dní"; }

  // cenník (s DPH, od 1. 11. 2026): skener 21 € + 2 € za každý ďalší okres, osobný web 57 €
  // (od 3. 11. 2026 pre kancelárie podľa počtu webov: 2–4 po 45 €, 5–9 po 35 €, od 10 po 29 € za web);
  // s osobným webom je skener za polovicu (balík Jednotlivec = web + skener + pracovný e-mail, správa ponúk a AI v cene)
  function cenaSkenera(pocetOkresov, sWebom) { return (21 + 2 * (Math.max(1, pocetOkresov) - 1)) * (sWebom ? 0.5 : 1); }
  function cenaZaWeb(pocet) { return pocet >= 10 ? 29 : pocet >= 5 ? 35 : pocet >= 2 ? 45 : 57; }
  function cenaWebov(pocet) { pocet = Math.max(1, pocet || 1); return pocet * cenaZaWeb(pocet); }
  function cenaPodlaCennika(moduly, pocetOkresov, pocetWebov) {
    var c = 0, nezname = [], web = moduly.indexOf("web") >= 0, sk = moduly.indexOf("skener") >= 0;
    moduly.forEach(function (m) {
      if (m === "skener") c += cenaSkenera(pocetOkresov, web);
      else if (m === "web") c += cenaWebov(pocetWebov);
      else if (web && (m === "ponuky" || m === "ai" || (m === "pracovny_email" && sk))) { /* v cene webu / balíka */ }
      else if (m === "kontakty") { /* zadarmo – platí sa za prevzaté kontakty */ }
      else nezname.push(MOD_N[m] || m);
    });
    return { cena: c, nezname: nezname };
  }

  // ---------------------------------------------------------------- stav zákazníka
  function stav(z) {
    if (z.stav === "vlastna") return { t: z.typ === "makler" ? "Z vlastnej kancelárie · neplatí" : "Vlastná kancelária Týpka", c: "dobry", poradie: 8 };
    if (z.stav === "zruseny") return { t: "Zrušený", c: "sivy", poradie: 9 };
    if (z.stav === "pozastaveny") return { t: "Pozastavený", c: "zly", poradie: 3, pozor: true };
    if (z.stav === "zaujemca") return { t: "Záujemca", c: "info", poradie: 5 };
    if (z.stav === "aktivny" && lenKontakty(z)) return { t: "Len kontakty z odhadov", c: "dobry", poradie: 7 };
    if (z.stav === "skusobna") {
      if (!z.skusobna_do) return { t: "Skúšobná doba", c: "info", poradie: 4 };
      var d = rozdielDni(z.skusobna_do);
      if (d < 0) return { t: "Skúšobná skončila pred " + dni(d), c: "zly", poradie: 1, pozor: true };
      if (d <= 7) return { t: d === 0 ? "Skúšobná končí dnes" : "Skúšobná končí o " + dni(d), c: "pozor", poradie: 2, pozor: true };
      return { t: "Skúšobná doba – ešte " + dni(d), c: "info", poradie: 4 };
    }
    if (!z.zaplatene_do) return { t: "Platiaci – bez zapísanej platby", c: "pozor", poradie: 2, pozor: true };
    var p = rozdielDni(z.zaplatene_do);
    if (p < 0) return { t: "Po splatnosti " + dni(p), c: "zly", poradie: 0, pozor: true };
    if (p <= 7) return { t: p === 0 ? "Platba končí dnes" : "Platba končí o " + dni(p), c: "pozor", poradie: 2, pozor: true };
    return { t: "Platí", c: "dobry", poradie: 6 };
  }
  function uhradene(id) { return S.platby.filter(function (p) { return p.zakaznik_id === id; }).reduce(function (s, p) { return s + Number(p.suma); }, 0); }
  function objednane(z) {
    var m = (z.moduly || []).map(function (k) {
      if (k === "skener" && (z.okresy || []).length) return "Skener (" + z.okresy.length + " " + (z.okresy.length === 1 ? "okres" : z.okresy.length < 5 ? "okresy" : "okresov") + ")";
      if (k === "web" && z.typ === "kancelaria" && z.pocet_webov > 1) return "Osobné weby (" + z.pocet_webov + ")";
      return MOD_N[k] || k;
    });
    return m.length ? m.join(", ") : "nič zatiaľ";
  }

  // ---------------------------------------------------------------- načítanie
  async function nacitaj() {
    var r = await Promise.all([
      sb.from("zakaznici").select("*").order("nazov"),
      sb.from("zakaznici_platby").select("*").order("datum", { ascending: false }),
    ]);
    if (r[0].error) throw r[0].error;
    if (r[1].error) throw r[1].error;
    S.zak = r[0].data; S.platby = r[1].data;
  }

  async function start() {
    var s = await sb.auth.getSession();
    if (!s.data.session) return hlaska("Najprv sa prihlás", "Správa zákazníkov používa rovnaké prihlásenie ako aplikácia.", '<a class="btn primary" href="./">Prihlásiť sa</a>');
    var h = await sb.rpc("je_hlavny_spravca");
    if (h.error) return hlaska("Správa zákazníkov sa ešte pripravuje", "Databáza ešte nie je aktualizovaná. Skús to o pár minút.", '<a class="btn" href="./">Späť do aplikácie</a>');
    if (h.data !== true) return hlaska("Sem nemáš prístup", "Správu zákazníkov vidí iba hlavný správca Realitného týpka.", '<a class="btn" href="./">Späť do aplikácie</a>');
    try { await nacitaj(); } catch (e) { return hlaska("Nepodarilo sa načítať zákazníkov", chybaText(e), '<button class="btn" onclick="location.reload()">Skúsiť znova</button>'); }
    window.addEventListener("hashchange", trasa);
    trasa();
  }
  function hlaska(nadpis, text, tlacidlo) {
    $("#sp").innerHTML = '<div class="sp-hlaska"><img src="typek-postava.png" alt="" width="96" height="108"><h2>' + esc(nadpis) + "</h2><p>" + esc(text) + "</p>" + (tlacidlo || "") + "</div>";
  }
  function trasa() {
    var h = location.hash;
    pvPocetKontroly();
    if (h === "#preverenia") return pvPrehlad();
    if (h === "#kontrola") return pvKontrola();
    if (h === "#prev-nova") return pvDetail(null, "kancelaria");
    if (h === "#prev-novy") return pvDetail(null, "makler");
    var mpn = h.match(/^#prev-novy\/(\d+)$/);
    if (mpn) return pvDetail(null, "makler", Number(mpn[1]));
    var mpv = h.match(/^#prev\/(\d+)$/);
    if (mpv) return pvDetail(Number(mpv[1]));
    if (h === "#clanky") return clankyPrehlad();
    if (h === "#kontakty") return kontaktyPrehlad();
    if (h === "#chyby") return chybyPrehlad();
    if (h === "#kroky") return krokyPrehlad();
    if (h === "#clanok-novy") return clanokEditor(null);
    var mc = h.match(/^#clanok\/(\d+)$/);
    if (mc) return clanokEditor(Number(mc[1]));
    var m = h.match(/^#z\/(\d+)$/);
    if (m) { var z = S.zak.find(function (x) { return x.id === Number(m[1]); }); if (z) return detail(z); }
    if (h === "#novy") return detail(null);
    if (h === "#novy-kontakty") return detail(null, "kontakty");
    prehlad();
  }

  // ---------------------------------------------------------------- prehľad
  function prehlad() {
    var aktivni = S.zak.filter(function (z) { return z.stav !== "zruseny" && z.stav !== "vlastna"; });
    var skusobna = S.zak.filter(function (z) { return z.stav === "skusobna"; });
    var platiaci = S.zak.filter(function (z) { return z.stav === "aktivny"; });
    var pozor = S.zak.filter(function (z) { return stav(z).pozor; });
    var mesacne = platiaci.reduce(function (s, z) { return s + Number(z.mesacna_cena || 0); }, 0);
    var spolu = S.platby.reduce(function (s, p) { return s + Number(p.suma); }, 0);
    var tento = dnes().slice(0, 7);
    var mesiac = S.platby.filter(function (p) { return String(p.datum).slice(0, 7) === tento; }).reduce(function (s, p) { return s + Number(p.suma); }, 0);

    $("#sp").innerHTML = zalozky("zak") +
      '<div class="sp-uvod"><div><h1>Zákazníci</h1><p>Kancelárie a samostatní makléri, ktorí používajú Realitný týpek.</p></div>' +
        '<span class="sp-novy-tl"><a class="btn" href="#novy-kontakty">+ Kancelária len na kontakty</a><a class="btn primary sp-novy" href="#novy">+ Nový zákazník</a></span></div>' +
      '<div class="sp-dlazdice">' +
        dlazdica("Zákazníci", aktivni.length, "bez zrušených a vlastnej kancelárie") +
        dlazdica("Na skúšku", skusobna.length, skusobna.filter(function (z) { return z.skusobna_do && rozdielDni(z.skusobna_do) <= 7; }).length + " končí do 7 dní") +
        dlazdica("Platiaci", platiaci.length, eur(mesacne) + " mesačne") +
        dlazdica("Treba riešiť", pozor.length, "po splatnosti, koniec skúšky", pozor.length ? "pozor" : "") +
        dlazdica("Uhradené tento mesiac", eur(mesiac), "spolu od začiatku " + eur(spolu)) +
      "</div>" +
      '<div class="sp-filtre">' +
        '<input type="search" id="f-q" placeholder="Hľadať názov, IČO, kontakt, okres…" value="' + esc(S.filter.q) + '">' +
        '<select id="f-stav"><option value="pozornost_vsetci">Všetci okrem zrušených</option><option value="pozor">Treba riešiť</option>' +
          '<option value="nekontaktovani">Na skúšku – nekontaktovaní</option>' +
          STAVY.map(function (s) { return '<option value="' + s[0] + '">' + s[1] + "</option>"; }).join("") + '<option value="">Úplne všetci</option></select>' +
      "</div>" +
      '<div class="sp-prepinace" id="sp-prepinace"></div>' +
      '<div id="sp-zoznam"></div>';
    $("#f-stav").value = S.filter.stav;
    $("#f-q").addEventListener("input", function (e) { S.filter.q = e.target.value; zoznam(); });
    $("#f-stav").addEventListener("change", function (e) { S.filter.stav = e.target.value; zoznam(); });
    $("#sp-prepinace").addEventListener("click", function (e) {
      var b = e.target.closest("button[data-f]");
      if (!b) return;
      S.filter[b.dataset.f] = b.dataset.v;
      try { localStorage.setItem("sprava-filter", JSON.stringify({ typ: S.filter.typ, produkt: S.filter.produkt })); } catch (er) { /* bez pamäte */ }
      zoznam();
    });
    zoznam();
  }
  function maProdukt(z, p) {
    var m = z.moduly || [], sk = m.indexOf("skener") >= 0, web = m.indexOf("web") >= 0;
    return p === "skener" ? sk : p === "web" ? web : p === "oboje" ? sk && web : p === "kontakty" ? lenKontakty(z) : true;
  }
  // zákazník prejde filtrom; „okrem“ = prepínač, pre ktorý práve rátame počty
  function prejdeFiltrom(z, okrem) {
    var f = S.filter, q = f.q.trim().toLowerCase();
    if (okrem !== "typ" && f.typ && z.typ !== f.typ) return false;
    if (okrem !== "produkt" && !maProdukt(z, f.produkt)) return false;
    if (f.stav === "pozornost_vsetci" && z.stav === "zruseny") return false;
    if (f.stav === "pozor" && !stav(z).pozor) return false;
    if (f.stav === "nekontaktovani" && (z.stav !== "skusobna" || z.kontaktovany)) return false;
    if (f.stav && f.stav !== "pozor" && f.stav !== "pozornost_vsetci" && f.stav !== "nekontaktovani" && z.stav !== f.stav) return false;
    if (q && [z.nazov, z.ico, z.kontakt_meno, z.email, z.telefon, (z.okresy || []).join(" ")].join(" ").toLowerCase().indexOf(q) < 0) return false;
    return true;
  }
  function prepinac(kluc, nazov, moznosti) {
    return '<div class="sp-filt" role="group" aria-label="' + esc(nazov) + '"><span class="sp-filt-n">' + esc(nazov) + "</span>" +
      moznosti.map(function (o) {
        var pocet = S.zak.filter(function (z) { return prejdeFiltrom(z, kluc) && (kluc === "typ" ? !o[0] || z.typ === o[0] : maProdukt(z, o[0])); }).length;
        var akt = S.filter[kluc] === o[0];
        return '<button type="button" data-f="' + kluc + '" data-v="' + o[0] + '" aria-pressed="' + akt + '"' + (akt ? ' class="akt"' : "") + ">" +
          esc(o[1]) + " <small>" + pocet + "</small></button>";
      }).join("") + "</div>";
  }
  function dlazdica(n, v, pod, trieda) {
    return '<div class="sp-dl ' + (trieda || "") + '"><span>' + esc(n) + "</span><b>" + esc(v) + "</b><small>" + esc(pod) + "</small></div>";
  }
  function zoznam() {
    if ($("#sp-prepinace")) $("#sp-prepinace").innerHTML = S.zak.length ? prepinac("typ", "Zobraziť", F_TYP) + prepinac("produkt", "Produkt", F_PRODUKT) : "";
    var rows = S.zak.filter(function (z) { return prejdeFiltrom(z); }).sort(function (a, b) { return stav(a).poradie - stav(b).poradie || a.nazov.localeCompare(b.nazov, "sk"); });

    if (!S.zak.length) {
      $("#sp-zoznam").innerHTML = '<div class="sp-prazdne"><img src="typek-postava.png" alt="" width="110" height="124"><h3>Zatiaľ žiadni zákazníci</h3>' +
        "<p>Keď sa ozve záujemca, zapíš ho sem. Uvidíš, čo si objednal, kedy mu končí skúšobná doba a koľko už zaplatil.</p>" +
        '<a class="btn primary" href="#novy">+ Pridať prvého zákazníka</a></div>';
      return;
    }
    if (!rows.length) { $("#sp-zoznam").innerHTML = '<p class="sp-nic">Tomuto filtru nezodpovedá žiadny zákazník.</p>'; return; }

    $("#sp-zoznam").innerHTML = '<div class="sp-tab" role="table">' +
      '<div class="sp-riadok sp-th" role="row"><span>Zákazník</span><span>Objednané</span><span>Stav</span><span>Skúšobná do</span><span>Zaplatené do</span><span class="r">Mesačne</span><span class="r">Uhradené</span></div>' +
      rows.map(function (z) {
        var st = stav(z);
        return '<a class="sp-riadok" role="row" href="#z/' + z.id + '">' +
          '<span class="sp-meno"><b>' + esc(z.nazov) + '</b><small>' + TYP[z.typ] + (z.typ === "kancelaria" ? " · " + z.pocet_maklerov + " " + (z.pocet_maklerov === 1 ? "maklér" : z.pocet_maklerov < 5 ? "makléri" : "maklérov") : "") +
            (z.kontakt_meno ? " · " + esc(z.kontakt_meno) : "") + "</small></span>" +
          '<span data-n="Objednané">' + esc(objednane(z)) + "</span>" +
          '<span data-n="Stav"><i class="sp-stav ' + st.c + '">' + esc(st.t) + "</i>" +
            (z.kontaktovany ? '<small class="sp-zn">✓ kontaktovaný ' + dat(z.kontaktovany) + "</small>" :
              z.registrovany && z.stav === "skusobna" ? '<small class="sp-zn sp-zn-nie">zaregistrovaný ' + dat(z.registrovany) + " · nekontaktovaný</small>" : "") + "</span>" +
          '<span data-n="Skúšobná do">' + dat(z.skusobna_do) + "</span>" +
          '<span data-n="Zaplatené do">' + dat(z.zaplatene_do) + "</span>" +
          '<span data-n="Mesačne" class="r">' + eur(z.mesacna_cena) + (z.mesacna_cena != null && z.cena_zamrazena_do && rozdielDni(z.cena_zamrazena_do) >= 0 ? ' <i class="sp-zamraz" title="Cena zamrazená do ' + dat(z.cena_zamrazena_do) + '">❄</i>' : "") + "</span>" +
          '<span data-n="Uhradené" class="r">' + eur(uhradene(z.id)) + "</span></a>";
      }).join("") + "</div>";
  }

  // ---------------------------------------------------------------- detail / nový zákazník
  // všetkých 79 okresov SR podľa krajov (názvy presne ako v tabuľke lokality aj v objednávke na webe)
  var KRAJE = [
    ["Bratislavský kraj", ["Bratislava I", "Bratislava II", "Bratislava III", "Bratislava IV", "Bratislava V", "Malacky", "Pezinok", "Senec"]],
    ["Trnavský kraj", ["Dunajská Streda", "Galanta", "Hlohovec", "Piešťany", "Senica", "Skalica", "Trnava"]],
    ["Trenčiansky kraj", ["Bánovce nad Bebravou", "Ilava", "Myjava", "Nové Mesto nad Váhom", "Partizánske", "Považská Bystrica", "Prievidza", "Púchov", "Trenčín"]],
    ["Nitriansky kraj", ["Komárno", "Levice", "Nitra", "Nové Zámky", "Šaľa", "Topoľčany", "Zlaté Moravce"]],
    ["Žilinský kraj", ["Bytča", "Čadca", "Dolný Kubín", "Kysucké Nové Mesto", "Liptovský Mikuláš", "Martin", "Námestovo", "Ružomberok", "Turčianske Teplice", "Tvrdošín", "Žilina"]],
    ["Banskobystrický kraj", ["Banská Bystrica", "Banská Štiavnica", "Brezno", "Detva", "Krupina", "Lučenec", "Poltár", "Revúca", "Rimavská Sobota", "Veľký Krtíš", "Zvolen", "Žarnovica", "Žiar nad Hronom"]],
    ["Prešovský kraj", ["Bardejov", "Humenné", "Kežmarok", "Levoča", "Medzilaborce", "Poprad", "Prešov", "Sabinov", "Snina", "Stará Ľubovňa", "Stropkov", "Svidník", "Vranov nad Topľou"]],
    ["Košický kraj", ["Gelnica", "Košice I", "Košice II", "Košice III", "Košice IV", "Košice-okolie", "Michalovce", "Rožňava", "Sobrance", "Spišská Nová Ves", "Trebišov"]]
  ];
  function pole(id, n, val, typ, extra) {
    return '<label class="field"><span>' + n + '</span><input type="' + (typ || "text") + '" id="' + id + '" value="' + esc(val == null ? "" : val) + '"' + (extra || "") + "></label>";
  }
  function detail(z, predvolba) {
    var novy = !z;
    if (novy) {
      var d = dnes();
      z = predvolba === "kontakty"
        ? { typ: "kancelaria", nazov: "", stav: "aktivny", moduly: ["kontakty"], okresy: [], pocet_maklerov: 1, platba_obdobie: "mesacne", mesacna_cena: 0, zdroj: "kontakty z odhadov" }
        : { typ: "kancelaria", nazov: "", stav: "skusobna", moduly: ["skener"], okresy: [], pocet_maklerov: 1, skusobna_od: d, skusobna_do: plusDni(d, 14),
            platba_obdobie: "mesacne", cena_zamrazena_do: plusMes(d, 36) };
    }
    var platby = novy ? [] : S.platby.filter(function (p) { return p.zakaznik_id === z.id; });
    var st = novy ? null : stav(z);

    $("#sp").innerHTML =
      '<a class="sp-spat" href="#">← Všetci zákazníci</a>' +
      '<div class="sp-uvod"><div><h1>' + (novy ? "Nový zákazník" : esc(z.nazov)) + "</h1>" +
        (novy ? (predvolba === "kontakty" ? "<p>Kancelária alebo maklér, ktorý chce len kontakty z odhadov hodnoty: bez skenera a webu, bez mesačného poplatku, platí z kreditu za prevzaté kontakty. " +
          "Vyplň názov, e-mail a okresy, z ktorých má kontakty dostávať, ulož a pošli mu odkaz na registráciu.</p>" : "<p>Vyplň, čo vieš. Zvyšok doplníš neskôr.</p>") : '<p><i class="sp-stav ' + st.c + '">' + esc(st.t) + "</i> · " + TYP[z.typ] + " · zapísaný " + dat(z.vytvorene) + "</p>") + "</div>" +
        (novy ? "" : '<div class="sp-sumar"><span>Uhradené spolu</span><b>' + eur(uhradene(z.id)) + "</b></div>") + "</div>" +
      (novy ? "" : rychleAkcie(z)) +
      '<form id="sp-form" class="sp-form" novalidate>' +
        '<section class="sp-box"><h3>Kto to je</h3>' +
          '<div class="sp-seg" role="radiogroup" aria-label="Typ zákazníka">' +
            ["kancelaria", "makler"].map(function (t) { return '<label><input type="radio" name="typ" value="' + t + '"' + (z.typ === t ? " checked" : "") + "><span>" + TYP[t] + "</span></label>"; }).join("") + "</div>" +
          '<div class="form-grid">' +
            pole("z-nazov", "Názov / meno *", z.nazov, "text", " required") + pole("z-ico", "IČO", z.ico) + pole("z-dic", "DIČ", z.dic) + pole("z-icdph", "IČ DPH", z.ic_dph) +
          "</div>" + '<div class="form-grid">' + pole("z-adresa", "Adresa / sídlo", z.adresa) + "</div></section>" +

        '<section class="sp-box"><h3>Kontakt</h3><div class="form-grid">' +
          pole("z-kontakt", "Kontaktná osoba", z.kontakt_meno) + pole("z-tel", "Telefón", z.telefon, "tel") + pole("z-email", "E-mail", z.email, "email") + pole("z-web", "Web", z.web, "url") +
        "</div></section>" +

        '<section class="sp-box"><h3>Čo má objednané</h3>' +
          '<div class="sp-moduly">' + MODULY.map(function (m) {
            return '<label class="chk"><input type="checkbox" name="mod" value="' + m[0] + '"' + ((z.moduly || []).indexOf(m[0]) >= 0 ? " checked" : "") + ">" + m[1] + "</label>";
          }).join("") + '</div><p class="sp-pozn">Kataster a mapa, Kalendár a Chat sú zadarmo pre každého.</p>' +
          '<div class="sp-okresy"><span class="sp-okresy-l">' + (lenKontakty(z) ? "Okresy, z ktorých dostáva kontakty z odhadov" : "Okresy (skener a kontakty z odhadov)") + '</span><div id="z-okresy" class="sp-okr-zoz"></div>' +
            '<button type="button" class="btn ghost sp-okr-plus" id="z-okr-plus"><b aria-hidden="true">+</b> Pridať ďalší okres</button>' +
            '<p class="sp-pozn">' + (lenKontakty(z) ? "Kontakty na predaj uvidí len z týchto okresov (a len z tých, ktoré máš zapnuté v Kontaktoch na predaj)." :
              z.stav === "vlastna" ? "Okresy určujú, ktoré inzeráty kancelária vidí v skeneri." : "Prvý je hlavný okres, každý ďalší je +2 € mesačne. Z rovnakých okresov kancelária vidí aj kontakty z odhadov.") + "</p></div>" +
          '<div class="form-grid">' +
            pole("z-pocet", "Počet maklérov", z.pocet_maklerov, "number", ' min="0" step="1"') +
            '<label class="field" id="z-weby-pole"><span>Počet osobných webov maklérov</span><input type="number" id="z-weby" min="1" step="1" value="' + esc(z.pocet_webov || 1) + '"></label>' +
            '<label class="field"><span>Platí</span><select id="z-obdobie"><option value="mesacne">mesačne</option><option value="rocne">ročne (11 mesiacov)</option></select></label>' +
          "</div>" +
          '<div class="form-grid sp-cena">' +
            '<label class="field"><span>Mesačná cena s DPH (€)</span><span class="sp-s-tl"><input type="number" id="z-cena" min="0" step="0.01" value="' + esc(z.mesacna_cena == null ? "" : z.mesacna_cena) + '"><button type="button" class="btn" id="z-cennik">Podľa cenníka</button></span></label>' +
            pole("z-zamraz", "Cena zamrazená do", z.cena_zamrazena_do, "date") +
          '</div><p class="sp-pozn" id="z-cennik-info"></p></section>' +

        '<section class="sp-box"><h3>Stav a termíny</h3><div class="form-grid">' +
          '<label class="field"><span>Stav</span><select id="z-stav">' + STAVY.map(function (s) { return '<option value="' + s[0] + '">' + s[1] + "</option>"; }).join("") + "</select></label>" +
          pole("z-sk-od", "Skúšobná od", z.skusobna_od, "date") +
          '<label class="field"><span>Skúšobná do</span><span class="sp-s-tl"><input type="date" id="z-sk-do" value="' + esc(z.skusobna_do || "") + '"><button type="button" class="btn" data-predlz="14">+14 dní</button></span></label>' +
          pole("z-zapl", "Zaplatené do", z.zaplatene_do, "date") +
        '</div><p class="sp-pozn">„Zaplatené do“ sa posúva samo, keď zapíšeš platbu nižšie.</p></section>' +

        '<section class="sp-box"><h3>Poznámky</h3><div class="form-grid">' + pole("z-zdroj", "Odkiaľ prišiel", z.zdroj, "text", ' placeholder="odporúčanie, web, telefonát…"') + "</div>" +
          '<label class="field"><span>Poznámky pre mňa</span><textarea id="z-pozn" rows="4" placeholder="dohody, sľuby, s kým som hovoril…">' + esc(z.poznamky || "") + "</textarea></label></section>" +

        '<div class="sp-uloz"><button type="submit" class="btn primary">' + (novy ? "Uložiť zákazníka" : "Uložiť zmeny") + '</button><a class="btn ghost" href="#">Zrušiť</a>' +
          (novy || (z.stav === "vlastna" && z.typ === "kancelaria") ? "" : '<button type="button" class="btn danger sp-zmaz" id="z-zmaz">Zmazať zákazníka</button>') + "</div>" +
      "</form>" +
      (novy ? "" : kontaktHtml(z) + pristupHtml(z) + platbyHtml(z, platby));

    okresyNaplnit(z.okresy || []);
    zobrazPoleWebov();
    document.querySelectorAll('[name="typ"], [name="mod"]').forEach(function (x) { x.addEventListener("change", zobrazPoleWebov); });
    $("#z-obdobie").value = z.platba_obdobie || "mesacne";
    $("#z-stav").value = z.stav;
    var form = $("#sp-form");

    $("#z-cennik").addEventListener("click", function () {
      var moduly = Array.from(form.querySelectorAll('[name="mod"]:checked')).map(function (x) { return x.value; });
      var okr = okresyZPola();
      var weby = pocetWebovZPola();
      var c = cenaPodlaCennika(moduly, okr.length, weby);
      $("#z-cena").value = c.cena || "";
      var sWebom = moduly.indexOf("web") >= 0;
      $("#z-cennik-info").textContent = (moduly.indexOf("skener") >= 0 ? "Skener: " + Math.max(1, okr.length) + " okr. = " + eur(cenaSkenera(okr.length, sWebom)) + (sWebom ? " (s webom za polovicu)" : "") + ". " : "") +
        (sWebom ? (weby > 1 ? "Osobné weby: " + weby + " × " + eur(cenaZaWeb(weby)) + " = " + eur(cenaWebov(weby)) + ". " : "Osobný web 57 €. ") : "") + (c.nezname.length ? "Bez ceny v cenníku: " + c.nezname.join(", ") + " – dopíš ručne." : "") +
        ($("#z-obdobie").value === "rocne" && c.cena ? " Ročne: " + eur(c.cena * 11) + "." : "");
    });
    form.querySelector("[data-predlz]").addEventListener("click", function () {
      var v = $("#z-sk-do").value; var zaklad = v && v > dnes() ? v : dnes();
      $("#z-sk-do").value = plusDni(zaklad, 14);
    });
    form.addEventListener("submit", function (e) { e.preventDefault(); ulozZakaznika(novy ? null : z); });
    if (!novy) {
      if ($("#z-zmaz")) $("#z-zmaz").addEventListener("click", function () { zmazZakaznika(z); });
      document.querySelectorAll("[data-akcia]").forEach(function (b) { b.addEventListener("click", function () { rychlaAkcia(z, b.dataset.akcia); }); });
      platbyUdalosti(z);
      kontaktUdalosti(z);
    } else {
      $("#z-nazov").focus();
    }
    window.scrollTo(0, 0);
  }
  // okresy: jedna roleta na okres, „+ Pridať ďalší okres“ pridá ďalšiu; ten istý okres sa nedá vybrať dvakrát
  function okresMoznosti(navyse) {
    return '<option value="">Vyber okres</option>' + (navyse ? '<option value="' + esc(navyse) + '">' + esc(navyse) + " (mimo zoznamu)</option>" : "") +
      KRAJE.map(function (k) { return '<optgroup label="' + esc(k[0]) + '">' + k[1].map(function (o) { return '<option value="' + esc(o) + '">' + esc(o) + "</option>"; }).join("") + "</optgroup>"; }).join("");
  }
  function okresVZozname(o) { return KRAJE.some(function (k) { return k[1].indexOf(o) >= 0; }); }
  function okresRiadok(hodnota) {
    var zoz = $("#z-okresy"), w = document.createElement("div"), n = zoz.children.length + 1;
    w.className = "sp-okr-r";
    w.innerHTML = '<div class="field"><select aria-label="Okres ' + n + '">' +
      okresMoznosti(hodnota && !okresVZozname(hodnota) ? hodnota : "") + "</select></div>" +
      '<button type="button" class="btn ghost sp-okr-x" aria-label="Odobrať okres" title="Odobrať okres">×</button>';
    zoz.appendChild(w);
    var sel = w.querySelector("select");
    sel.value = hodnota || "";
    sel.addEventListener("change", okresyObnov);
    w.querySelector(".sp-okr-x").addEventListener("click", function () {
      zoz.removeChild(w);
      if (!zoz.children.length) okresRiadok("");
      okresyObnov();
    });
    return sel;
  }
  function okresyObnov() {
    var ss = Array.from(document.querySelectorAll("#z-okresy select")), vyb = ss.map(function (x) { return x.value; });
    ss.forEach(function (x, i) {
      Array.from(x.options).forEach(function (o) { if (o.value) o.disabled = o.value !== x.value && vyb.indexOf(o.value) >= 0; });
      x.closest(".sp-okr-r").classList.toggle("hlavny", i === 0);
      x.setAttribute("aria-label", i === 0 ? "Hlavný okres" : "Okres " + (i + 1));
    });
    var plus = $("#z-okr-plus"); if (plus) plus.disabled = ss.length >= 79;
  }
  function okresyNaplnit(okresy) {
    $("#z-okresy").innerHTML = "";
    var zoz = (okresy || []).filter(function (o, i, a) { return o && a.indexOf(o) === i; });
    if (!zoz.length) zoz = [""];
    zoz.forEach(function (o) { okresRiadok(o); });
    okresyObnov();
    $("#z-okr-plus").addEventListener("click", function () { var s = okresRiadok(""); okresyObnov(); s.focus(); });
  }
  // počet webov má zmysel len pri kancelárii s objednaným osobným webom (samostatný maklér má vždy 1)
  function pocetWebovZPola() {
    var kanc = (document.querySelector('[name="typ"]:checked') || {}).value === "kancelaria";
    return kanc ? Math.max(1, parseInt($("#z-weby").value, 10) || 1) : 1;
  }
  function zobrazPoleWebov() {
    var kanc = (document.querySelector('[name="typ"]:checked') || {}).value === "kancelaria";
    var web = !!document.querySelector('[name="mod"][value="web"]:checked');
    $("#z-weby-pole").hidden = !(kanc && web);
  }
  function okresyZPola() {
    return Array.from(document.querySelectorAll("#z-okresy select")).map(function (x) { return x.value; })
      .filter(function (o, i, a) { return o && a.indexOf(o) === i; });
  }
  function hodnota(id) { var v = $(id).value.trim(); return v === "" ? null : v; }

  async function ulozZakaznika(z) {
    var form = $("#sp-form");
    var nazov = $("#z-nazov").value.trim();
    if (!nazov) { $("#z-nazov").focus(); return toast("Doplň názov alebo meno zákazníka.", true); }
    var skOd = hodnota("#z-sk-od"), skDo = hodnota("#z-sk-do");
    if (skOd && skDo && skDo < skOd) return toast("Koniec skúšobnej doby je pred jej začiatkom.", true);
    var data = {
      typ: form.querySelector('[name="typ"]:checked').value, nazov: nazov,
      ico: hodnota("#z-ico"), dic: hodnota("#z-dic"), ic_dph: hodnota("#z-icdph"), adresa: hodnota("#z-adresa"),
      kontakt_meno: hodnota("#z-kontakt"), telefon: hodnota("#z-tel"), email: hodnota("#z-email"), web: hodnota("#z-web"),
      moduly: Array.from(form.querySelectorAll('[name="mod"]:checked')).map(function (x) { return x.value; }),
      okresy: okresyZPola(),
      pocet_maklerov: Math.max(0, parseInt($("#z-pocet").value, 10) || 0),
      pocet_webov: pocetWebovZPola(),
      platba_obdobie: $("#z-obdobie").value,
      mesacna_cena: hodnota("#z-cena") == null ? null : Number(hodnota("#z-cena")),
      cena_zamrazena_do: hodnota("#z-zamraz"),
      stav: $("#z-stav").value, skusobna_od: skOd, skusobna_do: skDo, zaplatene_do: hodnota("#z-zapl"),
      zdroj: hodnota("#z-zdroj"), poznamky: hodnota("#z-pozn"),
    };
    var btn = form.querySelector('[type="submit"]'); btn.disabled = true;
    try {
      var r = z ? await sb.from("zakaznici").update(data).eq("id", z.id).select().single()
                : await sb.from("zakaznici").insert(data).select().single();
      if (r.error) throw r.error;
      await nacitaj();
      toast(z ? "Zmeny sú uložené." : "Zákazník je zapísaný.");
      if (z) detail(S.zak.find(function (x) { return x.id === r.data.id; }));
      else location.hash = "#z/" + r.data.id;
    } catch (e) { toast(chybaText(e), true); btn.disabled = false; }
  }
  async function zmazZakaznika(z) {
    var pl = S.platby.filter(function (p) { return p.zakaznik_id === z.id; }).length;
    if (!confirm("Naozaj zmazať zákazníka „" + z.nazov + "“" + (pl ? " aj s " + pl + " zapísanými platbami" : "") + "?\n\nAk už nespolupracujete, radšej mu nastav stav Zrušený – história ostane.")) return;
    var r = await sb.from("zakaznici").delete().eq("id", z.id);
    if (r.error) return toast(chybaText(r.error), true);
    await nacitaj(); toast("Zákazník je zmazaný."); location.hash = "";
  }

  // ---------------------------------------------------------------- rýchle akcie
  function rychleAkcie(z) {
    var b = [];
    if (z.stav === "zaujemca") b.push(["skuska", "Spustiť skúšobnú dobu (14 dní)"]);
    if (z.stav === "skusobna") b.push(["predlz14", "Predĺžiť skúšku o 14 dní"], ["aktivny", "Prešiel na platenú verziu"]);
    if (z.stav === "aktivny") b.push(["pozastavit", "Pozastaviť"]);
    if (z.stav === "pozastaveny") b.push(["aktivny", "Obnoviť"]);
    if (z.stav === "zruseny") b.push(["obnovit_zaujemca", "Vrátiť medzi záujemcov"]);
    else if (z.stav !== "vlastna" || z.typ === "makler") b.push(["zrusit", "Zrušiť spoluprácu"]);
    return '<div class="sp-akcie">' + b.map(function (x) { return '<button type="button" class="btn' + (x[0] === "zrusit" ? " ghost danger" : "") + '" data-akcia="' + x[0] + '">' + x[1] + "</button>"; }).join("") +
      (z.telefon ? '<a class="btn ghost" href="tel:' + esc(z.telefon.replace(/\s/g, "")) + '">📞 ' + esc(z.telefon) + "</a>" : "") +
      (z.email ? '<a class="btn ghost" href="mailto:' + esc(z.email) + '">✉ ' + esc(z.email) + "</a>" : "") + "</div>";
  }
  async function rychlaAkcia(z, a) {
    var zmena = {};
    if (a === "skuska") { zmena = { stav: "skusobna", skusobna_od: dnes(), skusobna_do: plusDni(dnes(), 14) }; }
    if (a === "predlz14") { var zaklad = z.skusobna_do && z.skusobna_do > dnes() ? z.skusobna_do : dnes(); zmena = { skusobna_do: plusDni(zaklad, 14) }; }
    if (a === "aktivny") zmena = { stav: "aktivny" };
    if (a === "pozastavit") { if (!confirm("Pozastaviť zákazníka „" + z.nazov + "“?")) return; zmena = { stav: "pozastaveny" }; }
    if (a === "zrusit") { if (!confirm("Zrušiť spoluprácu so zákazníkom „" + z.nazov + "“? Údaje aj platby ostanú zapísané.")) return; zmena = { stav: "zruseny" }; }
    if (a === "obnovit_zaujemca") zmena = { stav: "zaujemca" };
    var r = await sb.from("zakaznici").update(zmena).eq("id", z.id).select().single();
    if (r.error) return toast(chybaText(r.error), true);
    await nacitaj();
    toast(a === "predlz14" ? "Skúšobná doba je predĺžená do " + dat(r.data.skusobna_do) + "." : "Uložené.");
    detail(S.zak.find(function (x) { return x.id === z.id; }));
  }

  // ---------------------------------------------------------------- platby
  function platbyHtml(z, platby) {
    var od = z.zaplatene_do && z.zaplatene_do >= dnes() ? plusDni(z.zaplatene_do, 1) : dnes();
    return '<section class="sp-box sp-platby"><h3>Platby</h3>' +
      platbaForm({ id: "pl", od: od, tlacidlo: "Zapísať platbu", poznId: "pl-zaco", poznPopis: "Za čo (na faktúru)", poznPh: "napr. skener november",
        obdobia: [{ n: "1 mesiac", mes: 1, zaklad: z.mesacna_cena ? Number(z.mesacna_cena) : null, pozn: "mesačné predplatné" },
                  { n: "1 rok (platí 11 mesiacov)", mes: 12, zaklad: z.mesacna_cena ? Math.round(Number(z.mesacna_cena) * 1100) / 100 : null, pozn: "ročné predplatné" }],
        zlavy: [[0], [10], [20], [50]] }) +

      (platby.length ? '<div class="sp-pl-zoznam">' + platby.map(function (p) {
        return '<div class="sp-pl"><span class="sp-pl-d">' + dat(p.datum) + "</span><b>" + eur(p.suma) + "</b>" +
          "<span>" + (p.obdobie_od || p.obdobie_do ? dat(p.obdobie_od) + " – " + dat(p.obdobie_do) : "") + (p.za_co ? " · " + esc(p.za_co) : "") + (p.cislo_faktury ? " · FA " + esc(p.cislo_faktury) : "") + "</span>" +
          '<button type="button" class="btn ghost danger" data-zmaz-pl="' + p.id + '" title="Zmazať platbu" aria-label="Zmazať platbu">×</button></div>';
      }).join("") + "</div>" : '<p class="sp-nic">Zatiaľ žiadna platba.</p>') + "</section>";
  }
  function platbyUdalosti(z) {
    var f = $("#pl-form");
    platbaNapoj({ id: "pl", poznId: "pl-zaco", obdobia: [{ mes: 1, zaklad: z.mesacna_cena ? Number(z.mesacna_cena) : null, pozn: "mesačné predplatné" },
      { mes: 12, zaklad: z.mesacna_cena ? Math.round(Number(z.mesacna_cena) * 1100) / 100 : null, pozn: "ročné predplatné" }] });
    f.addEventListener("submit", async function (e) {
      e.preventDefault();
      var suma = Number($("#pl-suma").value);
      if (!suma) { $("#pl-zaklad").focus(); return toast("Vyber obdobie alebo zadaj cenu.", true); }
      var od = hodnota("#pl-od"), d = hodnota("#pl-do");
      if (od && d && d < od) return toast("Obdobie „do“ je pred „od“.", true);
      var btn = f.querySelector('[type="submit"]'); btn.disabled = true;
      var r = await sb.from("zakaznici_platby").insert({ zakaznik_id: z.id, datum: hodnota("#pl-datum") || dnes(), suma: suma, obdobie_od: od, obdobie_do: d, za_co: hodnota("#pl-zaco"), cislo_faktury: hodnota("#pl-fa") });
      if (r.error) { btn.disabled = false; return toast(chybaText(r.error), true); }
      await nacitaj();
      var nz = S.zak.find(function (x) { return x.id === z.id; });
      toast("Platba je zapísaná" + (nz.zaplatene_do ? " – zaplatené do " + dat(nz.zaplatene_do) : "") + ".");
      detail(nz);
    });
    document.querySelectorAll("[data-zmaz-pl]").forEach(function (b) {
      b.addEventListener("click", async function () {
        if (!confirm("Zmazať túto platbu?")) return;
        var r = await sb.from("zakaznici_platby").delete().eq("id", Number(b.dataset.zmazPl));
        if (r.error) return toast(chybaText(r.error), true);
        await nacitaj(); toast("Platba je zmazaná."); detail(S.zak.find(function (x) { return x.id === z.id; }));
      });
    });
  }
  // prístup: zákazník sa registruje sám cez odkaz z e-mailu (101_samoregistracia.sql)
  function pristupHtml(z) {
    var h = '<section class="sp-box sp-pristup"><h3>Prístup do aplikácie</h3>';
    if (z.stav === "vlastna") return h + "<p>Vlastná kancelária Týpka – prístup bez obmedzenia.</p></section>";
    if (z.registrovany) return h + "<p>✓ Zaregistrovaný " + dat(z.registrovany) + ". Prihlasuje sa e-mailom " + esc(z.email || "") + ".</p></section>";
    var st = z.registracia_poslat ? "E-mail s odkazom na registráciu čaká na odoslanie (odíde do pár minút)." :
      z.registracia_email ? "E-mail s odkazom na registráciu odišiel " + dat(z.registracia_email) + (z.registracia_do ? ", odkaz platí do " + dat(z.registracia_do) : "") + "." :
      "E-mail s odkazom na registráciu zatiaľ neodišiel.";
    return h + "<p>" + st + (z.stav === "aktivny"
        ? " Cez odkaz si zákazník sám nastaví heslo a telefón" + ((z.moduly || []).indexOf("skener") >= 0 ? " a okresy" : "") + " a môže hneď začať – bez skúšobnej doby." +
          (lenKontakty(z) ? " Okresy sa prenesú zo zákazníka." : "")
        : " Cez odkaz si zákazník sám nastaví heslo, telefón a najviac 3 okresy a hneď mu začne 14-dňová skúšobná doba.") + "</p>" +
      (z.email && z.stav !== "zruseny" ? '<div class="sp-akcie" style="margin:0"><button type="button" class="btn" id="z-reg">' +
        (z.registracia_email || z.registracia_poslat ? "Poslať odkaz znova" : "Poslať odkaz na registráciu") + "</button></div>" :
        "<p>" + (z.stav === "zruseny" ? "Zákazník je zrušený." : "Na poslanie odkazu treba vyplniť e-mail.") + "</p>") + "</section>";
  }
  // kontakt kvôli predĺženiu / platenej verzii
  function kontaktHtml(z) {
    if (z.stav === "vlastna") return "";
    return '<section class="sp-box sp-kontakt"><h3>Kontakt kvôli predĺženiu</h3>' +
      (z.kontaktovany ? '<p class="sp-kont-ok">✓ Kontaktovaný ' + dat(z.kontaktovany) + "</p>" : '<p class="sp-kont-nie">Zatiaľ nekontaktovaný.</p>') +
      '<label class="field"><span>Poznámka ku kontaktu</span><textarea id="z-kont-pozn" rows="2" maxlength="1000" placeholder="napr. volal som, rozmýšľa do piatku">' + esc(z.kontakt_poznamka || "") + "</textarea></label>" +
      '<div class="sp-akcie" style="margin:0"><button type="button" class="btn primary" id="z-kont">' + (z.kontaktovany ? "Uložiť a označiť dnešným dátumom" : "Označiť ako kontaktovaný") + "</button>" +
      (z.kontaktovany ? '<button type="button" class="btn ghost" id="z-kont-zrus">Zrušiť označenie</button>' : "") + "</div></section>";
  }
  function kontaktUdalosti(z) {
    async function uloz(zmena, sprava) {
      var r = await sb.from("zakaznici").update(zmena).eq("id", z.id).select().single();
      if (r.error) return toast(chybaText(r.error), true);
      await nacitaj(); toast(sprava); detail(S.zak.find(function (x) { return x.id === z.id; }));
    }
    var k = $("#z-kont");
    if (k) k.addEventListener("click", function () {
      uloz({ kontaktovany: new Date().toISOString(), kontakt_poznamka: $("#z-kont-pozn").value.trim() || null }, "Označené ako kontaktovaný.");
    });
    var kz = $("#z-kont-zrus");
    if (kz) kz.addEventListener("click", function () { uloz({ kontaktovany: null }, "Označenie je zrušené."); });
    var rg = $("#z-reg");
    if (rg) rg.addEventListener("click", async function () {
      if ((z.registracia_email || z.registracia_poslat) && !confirm("Poslať nový odkaz na " + z.email + "? Starý odkaz prestane platiť.")) return;
      rg.disabled = true;
      var r = await sb.rpc("poslat_registraciu", { p_zakaznik: z.id });
      rg.disabled = false;
      if (r.error) return toast(chybaText(r.error), true);
      await nacitaj(); toast("Odkaz na registráciu odíde na " + z.email + " do pár minút.");
      detail(S.zak.find(function (x) { return x.id === z.id; }));
    });
  }

  // ---------------------------------------------------------------- články na portáli (Týpkove nehnuteľnosti)
  var PORTAL = "https://realitnytypek.sk/nehnutelnosti/";
  var KNIZNICA = ["byt-obyvacka", "byt-kuchyna", "byt-spalna", "byt-centrum", "byt-tehla", "byt-dom", "dom-rodinny", "dom-novostavba", "dom-zahrada", "dom-obyvacka",
    "luxus-obyvacka", "chata", "chata-krb", "chatka", "pozemok", "mesto-namestie", "mesto-letecky"];
  S.clanky = null;
  function zalozky(akt) {
    return '<nav class="sp-zalozky" aria-label="Časti správy">' +
      '<a href="#"' + (akt === "zak" ? ' aria-current="page"' : "") + ">Zákazníci</a>" +
      '<a href="#preverenia"' + (akt === "pv" ? ' aria-current="page"' : "") + ">Preverenia</a>" +
      '<a href="#kontrola" class="sp-zal-kontrola"' + (akt === "kt" ? ' aria-current="page"' : "") + '>Čaká na kontrolu<b class="sp-pocet" data-kontrola-pocet' + (pvCakaPocet() ? "" : " hidden") + ">" + pvCakaPocet() + "</b></a>" +
      '<a href="#clanky"' + (akt === "cl" ? ' aria-current="page"' : "") + ">Články na portáli</a>" +
      '<a href="#kontakty"' + (akt === "ko" ? ' aria-current="page"' : "") + ">Kontakty na predaj</a>" +
      '<a href="#kroky"' + (akt === "pk" ? ' aria-current="page"' : "") + ">Prvé kroky</a>" +
      '<a href="#chyby"' + (akt === "ch" ? ' aria-current="page"' : "") + ">Chyby v aplikácii</a></nav>";
  }
  function fotoClanku(f, maly) {
    if (!f) return "";
    if (/^https:\/\//.test(f)) return f;
    return /^[a-z0-9-]{2,60}$/.test(f) ? "img/web/" + f + (maly ? "-m" : "") + ".webp" : "";
  }
  // ---------------------------------------------------------------- chyby, ktoré videli makléri v aplikácii (posledných 7 dní)
  function casChyby(iso) {
    return new Date(iso).toLocaleString("sk-SK", { day: "numeric", month: "numeric", hour: "2-digit", minute: "2-digit" });
  }
  // ---------------------------------------------------------------- prvé kroky maklérov zákazníkov: kto sa kde zasekol
  function krokyMaklera(k) {
    return [
      ["prihlasenie", "Prvé prihlásenie", !!(k.prihlaseny || k.naposledy)],
      ["profil", "Fotka a telefón", k.foto && k.telefon],
      k.ma_skener && ["obce", "Moje obce", k.obce > 0],
      ["push", "Upozornenia do mobilu", k.push > 0],
      k.ma_skener && ["prevzatie", "Prvý prevzatý inzerát", k.prevzatia > 0],
      k.ma_skener && ["hovor", "Prvý zapísaný hovor", k.hovory > 0],
      k.ma_web && ["web", "Zverejnený web", k.web_zverejneny]
    ].filter(Boolean);
  }
  function stavKrokov(x) {
    var k = x.kroky || {}, L = krokyMaklera(k), hotovo = L.filter(function (c) { return c[2]; }).length;
    var vek = k.vytvorene ? Math.floor((Date.now() - new Date(k.vytvorene).getTime()) / 864e5) : 0;
    var neaktivny = k.naposledy ? Math.floor((Date.now() - new Date(k.naposledy).getTime()) / 864e5) : null;
    var dalsi = L.find(function (c) { return !c[2]; });
    var pozor = (!k.prihlaseny && !k.naposledy && vek >= 1) || (dalsi && vek >= 3 && hotovo < Math.ceil(L.length / 2)) || (neaktivny != null && neaktivny >= 5);
    return { L: L, hotovo: hotovo, vek: vek, neaktivny: neaktivny, dalsi: dalsi, pozor: !!pozor };
  }
  async function krokyPrehlad() {
    $("#sp").innerHTML = zalozky("pk") + '<div class="boot">Načítavam prvé kroky…</div>';
    var r = await sb.rpc("prve_kroky_prehlad");
    if (r.error) { $("#sp").innerHTML = zalozky("pk") + '<p class="sp-nic">Prehľad sa nepodarilo načítať: ' + esc(chybaText(r.error)) + "</p>"; return; }
    S.kroky = r.data || [];
    krokyKresli();
  }
  function krokyKresli() {
    var vlastna = !!S.krokyVlastna;
    var vsetci = (S.kroky || []).map(function (x) { return Object.assign({ st: stavKrokov(x) }, x); });
    var zoz = vsetci.filter(function (x) { return vlastna || x.zakaznik_stav !== "vlastna"; });
    zoz.sort(function (a, b) { return (b.st.pozor - a.st.pozor) || (a.st.vek - b.st.vek) || String(a.meno).localeCompare(String(b.meno), "sk"); });
    var zaseknuti = zoz.filter(function (x) { return x.st.pozor; }).length;
    var hotovi = zoz.filter(function (x) { return x.st.hotovo === x.st.L.length; }).length;
    var pocetVlastna = vsetci.length - vsetci.filter(function (x) { return x.zakaznik_stav !== "vlastna"; }).length;
    $("#sp").innerHTML = zalozky("pk") +
      '<div class="sp-uvod"><div><h1>Prvé kroky maklérov</h1><p>Kto z tvojich zákazníkov už Týpka naozaj používa a kto sa zasekol. Zavolaj tým, ktorí sú označení – najlepšie ešte počas skúšobnej doby.</p></div></div>' +
      '<div class="sp-dlazdice">' + dlazdica("Maklérov", zoz.length, vlastna ? "aj vlastná kancelária" : "u zákazníkov") +
        dlazdica("Zasekli sa", zaseknuti, "treba im zavolať", zaseknuti ? "pozor" : "") + dlazdica("Všetko hotové", hotovi, "prešli všetky kroky") + "</div>" +
      '<div class="sp-prepinace"><div class="sp-filt" role="group" aria-label="Koho ukázať"><span class="sp-filt-n">Ukázať</span>' +
        '<button type="button" data-pkv="0" aria-pressed="' + !vlastna + '"' + (!vlastna ? ' class="akt"' : "") + ">Len zákazníkov <small>" + (vsetci.length - pocetVlastna) + "</small></button>" +
        '<button type="button" data-pkv="1" aria-pressed="' + vlastna + '"' + (vlastna ? ' class="akt"' : "") + ">Aj vlastnú kanceláriu <small>" + vsetci.length + "</small></button></div></div>" +
      (zoz.length ? '<div class="sp-tab" role="table">' +
        '<div class="sp-riadok sp-pk sp-th" role="row"><span>Maklér</span><span>Kancelária</span><span>Kroky</span><span>Ďalší krok</span><span>Naposledy v Týpkovi</span><span></span></div>' +
        zoz.map(function (x) {
          var st = x.st, k = x.kroky || {}, tel = String(x.telefon || "").replace(/[^\d+]/g, "");
          var zak = x.zakaznik_id ? S.zak.find(function (z) { return z.id === x.zakaznik_id; }) : null;
          var stz = zak ? stav(zak) : null;
          return '<div class="sp-riadok sp-pk' + (st.pozor ? " pk-pozor" : "") + '" role="row">' +
            '<span class="sp-meno"><b>' + esc(x.meno) + (x.rola === "admin" ? ' <small class="pk-rola">admin</small>' : "") + "</b><small>" + esc(x.email || "") + "</small></span>" +
            '<span class="sp-meno"><b>' + (zak ? '<a href="#z/' + zak.id + '">' + esc(x.kancelaria) + "</a>" : esc(x.kancelaria)) + "</b>" + (stz ? '<small><em class="sp-stav ' + stz.c + '">' + esc(stz.t) + "</em></small>" : "") + "</span>" +
            '<span class="pk-body" aria-label="' + st.hotovo + " z " + st.L.length + ' krokov">' + st.L.map(function (c) { return '<i class="' + (c[2] ? "ok" : "") + '" title="' + esc(c[1] + (c[2] ? " – hotovo" : " – ešte nie")) + '"></i>'; }).join("") +
              "<small>" + st.hotovo + " z " + st.L.length + "</small></span>" +
            '<span class="sp-meno">' + (st.dalsi ? "<b>" + esc(st.dalsi[1]) + "</b><small>" + (st.pozor ? "⚠️ " : "") + (st.vek ? "účet má " + dni(st.vek) : "účet založený dnes") + "</small>" : '<b class="pk-hotovo">✓ Všetko hotové</b>') + "</span>" +
            '<span class="sp-meno"><b>' + (k.naposledy ? (st.neaktivny === 0 ? "dnes" : "pred " + dni(st.neaktivny)) : k.prihlaseny ? "–" : "ešte sa neprihlásil") + "</b>" +
              (k.prevzatia || k.hovory ? "<small>" + k.prevzatia + " prevzatí · " + k.hovory + " hovorov</small>" : "") + "</span>" +
            '<span class="pk-akcie">' + (tel ? '<a class="btn" href="tel:' + esc(tel) + '">Zavolať</a>' : "") + (x.email ? '<a class="btn" href="mailto:' + esc(x.email) + '">E-mail</a>' : "") + "</span></div>";
        }).join("") + "</div>"
      : '<div class="sp-prazdne"><img src="typek-postava.png" alt="" width="110" height="124"><h3>Zatiaľ žiadni makléri zákazníkov</h3><p>Keď sa zaregistruje prvý zákazník, uvidíš tu, ako postupuje. Svoju kanceláriu si zobrazíš prepínačom vyššie.</p></div>');
    $("#sp").querySelectorAll("[data-pkv]").forEach(function (b) { b.onclick = function () { S.krokyVlastna = b.dataset.pkv === "1"; krokyKresli(); }; });
  }
  async function chybyPrehlad() {
    $("#sp").innerHTML = zalozky("ch") + '<div class="boot">Načítavam chyby…</div>';
    var r = await sb.rpc("chyby_prehlad", { p_dni: 7 });
    if (r.error) { $("#sp").innerHTML = zalozky("ch") + '<p class="sp-nic">Chyby sa nepodarilo načítať: ' + esc(chybaText(r.error)) + "</p>"; return; }
    var d = r.data || [], dnes = new Date().toDateString();
    var dnesPocet = d.filter(function (x) { return new Date(x.cas).toDateString() === dnes; }).length;
    $("#sp").innerHTML = zalozky("ch") +
      '<div class="sp-uvod"><div><h1>Chyby v aplikácii</h1><p>Čo maklérom v Týpkovi nešlo za posledných 7 dní (' + d.length + ", z toho dnes " + dnesPocet + "). " +
        "Výpadky internetu a hlášky na zle vyplnený formulár sa nezapisujú. Záznamy sa po 30 dňoch mažú.</p></div></div>" +
      (d.length ? '<div class="sp-tab" role="table">' +
        '<div class="sp-riadok sp-chyba sp-th" role="row"><span>Kedy</span><span>Kto</span><span>Kde</span><span>Chyba</span></div>' +
        d.map(function (x) {
          return '<div class="sp-riadok sp-chyba" role="row"><span>' + esc(casChyby(x.cas)) + "</span>" +
            '<span class="sp-meno"><b>' + esc(x.makler) + "</b><small>" + esc(x.kancelaria) + "</small></span>" +
            '<span class="sp-meno"><b>' + esc(x.kde || "–") + "</b><small>" + esc(String(x.zariadenie || "").split(" · ")[0]) + (x.verzia ? " · verzia " + esc(x.verzia) : "") + "</small></span>" +
            '<span class="sp-chyba-text" title="' + esc(x.zariadenie || "") + '">' + esc(x.sprava) + "</span></div>";
        }).join("") + "</div>"
      : '<div class="sp-prazdne"><img src="typek-postava.png" alt="" width="110" height="124"><h3>Žiadne chyby</h3><p>Za posledných 7 dní makléri v aplikácii nevideli žiadnu chybu.</p></div>');
  }
  async function nacitajClanky() {
    var r = await sb.rpc("portal_clanky_sprava");
    if (r.error) throw r.error;
    S.clanky = r.data || [];
  }
  async function clankyPrehlad() {
    $("#sp").innerHTML = zalozky("cl") + '<div class="boot">Načítavam články…</div>';
    try { await nacitajClanky(); } catch (e) { $("#sp").innerHTML = zalozky("cl") + '<p class="sp-nic">Články sa nepodarilo načítať: ' + esc(chybaText(e)) + "</p>"; return; }
    var zv = S.clanky.filter(function (c) { return c.stav === "zverejnene"; }).length;
    $("#sp").innerHTML = zalozky("cl") +
      '<div class="sp-uvod"><div><h1>Články na portáli</h1><p>Články v Týpkových nehnuteľnostiach (' + zv + " zverejnených). " +
        '<a href="' + PORTAL + '#clanky" target="_blank" rel="noopener">Pozrieť na portáli</a></p></div>' +
        '<a class="btn primary sp-novy" href="#clanok-novy">+ Nový článok</a></div>' +
      (S.clanky.length ? '<div class="sp-clanky">' + S.clanky.map(function (c) {
        var f = fotoClanku(c.foto, true);
        return '<a class="sp-cl" href="#clanok/' + c.id + '">' + (f ? '<img src="' + esc(f) + '" alt="" loading="lazy">' : '<span class="sp-cl-bez"></span>') +
          "<span><b>" + esc(c.nadpis) + "</b><small>" + dat(c.datum) + (c.autor ? " · " + esc(c.autor) : "") + "</small>" +
          (c.perex ? "<em>" + esc(c.perex) + "</em>" : "") + "</span>" +
          '<i class="sp-stav ' + (c.stav === "zverejnene" ? "dobry" : "sivy") + '">' + (c.stav === "zverejnene" ? "Zverejnený" : "Koncept") + "</i></a>";
      }).join("") + "</div>"
      : '<div class="sp-prazdne"><img src="typek-postava.png" alt="" width="110" height="124"><h3>Zatiaľ žiadne články</h3><p>Napíš prvý článok. Zobrazí sa v Týpkových nehnuteľnostiach v časti Články.</p><a class="btn primary" href="#clanok-novy">+ Nový článok</a></div>');
  }
  async function clanokEditor(id) {
    if (!S.clanky) { try { await nacitajClanky(); } catch (e) { return hlaska("Články sa nepodarilo načítať", chybaText(e), '<a class="btn" href="#clanky">Späť</a>'); } }
    var c = id ? S.clanky.find(function (x) { return x.id === id; }) : null;
    if (id && !c) { location.hash = "#clanky"; return; }
    var novy = !c;
    c = c || { nadpis: "", perex: "", text: "", foto: "", autor: "", stav: "koncept" };
    var vlastna = c.foto && !/^[a-z0-9-]{2,60}$/.test(c.foto) ? c.foto : "";
    $("#sp").innerHTML = zalozky("cl") +
      '<a class="sp-spat" href="#clanky">← Všetky články</a>' +
      '<div class="sp-uvod"><div><h1>' + (novy ? "Nový článok" : esc(c.nadpis)) + "</h1>" +
        (novy ? "<p>Článok sa zobrazí v Týpkových nehnuteľnostiach, keď ho zverejníš.</p>" :
          "<p>" + (c.stav === "zverejnene" ? 'Zverejnený ' + dat(c.datum) + ' · <a href="' + PORTAL + "clanky/" + esc(c.slug) + '" target="_blank" rel="noopener">Pozrieť na portáli</a>' : "Koncept – na portáli ho zatiaľ nikto nevidí") + "</p>") + "</div></div>" +
      '<form id="cl-form" class="sp-form" novalidate>' +
        '<section class="sp-box"><h3>Text</h3>' +
          '<label class="field"><span>Nadpis</span><input id="cl-nadpis" maxlength="140" required value="' + esc(c.nadpis) + '"></label>' +
          '<label class="field"><span>Úvod (zobrazí sa aj na karte článku)</span><textarea id="cl-perex" rows="3" maxlength="400">' + esc(c.perex) + "</textarea></label>" +
          '<label class="field"><span>Text článku</span><textarea id="cl-text" rows="16" maxlength="40000">' + esc(c.text) + "</textarea></label>" +
          '<p class="sp-pozn">Prázdny riadok = nový odsek. Riadok začínajúci <b>## </b> je medzinadpis. Riadky začínajúce <b>- </b> sú zoznam.</p>' +
          '<label class="field"><span>Autor (nepovinné)</span><input id="cl-autor" maxlength="80" value="' + esc(c.autor || "") + '" placeholder="napr. Martin Augustiňák"></label>' +
        "</section>" +
        '<section class="sp-box"><h3>Fotka</h3>' +
          '<div class="sp-kniznica" role="radiogroup" aria-label="Fotka z knižnice">' +
            '<label><input type="radio" name="cl-foto" value=""' + (!c.foto ? " checked" : "") + '><span class="sp-kn-bez">Bez fotky</span></label>' +
            KNIZNICA.map(function (k) { return '<label><input type="radio" name="cl-foto" value="' + k + '"' + (c.foto === k ? " checked" : "") + '><img src="img/web/' + k + '-m.webp" alt="' + k + '" loading="lazy"></label>'; }).join("") +
          "</div>" +
          '<label class="field"><span>Alebo adresa vlastnej fotky (https://…)</span><input id="cl-url" type="url" placeholder="https://" value="' + esc(vlastna) + '"></label>' +
        "</section>" +
        '<section class="sp-box"><h3>Zverejnenie</h3><div class="sp-seg" role="radiogroup" aria-label="Stav článku">' +
          [["koncept", "Koncept"], ["zverejnene", "Zverejnený na portáli"]].map(function (x) { return '<label><input type="radio" name="cl-stav" value="' + x[0] + '"' + (c.stav === x[0] ? " checked" : "") + "><span>" + x[1] + "</span></label>"; }).join("") +
        "</div></section>" +
        '<div class="sp-uloz"><button type="submit" class="btn primary">' + (novy ? "Uložiť článok" : "Uložiť zmeny") + '</button><a class="btn ghost" href="#clanky">Zrušiť</a>' +
          (novy ? "" : '<button type="button" class="btn danger sp-zmaz" id="cl-zmaz">Zmazať článok</button>') + "</div>" +
      "</form>";
    var form = $("#cl-form");
    $("#cl-url").addEventListener("input", function () { if (this.value.trim()) form.querySelectorAll('[name="cl-foto"]').forEach(function (r) { r.checked = false; }); });
    form.querySelectorAll('[name="cl-foto"]').forEach(function (r) { r.addEventListener("change", function () { $("#cl-url").value = ""; }); });
    form.addEventListener("submit", async function (e) {
      e.preventDefault();
      var vyb = form.querySelector('[name="cl-foto"]:checked'), url = $("#cl-url").value.trim();
      var data = { id: novy ? null : c.id, nadpis: $("#cl-nadpis").value, perex: $("#cl-perex").value, text: $("#cl-text").value,
        autor: $("#cl-autor").value, foto: url || (vyb ? vyb.value : ""), stav: (form.querySelector('[name="cl-stav"]:checked') || {}).value || "koncept" };
      if (url && !/^https:\/\//.test(url)) return toast("Adresa fotky musí začínať https://", true);
      var btn = form.querySelector('[type="submit"]'); btn.disabled = true;
      var r = await sb.rpc("ulozit_portal_clanok", { p: data });
      btn.disabled = false;
      if (r.error) return toast(chybaText(r.error), true);
      await nacitajClanky();
      toast(r.data.stav === "zverejnene" ? "Článok je uložený a zverejnený na portáli." : "Článok je uložený ako koncept.");
      if (novy) location.hash = "#clanok/" + r.data.id; else clanokEditor(r.data.id);
    });
    if (!novy) $("#cl-zmaz").addEventListener("click", async function () {
      if (!confirm("Zmazať článok „" + c.nadpis + "“? Z portálu zmizne hneď.")) return;
      var r = await sb.rpc("zmazat_portal_clanok", { p_id: c.id });
      if (r.error) return toast(chybaText(r.error), true);
      await nacitajClanky(); toast("Článok je zmazaný."); location.hash = "#clanky";
    });
  }

  // ---------------------------------------------------------------- kontakty na predaj (migrácia 117)
  // žiadosti o odhad z vybraných okresov idú „na predaj“ kanceláriám: nastavenie, čo je na predaji, reklamácie, kredit kancelárií
  function cas(s) { if (!s) return "–"; var d = new Date(s); return d.getDate() + ". " + (d.getMonth() + 1) + ". " + String(d.getHours()).padStart(2, "0") + ":" + String(d.getMinutes()).padStart(2, "0"); }
  function odpocet(kedy) {
    var ms = new Date(kedy) - Date.now(); if (ms <= 60000) return "o chvíľu";
    var h = Math.floor(ms / 3600000), m = Math.floor((ms % 3600000) / 60000);
    return "o " + (h ? h + " h" + (m ? " " : "") : "") + (m ? m + " min" : "");
  }
  function nedvihaInfo(n) {
    if (!n) return "";
    return "<small>📵 Kancelária zapísala „Nedvíha“ " + n.pocet + "× (naposledy " + cas(n.posledne) + ") · " +
      (n.email ? "e-mail klientovi odišiel " + cas(n.email) : n.email_chyba ? "e-mail klientovi sa nepodaril: " + esc(n.email_chyba) : "e-mail klientovi neodišiel") + "</small>";
  }
  async function kontaktyPrehlad() {
    if (!$(".sp-kontakty")) $("#sp").innerHTML = zalozky("ko") + '<div class="boot">Načítavam kontakty…</div>';
    var r = await sb.rpc("kontakty_sprava");
    if (r.error) { $("#sp").innerHTML = zalozky("ko") + '<p class="sp-nic">Kontakty sa nepodarilo načítať: ' + esc(chybaText(r.error)) + "</p>"; return; }
    var D = r.data, N = D.nastavenie, vybrane = {};
    // „Nedvíha“ pri reklamovaných kontaktoch (124) – len informácia, dôvodom reklamácie to nie je
    var NDV = {};
    if (D.reklamacie.length) {
      var ri = await sb.rpc("kontakty_nedviha_info", { p_ids: D.reklamacie.map(function (x) { return x.odhad_id; }).filter(Boolean) });
      if (!ri.error && ri.data) NDV = ri.data;
    }
    var cenyOkr = JSON.parse(JSON.stringify(N.ceny_okresy || {}));   // vlastné ceny okresov (118)
    var VY = N.vyhody || { prednost_min: 60, zlava_jeden: 10, zlava_oba: 20, zadarmo_jeden: 5, zadarmo_oba: 5, mesacne_oba: 1 };   // výhody (123)
    (N.okresy || []).forEach(function (o) { vybrane[o] = true; });
    var naPredaj = D.trh.filter(function (t) { return !t.predane; }), predane = D.trh.filter(function (t) { return t.predane; });
    var cakaRekl = D.reklamacie.filter(function (x) { return x.stav === "caka"; });
    var trzba = D.kancelarie.reduce(function (s, k) { return s + Number(k.zaplatene || 0); }, 0);
    var kredity = D.kancelarie.reduce(function (s, k) { return s + Number(k.kredit || 0); }, 0);
    var kupene = predane.filter(function (t) { return t.ako === "nakup"; });

    var h = zalozky("ko") +
      '<div class="sp-uvod"><div><h1>Kontakty na predaj</h1><p>Žiadosti o odhad z vybraných okresov nedostane maklér hneď – kancelárie s týmto okresom vidia náhľad bez osobných údajov ' +
        "a kontakt dostane tá, ktorá ho prevezme prvá. Cena klesá, prvé kontakty sú zadarmo, potom sa platí z kreditu, ktorý pripíšeš po platbe. " +
        "Ak ho nikto neprevezme, dostane ho záložný maklér.</p></div></div>" +
      '<div class="sp-dlazdice sp-kontakty">' +
        dlazdica("Na predaj teraz", naPredaj.length, (N.okresy || []).length ? (N.okresy || []).length + " " + ((N.okresy || []).length === 1 ? "okres" : (N.okresy || []).length < 5 ? "okresy" : "okresov") + " zapnuté" : "predaj je vypnutý", (N.okresy || []).length ? "" : "pozor") +
        dlazdica("Prevzaté (60 dní)", kupene.length, predane.length - kupene.length + " dostal záložný maklér") +
        dlazdica("Reklamácie", cakaRekl.length, "čakajú na vybavenie", cakaRekl.length ? "pozor" : "") +
        dlazdica("Zaplatené za kontakty", eur(trzba), "spolu, po vrátených reklamáciách") +
        dlazdica("Kredit kancelárií", eur(kredity), "nevyčerpaný") +
      "</div>";

    // reklamácie
    if (D.reklamacie.length) h += '<section class="sp-box"><h3>Reklamácie</h3><div class="sp-ko-zoz">' + D.reklamacie.map(function (x) {
      return '<div class="sp-ko-r"><span class="sp-meno"><b>' + esc(x.nazov || "Kontakt") + "</b><small>" + esc(x.kancelaria || "") + (x.kto ? " · " + esc(x.kto) : "") +
          " · prevzaté " + cas(x.predane) + " za " + (x.zadarmo ? "0 € (zadarmo)" : eur(x.cena)) + "</small>" +
          "<small><b>" + esc(x.dovod) + "</b>" + (x.text ? " – " + esc(x.text) : "") + "</small>" +
          '<small class="sp-ko-kl">Klient: ' + esc([x.meno, x.telefon, x.email].filter(Boolean).join(", ")) + "</small>" + nedvihaInfo(NDV[x.odhad_id]) + "</span>" +
        (x.stav === "caka" ? '<span class="sp-ko-akc"><button type="button" class="btn primary" data-rekl-uznat="' + x.id + '">Uznať</button>' +
          '<button type="button" class="btn ghost" data-rekl-zamietnut="' + x.id + '">Zamietnuť</button></span>'
          : '<i class="sp-stav ' + (x.stav === "uznana" ? "dobry" : "sivy") + '">' + (x.stav === "uznana" ? "Uznaná" : "Zamietnutá") + (x.odpoved ? " – " + esc(x.odpoved) : "") + "</i>") + "</div>";
    }).join("") + "</div></section>";

    // na predaj teraz
    h += '<section class="sp-box"><h3>Na predaj teraz</h3>' + (naPredaj.length ? '<div class="sp-ko-zoz">' + naPredaj.map(function (t) {
      return '<div class="sp-ko-r"><span class="sp-meno"><b>' + esc(t.nazov || "") + "</b><small>" + esc(t.dovod || "") + " · prišla " + cas(t.vytvorene) +
          (new Date(t.od) > Date.now() ? " · cena beží od " + cas(t.od) : "") + " · " + t.kupci + " " + (t.kupci === 1 ? "kancelária ju vidí" : t.kupci < 5 ? "kancelárie ju vidia" : "kancelárií ju vidí") + "</small>" +
          "<small>Teraz <b>" + eur(t.cena) + "</b>" + (t.dalsia ? " · " + odpocet(t.dalsia.kedy) + " " + eur(t.dalsia.c) : "") + " · záložnému maklérovi " + cas(t.koniec) + "</small></span>" +
        '<span class="sp-ko-akc"><button type="button" class="btn ghost" data-zaloha="' + t.id + '">Dať záložnému maklérovi</button></span></div>';
    }).join("") + "</div>" : '<p class="sp-pozn">Teraz nie je na predaj nič.</p>') + "</section>";

    // kancelárie a kredit
    h += '<section class="sp-box"><h3>Kancelárie a kredit</h3><div class="sp-ko-zoz">' + D.kancelarie.map(function (k) {
      var ur = Number(k.uroven) === 2 ? "⭐ Skener aj web" : Number(k.uroven) === 1 ? "⭐ Skener alebo web" : "Bez výhod";
      return '<div class="sp-ko-r"><span class="sp-meno"><b>' + esc(k.nazov) + (k.aktivna ? "" : " (neaktívna)") + "</b><small>" + esc((k.okresy || []).join(", ") || "bez okresov") + " · " + ur + "</small>" +
          "<small>Prevzaté " + k.kupene + " · zaplatené " + eur(k.zaplatene) + " · dobité " + eur(k.dobite) + (Number(N.zadarmo) ? " · zadarmo ešte " + k.zadarmo : "") + "</small></span>" +
        '<span class="sp-ko-akc"><b class="sp-ko-kredit">' + eur(k.kredit) + '</b><button type="button" class="btn" data-dobit="' + k.id + '" data-nazov="' + esc(k.nazov) + '">Pripísať kredit</button></span></div>';
    }).join("") + "</div></section>";

    // nastavenie
    // „Bratislava“ a „Košice“ sú v zozname obcí len ako mestá – žiadosti z mestských častí majú okres Bratislava I – V / Košice I – IV
    var okresy = (D.vsetky_okresy || []).filter(function (o) { return o !== "Bratislava" && o !== "Košice"; });
    h += '<form class="sp-box sp-ko-nast" id="ko-nast" novalidate><h3>Nastavenie</h3>' +
      '<div class="sp-okresy"><span class="sp-okresy-l">Okresy, v ktorých sa žiadosti o odhad predávajú (ostatné idú maklérovi z obce ako doteraz)</span>' +
        '<input type="search" id="ko-hladaj" placeholder="Hľadať okres…">' +
        '<div class="sp-ko-okresy" id="ko-okresy">' + okresy.map(function (o) {
          var n = (D.pokrytie || {})[o] || 0;
          return '<label data-okres="' + esc(o.toLowerCase()) + '"><input type="checkbox" value="' + esc(o) + '"' + (vybrane[o] ? " checked" : "") + "><span>" + esc(o) +
            (n ? " <small>" + n + " " + (n === 1 ? "kancelária" : n < 5 ? "kancelárie" : "kancelárií") + "</small>" : "") +
            (cenyOkr[o] && cenyOkr[o].length ? ' <small class="sp-ko-vl">' + esc(cenyOkr[o][0].c) + " €</small>" : "") + "</span></label>";
        }).join("") + "</div>" +
        '<p class="sp-pozn">Okres funguje len tam, kde ho má v nastavení aspoň jedna aktívna kancelária s odhadmi – inak žiadosť ide po starom maklérovi.</p></div>' +
      '<div class="sp-okresy"><span class="sp-okresy-l">Spoločná cena kontaktu s DPH – po koľkých hodinách koľko €</span><div class="sp-ko-ceny-blok"><div class="sp-ko-ceny" id="ko-ceny">' +
        (N.ceny || []).map(cenaRiadok).join("") + '</div><button type="button" class="btn ghost sp-okr-plus" data-cena-plus><b>+</b> Ďalšie zlacnenie</button></div>' +
        '<p class="sp-pozn">Platí vo všetkých okresoch, ktoré nemajú vlastné ceny. Prvá cena platí od 0 hodín. Keď žiadosť príde v noci (21:00 – 7:00), hodiny sa rátajú od 7:00.</p></div>' +
      '<div class="sp-okresy"><span class="sp-okresy-l">Ceny podľa okresu</span><div id="ko-okr-ceny"></div>' +
        '<div class="sp-akcie" style="margin:0"><button type="button" class="btn ghost" id="ko-median">Navrhnúť ceny podľa mediánu</button>' +
        '<span class="sp-pozn">Začiatočná cena = medián bytov €/m² ÷ 35 (40 – 150 €), zlacnenia v pomere spoločných cien. Prepíše vlastné ceny všetkých okresov.</span></div></div>' +
      '<div class="sp-ko-cisla">' +
        '<label class="field"><span>Záložnému maklérovi po (hodinách)</span><input id="ko-koniec" type="number" min="1" max="336" value="' + esc(N.koniec_h) + '"></label>' +
        '<label class="field"><span>Kontaktov zadarmo – len kontakty a skúšobná doba</span><input id="ko-zadarmo" type="number" min="0" max="20" value="' + esc(N.zadarmo) + '"></label>' +
        '<label class="field"><span>Reklamácia do (hodín)</span><input id="ko-rekl" type="number" min="1" max="336" value="' + esc(N.reklamacia_h) + '"></label>' +
        '<label class="field"><span>Záložný maklér</span><select id="ko-zaloha"><option value="">Hlavný správca</option>' +
          (D.zalohy || []).map(function (m) { return '<option value="' + m.id + '"' + (m.id === N.zaloha_makler ? " selected" : "") + ">" + esc(m.meno) + "</option>"; }).join("") + "</select></label>" +
      "</div>" +
      '<div class="sp-okresy"><span class="sp-okresy-l">Výhody pre zákazníkov Týpka</span>' +
        '<p class="sp-pozn" style="margin:0">Platí pre platiacich zákazníkov (a vlastné kancelárie) so skenerom alebo webom. Web = osobný web alebo Kancelária komplet. ' +
          'Účet len na kontakty a skúšobná doba výhody nemajú.</p>' +
        '<div class="sp-ko-cisla">' +
          vyhodaPole("ko-v-prednost", "Prednosť – vidia kontakt skôr o (minút)", VY.prednost_min, 1440) +
          vyhodaPole("ko-v-zl1", "Zľava – skener alebo web (%)", VY.zlava_jeden, 90) +
          vyhodaPole("ko-v-zl2", "Zľava – skener aj web (%)", VY.zlava_oba, 90) +
          vyhodaPole("ko-v-za1", "Zadarmo na začiatok – skener alebo web", VY.zadarmo_jeden, 50) +
          vyhodaPole("ko-v-za2", "Zadarmo na začiatok – skener aj web", VY.zadarmo_oba, 50) +
          vyhodaPole("ko-v-mes", "Každý mesiac zadarmo – skener aj web", VY.mesacne_oba, 10) +
        '</div><p class="sp-pozn">Zľava sa počíta z aktuálnej ceny okresu a zaokrúhľuje na celé eurá. Mesačný kontakt zadarmo sa do ďalšieho mesiaca neprenáša. ' +
        "Bez prednosti vidia ostatní kontakt až po tomto čase od začiatku ceny (v noci od 7:00).</p></div>" +
      '<div class="sp-akcie" style="margin:0"><button type="submit" class="btn primary">Uložiť nastavenie</button>' +
        (N.upravene ? '<span class="sp-pozn">Naposledy zmenené ' + cas(N.upravene) + "</span>" : "") + "</div>" +
      '<p class="sp-pozn">Zmena cien platí pre nové žiadosti – tie, ktoré už sú na predaji, dobehnú s pôvodnými cenami.</p></form>';

    // predané a pohyby
    if (predane.length) h += '<section class="sp-box"><h3>Prevzaté za 60 dní</h3><div class="sp-ko-zoz">' + predane.map(function (t) {
      return '<div class="sp-ko-r"><span class="sp-meno"><b>' + esc(t.nazov || "") + "</b><small>" + (t.ako === "zaloha" ? "Záložný maklér" : esc(t.kancelaria || "")) +
          (t.kto ? " · " + esc(t.kto) : "") + " · " + cas(t.predane) + (t.reklamacia ? " · reklamácia: " + (t.reklamacia === "caka" ? "čaká" : t.reklamacia === "uznana" ? "uznaná" : "zamietnutá") : "") + "</small></span>" +
        '<span class="sp-ko-akc"><b>' + (t.ako === "zaloha" ? "–" : t.zadarmo ? "zadarmo" : eur(t.predane_cena)) + "</b></span></div>";
    }).join("") + "</div></section>";
    if (D.pohyby.length) h += '<section class="sp-box"><h3>Pohyby kreditu</h3><div class="sp-pl-zoznam">' + D.pohyby.map(function (p) {
      var n = { dobitie: "Dobitie", nakup: "Prevzatý kontakt", vratenie: "Vrátené", oprava: "Oprava" }[p.druh] || p.druh;
      return '<div class="sp-pl"><span class="sp-pl-d">' + cas(p.vytvorene) + "</span><b>" + (p.zadarmo && !Number(p.suma) ? (p.druh === "vratenie" ? "+1 zadarmo" : "zadarmo") : (Number(p.suma) > 0 ? "+" : "") + eur(p.suma)) + "</b>" +
        "<span>" + esc(p.kancelaria || "") + " · " + n + (p.poznamka ? " · " + esc(p.poznamka) : "") + "</span><span>" + esc(p.kto || "") + "</span></div>";
    }).join("") + "</div></section>";

    $("#sp").innerHTML = h;
    var znova = function () { kontaktyPrehlad(); };
    $("#ko-hladaj").addEventListener("input", function () {
      var q = this.value.trim().toLowerCase();
      $("#ko-okresy").querySelectorAll("label").forEach(function (l) { l.hidden = q && l.dataset.okres.indexOf(q) < 0 && !l.querySelector("input").checked; });
    });
    // ceny: pridať / odobrať riadok (spoločné aj okresy)
    var precitajCeny = function (box) {
      return Array.from(box.querySelectorAll(".sp-ko-cena")).map(function (r) { return { h: r.querySelector("[name=h]").value.trim(), c: r.querySelector("[name=c]").value.trim() }; });
    };
    var spolocne = function () { return precitajCeny($("#ko-ceny")); };
    var cenyText = function (c) {
      return (c || []).map(function (x) { return x.c + " €" + (Number(x.h) ? " po " + x.h + " h" : ""); }).join(" → ");
    };
    // vlastné ceny z otvorených editorov okresov do cenyOkr (pred prekreslením aj pred uložením)
    var zberOkr = function () {
      $("#ko-okr-ceny").querySelectorAll("[data-okr]").forEach(function (b) {
        var box = b.querySelector(".sp-ko-ceny"); if (box) cenyOkr[b.dataset.okr] = precitajCeny(box);
      });
    };
    var vykresliOkrCeny = function () {
      var vyb = Array.from($("#ko-okresy").querySelectorAll("input:checked")).map(function (i) { return i.value; });
      $("#ko-okr-ceny").innerHTML = vyb.length ? vyb.map(function (o) {
        var vl = cenyOkr[o] && cenyOkr[o].length;
        return '<div class="sp-ko-okr" data-okr="' + esc(o) + '"><div class="sp-ko-okr-h"><b>' + esc(o) + "</b>" +
          (vl ? '<button type="button" class="btn ghost" data-okr-spolocne>Späť na spoločné ceny</button>'
              : '<span class="sp-pozn">spoločné ceny: ' + esc(cenyText(spolocne())) + '</span><button type="button" class="btn ghost" data-okr-vlastne>Nastaviť vlastné ceny</button>') + "</div>" +
          (vl ? '<div class="sp-ko-ceny-blok"><div class="sp-ko-ceny">' + cenyOkr[o].map(cenaRiadok).join("") + '</div><button type="button" class="btn ghost sp-okr-plus" data-cena-plus><b>+</b> Ďalšie zlacnenie</button></div>' : "") +
          "</div>";
      }).join("") : '<p class="sp-pozn">Najprv vyber okresy hore – pri každom potom môžeš nastaviť vlastné ceny.</p>';
    };
    vykresliOkrCeny();
    $("#ko-okresy").addEventListener("change", function () { zberOkr(); vykresliOkrCeny(); });
    var obnovSpolocne = function () {
      $("#ko-okr-ceny").querySelectorAll("[data-okr] .sp-pozn").forEach(function (p) { p.textContent = "spoločné ceny: " + cenyText(spolocne()); });
    };
    $("#ko-ceny").addEventListener("input", obnovSpolocne);
    $("#ko-nast").addEventListener("click", function (e) {
      var plus = e.target.closest("[data-cena-plus]"), x = e.target.closest("[data-cena-x]");
      var vl = e.target.closest("[data-okr-vlastne]"), sp = e.target.closest("[data-okr-spolocne]");
      if (plus) {
        var box = plus.closest(".sp-ko-ceny-blok").querySelector(".sp-ko-ceny"), rows = box.querySelectorAll(".sp-ko-cena"), last = rows[rows.length - 1];
        var h0 = last ? Number(last.querySelector("[name=h]").value) + 12 : 0, c0 = last ? Math.max(1, Math.round(Number(last.querySelector("[name=c]").value) / 2)) : 50;
        box.insertAdjacentHTML("beforeend", cenaRiadok({ h: h0, c: c0 }));
        obnovSpolocne();
      } else if (x) {
        var zoz = x.closest(".sp-ko-ceny");
        if (zoz.children.length > 1) x.closest(".sp-ko-cena").remove();
        obnovSpolocne();
      } else if (vl) {
        zberOkr(); cenyOkr[vl.closest("[data-okr]").dataset.okr] = spolocne(); vykresliOkrCeny();
      } else if (sp) {
        zberOkr(); delete cenyOkr[sp.closest("[data-okr]").dataset.okr]; vykresliOkrCeny();
      }
    });
    $("#ko-nast").addEventListener("submit", async function (e) {
      e.preventDefault();
      var p = {
        okresy: Array.from($("#ko-okresy").querySelectorAll("input:checked")).map(function (i) { return i.value; }),
        ceny: spolocne(),
        ceny_okresy: (zberOkr(), cenyOkr),
        koniec_h: $("#ko-koniec").value, zadarmo: $("#ko-zadarmo").value, reklamacia_h: $("#ko-rekl").value, zaloha_makler: $("#ko-zaloha").value,
        vyhody: { prednost_min: $("#ko-v-prednost").value.trim(), zlava_jeden: $("#ko-v-zl1").value.trim(), zlava_oba: $("#ko-v-zl2").value.trim(),
          zadarmo_jeden: $("#ko-v-za1").value.trim(), zadarmo_oba: $("#ko-v-za2").value.trim(), mesacne_oba: $("#ko-v-mes").value.trim() },
      };
      var btn = this.querySelector("[type=submit]"); btn.disabled = true;
      var x = await sb.rpc("kontakty_nastavit", { p: p });
      btn.disabled = false;
      if (x.error) return toast(chybaText(x.error), true);
      toast(p.okresy.length ? "Uložené – kontakty sa predávajú v " + p.okresy.length + " " + (p.okresy.length === 1 ? "okrese" : "okresoch") + "." : "Uložené – predaj kontaktov je vypnutý.");
      znova();
    });
    $("#ko-median").addEventListener("click", async function () {
      if (!confirm("Prepočítať vlastné ceny všetkých okresov podľa mediánu bytov? Neuložené zmeny v nastavení sa stratia.")) return;
      var x = await sb.rpc("kontakty_ceny_podla_medianu", { p_delitel: 35, p_prepisat: true });
      if (x.error) return toast(chybaText(x.error), true);
      toast("Ceny okresov sú prepočítané podľa mediánu."); znova();
    });
    $("#sp").querySelectorAll("[data-dobit]").forEach(function (b) {
      b.addEventListener("click", async function () {
        var suma = prompt("Koľko € pripísať kancelárii " + b.dataset.nazov + "? (s DPH; mínus = oprava)", "100");
        if (suma === null) return;
        suma = Number(String(suma).replace(",", ".").replace(/\s|€/g, ""));
        if (!suma) return toast("Zadaj sumu.", true);
        var pozn = prompt("Poznámka (napr. číslo faktúry alebo platby):", "") || "";
        var x = await sb.rpc("kontakty_dobit", { p_kancelaria: Number(b.dataset.dobit), p_suma: suma, p_poznamka: pozn });
        if (x.error) return toast(chybaText(x.error), true);
        toast("Kredit kancelárie je teraz " + eur(x.data) + "."); znova();
      });
    });
    $("#sp").querySelectorAll("[data-zaloha]").forEach(function (b) {
      b.addEventListener("click", async function () {
        if (!confirm("Dať kontakt hneď záložnému maklérovi? Z predaja zmizne a nikto zaň nezaplatí.")) return;
        var x = await sb.rpc("kontakt_odovzdat_zalohe", { p_id: Number(b.dataset.zaloha) });
        if (x.error) return toast(chybaText(x.error), true);
        toast("Kontakt dostal záložný maklér."); znova();
      });
    });
    $("#sp").querySelectorAll("[data-rekl-uznat],[data-rekl-zamietnut]").forEach(function (b) {
      b.addEventListener("click", async function () {
        var uznat = !!b.dataset.reklUznat, id = Number(b.dataset.reklUznat || b.dataset.reklZamietnut);
        var odp = prompt(uznat ? "Uznať reklamáciu – kancelárii sa vráti kredit (alebo kontakt zadarmo). Poznámka pre kanceláriu (nepovinné):" :
          "Prečo reklamáciu zamietaš? Kancelária uvidí tvoju odpoveď.", "");
        if (odp === null) return;
        var x = await sb.rpc("kontakt_reklamacia_vybav", { p_id: id, p_uznat: uznat, p_odpoved: odp });
        if (x.error) return toast(chybaText(x.error), true);
        toast(uznat ? "Reklamácia je uznaná – kredit sa vrátil." : "Reklamácia je zamietnutá."); znova();
      });
    });
  }
  function vyhodaPole(id, nazov, hodnota, max) {
    return '<label class="field"><span>' + nazov + '</span><input id="' + id + '" type="number" min="0" max="' + max + '" step="1" value="' + esc(hodnota == null ? "" : hodnota) + '"></label>';
  }
  function cenaRiadok(c) {
    return '<div class="sp-ko-cena"><label class="field"><span>Po hodinách</span><input name="h" type="number" min="0" max="336" step="1" value="' + esc(c.h) + '"></label>' +
      '<label class="field"><span>Cena (€)</span><input name="c" type="number" min="1" max="500" step="1" value="' + esc(c.c) + '"></label>' +
      '<button type="button" class="btn ghost sp-okr-x" data-cena-x aria-label="Odstrániť">×</button></div>';
  }

  // ---------------------------------------------------------------- preverené kancelárie a makléri (migrácia 178)
  // odznak Preverený maklér / Preverená kancelária na portáli Týpkove nehnuteľnosti; platí sa až po schválení
  var PV_STAV = {
    ziadost: "Nová žiadosť", preverovanie: "Preveruje sa", doplnit: "Treba doplniť", schvalene: "Schválené – čaká na platbu",
    aktivne: "Zaplatené – odznak platí", zamietnute: "Zamietnuté", odobrate: "Odznak odobratý",
  };
  // cena odznaku ročne s DPH – návrh (dokument Preverený maklér, 5. 12. 2026)
  var PV_CENA = { kancelaria: 149, makler: 79, makler_pod: 49 };
  // kontrolný zoznam: [kľúč, názov, základný bod (bez neho pečať nie je; ostatné sú plusové – ukážu sa ako výhody), pre koho (k = kancelária, m = maklér), ako overiť, maklér ho môže prevziať z kancelárie]
  var PV_KONTROLY = [
    ["totoznost", "Osobný videohovor", true, "km", "krátky videohovor s maklérom (pri kancelárii s konateľom) – bez dokladu totožnosti"],
    ["opravnenie", "Oprávnenie na realitnú činnosť", true, "km", "živnostenský alebo obchodný register; maklér aj cez kanceláriu, pre ktorú pracuje", true],
    ["kancelaria", "Potvrdenie od kancelárie", true, "m", "majiteľ kancelárie potvrdí, že pre ňu maklér pracuje (stačí e-mail); pri samostatnom maklérovi netýka sa"],
    ["goaml", "Registrácia v goAML", false, "km", "potvrdenie o registrácii kancelárie", true],
    ["prax", "Prax v obore", true, "km", "aspoň 2 roky (návrh); pri kancelárii na trhu"],
    ["obchody", "Uzavreté obchody", false, "km", "aspoň 5 za posledných 12 mesiacov (návrh), zmluvy so začiernenými údajmi klientov"],
    ["aml_skolenie", "AML školenie", false, "m", "certifikát nie starší ako 12 mesiacov"],
    ["recenzie", "Recenzie Google", false, "km", "priemer aspoň 4,5 z aspoň 10 recenzií (návrh), bez nafúknutých"],
    ["zalohy", "Zálohy kupujúcich", false, "km", "úschova u notára, v banke alebo na vyhradenom účte – nie v hotovosti do ruky", true],
    ["zmluvy", "Písomná zmluva a provízia", false, "km", "vzor zmluvy o sprostredkovaní s jasnou províziou", true],
    ["inzeraty", "Pravdivé inzeráty", true, "km", "skener: žiadne vymyslené ceny, neinzeruje ako súkromná osoba"],
    ["dopyt", "Skúšobný dopyt", true, "km", "otázka ako od klienta – odpoveď do 24 hodín"],
    ["skolenia", "Ďalšie školenia na Slovensku", false, "km", "RSc., akreditovaný kurz Realitný maklér a iné – overiť u toho, kto ich vydal"],
    ["clenstvo", "Členstvo v NARKS alebo Realitnej únii SR", false, "km", "overiť v zozname členov asociácie"],
    ["facebook", "Recenzie Facebook", false, "km", "priemer a počet recenzií"],
  ];
  var PV_VYSLEDKY = [["", "—"], ["ok", "Splnené"], ["nie", "Nesplnené"], ["na", "Netýka sa"]];
  // údaje (atribúty): [kľúč, názov, typ, pre koho, možnosti]
  var PV_UDAJE = [
    ["Prax a oprávnenie", [
      ["prax_od", "V realitách od roku", "rok", "km"],
      ["obchody_12m", "Uzavreté obchody za posledných 12 mesiacov", "cislo", "km"],
      ["pocet_maklerov", "Počet maklérov", "cislo", "k"],
      ["pohlavie", "Maklér alebo maklérka – podľa toho sa píše pečať a odporúčanie", "volba", "m", [["m", "Maklér", null], ["z", "Maklérka", null]]],
      ["opravnenie_druh", "Oprávnenie na realitnú činnosť – ukáže sa v pečati, keď je bod Oprávnenie splnený", "volba", "km", [
        ["", "Zatiaľ neuvedené", "Zatiaľ neuvedené"],
        ["zivnost", "Maklér má oprávnenie na viazanú živnosť: Sprostredkovanie predaja, prenájmu a kúpy nehnuteľností (realitná činnosť)",
                    "Kancelária má oprávnenie na viazanú živnosť: Sprostredkovanie predaja, prenájmu a kúpy nehnuteľností (realitná činnosť)"],
        ["kancelaria", "Viazanú živnosť vykonáva na základe zmluvy s realitnou kanceláriou", null],
        ["sro", "Spoločnosť s oprávnením na realitnú činnosť (obchodný register)", "Spoločnosť s oprávnením na realitnú činnosť (obchodný register)"]]],
      ["opravnenie", "Číslo v živnostenskom / obchodnom registri alebo odkaz", "text", "km"],
      ["goaml", "Registrácia v goAML", "datum", "km"],
      ["aml_skolenie", "Posledné AML školenie", "datum", "km"],
    ]],
    ["Školenia a členstvá", [
      ["rsc", "Titul RSc.", "ano", "m"],
      ["narks", "Člen NARKS", "ano", "km"],
      ["rusr", "Člen Realitnej únie SR", "ano", "km"],
      ["clenstva_ine", "Iné členstvá a ocenenia", "text", "km"],
      ["skolenia", "Školenia na Slovensku – jedno na riadok (názov – kto vydal – rok)", "dlhy", "km"],
    ]],
    ["Recenzie", [
      ["google_odkaz", "Google recenzie – odkaz", "url", "km"],
      ["google_hodnotenie", "Google – priemer (1 – 5)", "hodnotenie", "km"],
      ["google_pocet", "Google – počet recenzií", "cislo", "km"],
      ["fb_odkaz", "Facebook recenzie – odkaz", "url", "km"],
      ["fb_hodnotenie", "Facebook – priemer (1 – 5)", "hodnotenie", "km"],
      ["fb_pocet", "Facebook – počet recenzií", "cislo", "km"],
    ]],
    ["Služby a kancelária", [
      ["sluzby", "Čo zabezpečí", "zoznam", "km"],
      ["sluzby_ine", "Vlastné doplnenie – ďalšie služby, jedna na riadok", "dlhy", "km"],
      ["bez_kancelarie", "Pracuje bez kamennej kancelárie", "ano", "km"],
      ["web_vynimka", "Výnimka: na karte odkazovať aj na vlastný web mimo Týpka (z poľa Web v kontakte). Bez výnimky sa ukazuje len web z Týpka.", "ano", "m"],
      ["adresa_kancelarie", "Adresa kancelárie – ak ju nechá prázdnu, použije sa adresa preverenej kancelárie", "text", "m"],
    ]],
    ["Odporúčanie na portáli", [
      ["odporucanie", "Vlastný text odporúčania – ak necháš prázdne, bude tam predvolený", "dlhy", "km"],
    ]],
  ];
  // služby na výber (do udaje.sluzby sa ukladá priamo text, ktorý uvidia kupujúci)
  var PV_SLUZBY = ["Predaj nehnuteľností", "Prenájom nehnuteľností", "Výkup nehnuteľností", "Odhad ceny nehnuteľnosti", "Profesionálne fotografie",
    "3D virtuálne prehliadky", "Fotenie a točenie dronom", "Video prehliadka", "Home staging", "Právny servis a úschova peňazí", "Pomoc s hypotékou", "Energetický certifikát"];
  var PV_TEXT = { maklerka: "Túto maklérku Vám odporúčame na predaj alebo kúpu Vašej nehnuteľnosti. Urobí všetko pre to, aby všetko prebehlo podľa Vašich predstáv.",
                  makler: "Tohto makléra Vám odporúčame na predaj alebo kúpu Vašej nehnuteľnosti. Urobí všetko pre to, aby všetko prebehlo podľa Vašich predstáv.",
                  kancelaria: "Túto kanceláriu Vám odporúčame na predaj alebo kúpu Vašej nehnuteľnosti. Urobí všetko pre to, aby všetko prebehlo podľa Vašich predstáv." };
  S.pv = null;
  S.pvFilter = { druh: "", stav: "bezne", q: "" };

  async function nacitajPv() {
    var r = await Promise.all([
      sb.from("preverenia").select("*").order("nazov"),
      sb.from("preverenia_platby").select("*").order("datum", { ascending: false }),
      sb.rpc("preverenia_typek"),
      sb.rpc("preverenia_portal"),
    ]);
    r.forEach(function (x) { if (x.error) throw x.error; });
    var od = await sb.rpc("preverenia_odpoved");
    S.pvOdpoved = od.error ? null : od.data;
    S.pv = { zoz: r[0].data || [], platby: r[1].data || [], typek: r[2].data || { kancelarie: [], makleri: [] }, portal: r[3].data === true };
  }
  function pvPre(druh) { return druh === "kancelaria" ? "k" : "m"; }
  function pvKontroly(p) { return PV_KONTROLY.filter(function (k) { return k[3].indexOf(pvPre(p.druh)) >= 0; }); }
  // povinné body: koľko je hotových (splnené alebo netýka sa) a koľko nesplnených
  function pvBody(p) {
    var k = p.kontroly || {}, pov = pvKontroly(p).filter(function (x) { return x[2]; });
    var hotove = pov.filter(function (x) { return k[x[0]] && (k[x[0]].s === "ok" || k[x[0]].s === "na"); }).length;
    var zle = pov.filter(function (x) { return k[x[0]] && k[x[0]].s === "nie"; }).length;
    return { hotove: hotove, spolu: pov.length, zle: zle };
  }
  function pvPlatne(p) { return p.stav === "aktivne" && p.platne_do && rozdielDni(p.platne_do) >= 0; }
  function stavPv(p) {
    if (p.stav === "aktivne") {
      if (!p.platne_do || rozdielDni(p.platne_do) < 0) return { t: "Po platnosti od " + dat(plusDni(p.platne_do, 1)), c: "zly", poradie: 1, pozor: true };
      var d = rozdielDni(p.platne_do);
      if (d <= 30) return { t: d === 0 ? "Platí – končí dnes" : "Platí – končí o " + dni(d), c: "pozor", poradie: 2, pozor: true };
      return { t: "Platí do " + dat(p.platne_do), c: "dobry", poradie: 6 };
    }
    return {
      ziadost: { t: PV_STAV.ziadost, c: "info", poradie: 0, pozor: true }, preverovanie: { t: PV_STAV.preverovanie, c: "info", poradie: 3 },
      doplnit: { t: PV_STAV.doplnit, c: "pozor", poradie: 4 }, schvalene: { t: PV_STAV.schvalene, c: "pozor", poradie: 2, pozor: true },
      zamietnute: { t: PV_STAV.zamietnute, c: "sivy", poradie: 8 }, odobrate: { t: PV_STAV.odobrate, c: "zly", poradie: 7 },
    }[p.stav] || { t: p.stav, c: "sivy", poradie: 9 };
  }
  function pvUhradene(id) { return S.pv.platby.filter(function (x) { return x.preverenie_id === id; }).reduce(function (s, x) { return s + Number(x.suma); }, 0); }
  function pvNadradena(p) { return p.nadradena_id ? S.pv.zoz.find(function (x) { return x.id === p.nadradena_id; }) : null; }
  function pvKancelariaText(p) { var n = pvNadradena(p); return n ? n.nazov : p.kancelaria_text ? p.kancelaria_text : "samostatný maklér"; }
  function pvPrejde(p) {
    var f = S.pvFilter, q = f.q.trim().toLowerCase();
    if (f.stav === "bezne" && (p.stav === "zamietnute" || p.stav === "odobrate")) return false;
    if (f.stav === "kontrola" && ["ziadost", "preverovanie", "doplnit"].indexOf(p.stav) < 0) return false;
    if (f.stav === "platba" && p.stav !== "schvalene") return false;
    if (f.stav === "platne" && !pvPlatne(p)) return false;
    if (f.stav === "konci" && !(pvPlatne(p) && rozdielDni(p.platne_do) <= 30)) return false;
    if (f.stav === "po" && !(p.stav === "aktivne" && !pvPlatne(p))) return false;
    if ((f.stav === "zamietnute" || f.stav === "odobrate") && p.stav !== f.stav) return false;
    if (q && [p.nazov, p.ico, p.kontakt_meno, p.email, p.telefon, p.oblast, pvKancelariaText(p)].join(" ").toLowerCase().indexOf(q) < 0) return false;
    return true;
  }

  // ---- samostatná karta „Čaká na kontrolu“: žiadosti, rozpracované preverenia a schválené bez platby
  var PV_CAKA = [["ziadost", "Nové žiadosti", "Ešte neotvorené. Klikni na riadok, pozri údaje a začni preverovanie alebo žiadosť zamietni."],
    ["preverovanie", "Preveruje sa", "Rozpracované – doplň kontrolný zoznam a schváľ."],
    ["doplnit", "Čaká na doplnenie podkladov", "Maklér alebo kancelária má niečo dodať."],
    ["schvalene", "Schválené – čaká na platbu", "Po zapísaní platby sa pečať zapne."]];
  function pvCakaPocet() { return S.pv ? S.pv.zoz.filter(function (p) { return ["ziadost", "preverovanie", "doplnit"].indexOf(p.stav) >= 0; }).length : 0; }
  function pvPocetKontroly() {
    var napln = function () { document.querySelectorAll("[data-kontrola-pocet]").forEach(function (b) { var n = pvCakaPocet(); b.textContent = n; b.hidden = !n; }); };
    if (S.pv) return napln();
    if (S.pvNacitavam) return;
    S.pvNacitavam = true;
    nacitajPv().then(napln, function () {}).then(function () { S.pvNacitavam = false; });
  }
  async function pvKontrola() {
    $("#sp").innerHTML = zalozky("kt") + '<div class="boot">Načítavam…</div>';
    try { await nacitajPv(); } catch (e) { $("#sp").innerHTML = zalozky("kt") + '<p class="sp-nic">Preverenia sa nepodarilo načítať: ' + esc(chybaText(e)) + "</p>"; return; }
    var hlava = '<div class="sp-riadok sp-pv sp-th" role="row"><span>Kancelária / maklér</span><span>Stav</span><span>Základné body</span><span>Platné do</span><span class="r">Ročne</span></div>';
    var skupiny = PV_CAKA.map(function (g) {
      var z = S.pv.zoz.filter(function (p) { return p.stav === g[0]; }).sort(function (a, b) { return String(a.vytvorene).localeCompare(String(b.vytvorene)); });
      if (!z.length) return "";
      return '<section class="pv-caka" data-caka="' + g[0] + '"><div class="pv-h"><h3>' + esc(g[1]) + ' <small class="pv-caka-n">' + z.length + '</small></h3><span class="pv-sum">' + esc(g[2]) + "</span></div>" +
        '<div class="sp-tab" role="table">' + hlava + z.map(function (p) {
          var tl = g[0] === "ziadost" ? '<button type="button" class="btn primary" data-pvq="preverovanie|' + p.id + '">Začať preverovanie</button><button type="button" class="btn ghost danger" data-pvq="zamietnute|' + p.id + '">Zamietnuť</button>'
            : g[0] === "preverovanie" ? '<a class="btn" href="#prev/' + p.id + '">Pokračovať v kontrole</a>'
            : g[0] === "doplnit" ? '<button type="button" class="btn" data-pvq="preverovanie|' + p.id + '">Podklady sú doplnené</button>'
            : '<a class="btn primary" href="#prev/' + p.id + '">Zapísať platbu</a>';
          var kont = [p.telefon, p.email].filter(Boolean).join(" · ");
          return pvRiadok(p) + '<div class="pv-caka-akcie" role="row"><span class="pv-sum">žiadosť od ' + dat(p.vytvorene) + (kont ? " · " + esc(kont) : "") + (p.zdroj ? " · " + esc(p.zdroj) : "") + "</span><span>" + tl + "</span></div>";
        }).join("") + "</div></section>";
    }).join("");
    $("#sp").innerHTML = zalozky("kt") +
      '<div class="sp-uvod"><div><h1>Čaká na kontrolu</h1><p>Všetko, čo pri prevereniach čaká na teba. Kliknutím na riadok otvoríš preverenie.</p></div>' +
        '<span class="sp-novy-tl"><a class="btn" href="#preverenia">Všetky preverenia</a></span></div>' +
      (skupiny || '<div class="sp-prazdne"><img src="typek-postava.png" alt="" width="110" height="124"><h3>Nič nečaká na kontrolu</h3><p>Nové žiadosti z portálu sa ukážu tu a príde ti aj pripomienka.</p></div>');
    $("#sp").querySelectorAll("[data-pvq]").forEach(function (b) {
      b.addEventListener("click", async function () {
        var x = b.dataset.pvq.split("|"), zmena = { stav: x[0] };
        if (x[0] === "zamietnute") { var d = prompt("Prečo zamietnuť? (uloží sa do histórie)", ""); if (d == null) return; zmena.dovod = d.trim() || null; }
        b.disabled = true;
        var r = await sb.from("preverenia").update(zmena).eq("id", Number(x[1]));
        if (r.error) { b.disabled = false; return toast(chybaText(r.error), true); }
        toast(x[0] === "zamietnute" ? "Žiadosť je zamietnutá." : "Preveruje sa.");
        pvKontrola();
      });
    });
  }
  async function pvPrehlad() {
    $("#sp").innerHTML = zalozky("pv") + '<div class="boot">Načítavam preverenia…</div>';
    try { await nacitajPv(); } catch (e) { $("#sp").innerHTML = zalozky("pv") + '<p class="sp-nic">Preverenia sa nepodarilo načítať: ' + esc(chybaText(e)) + "</p>"; return; }
    pvKresli();
  }
  function pvKresli() {
    var z = S.pv.zoz;
    var platne = z.filter(pvPlatne), kontrola = z.filter(function (p) { return ["ziadost", "preverovanie", "doplnit"].indexOf(p.stav) >= 0; });
    var platba = z.filter(function (p) { return p.stav === "schvalene"; });
    var konci = platne.filter(function (p) { return rozdielDni(p.platne_do) <= 30; });
    var naPortali = platne.filter(function (p) { return p.druh === "kancelaria" ? p.kancelaria_id : p.makler_id; }).length;
    var spolu = S.pv.platby.reduce(function (s, x) { return s + Number(x.suma); }, 0);
    var nove = z.filter(function (p) { return p.stav === "ziadost"; }).length;
    $("#sp").innerHTML = zalozky("pv") +
      '<div class="sp-uvod"><div><h1>Preverené kancelárie a makléri</h1><p>Odznak a pečať Overená kancelária a Overený maklér na portáli Týpkove nehnuteľnosti. Platí sa až po schválení.</p></div>' +
        '<span class="sp-novy-tl"><a class="btn" href="#prev-novy">+ Samostatný maklér</a><a class="btn primary sp-novy" href="#prev-nova">+ Kancelária</a></span></div>' +
      '<section class="sp-box pv-portal' + (S.pv.portal ? " zap" : "") + '"><div><h3>Odznaky na portáli: ' + (S.pv.portal ? "zapnuté" : "vypnuté") + "</h3>" +
        '<p class="sp-pozn">' + (S.pv.portal ? "Kupujúci vidia odznak pri " + naPortali + " " + (naPortali === 1 ? "platnom preverení" : "platných prevereniach") + " prepojených s účtom v Týpkovi." :
          "Kupujúci odznaky zatiaľ nevidia. Zapni ich, keď bude na portáli viac kancelárií.") + "</p></div>" +
        '<button type="button" class="btn' + (S.pv.portal ? "" : " primary") + '" id="pv-portal">' + (S.pv.portal ? "Vypnúť odznaky" : "Zapnúť odznaky na portáli") + "</button></section>" +
      (S.pvOdpoved ? '<details class="sp-box pv-odpoved" id="pv-odpoved"><summary><b>Automatická odpoveď na žiadosť o overenie:</b> ' + (S.pvOdpoved.zapnuta ? "zapnutá" : "vypnutá") + " – upraviť text</summary>" +
        '<p class="sp-pozn">Tento e-mail dostane každý, kto pošle žiadosť cez formulár na portáli a uvedie e-mail. Namiesto {meno} sa doplní meno alebo názov zo žiadosti. Prázdny riadok oddeľuje odseky.</p>' +
        '<label class="chk pv-chk"><input type="checkbox" id="pvo-zap"' + (S.pvOdpoved.zapnuta ? " checked" : "") + "> Posielať automatickú odpoveď</label>" +
        '<label class="field"><span>Predmet e-mailu</span><input id="pvo-predmet" maxlength="150" value="' + esc(S.pvOdpoved.predmet) + '"></label>' +
        '<label class="field"><span>Text e-mailu (aj s cenou a tým, čo si má žiadateľ pripraviť)</span><textarea id="pvo-text" rows="14" maxlength="6000">' + esc(S.pvOdpoved.text) + "</textarea></label>" +
        '<div class="sp-uloz"><button type="button" class="btn primary" id="pvo-uloz">Uložiť odpoveď</button></div></details>' : "") +
      '<div class="sp-dlazdice">' +
        pvDl("platne", dlazdica("Platné odznaky", platne.length, "prepojené s Týpkom: " + naPortali)) +
        pvDl("#kontrola", dlazdica("Na kontrole", kontrola.length, nove ? nove + " " + (nove === 1 ? "nová žiadosť" : nove < 5 ? "nové žiadosti" : "nových žiadostí") : "nové, preverujú sa, doplniť", nove ? "pozor" : "")) +
        pvDl("platba", dlazdica("Čaká na platbu", platba.length, "schválené, ešte nezaplatené", platba.length ? "pozor" : "")) +
        pvDl("konci", dlazdica("Končí do 30 dní", konci.length, "treba obnoviť", konci.length ? "pozor" : "")) +
        dlazdica("Uhradené spolu", eur(spolu), "za odznaky od začiatku") +
      "</div>" +
      '<div class="sp-filtre"><input type="search" id="pv-q" placeholder="Hľadať meno, kanceláriu, IČO, kontakt…" value="' + esc(S.pvFilter.q) + '">' +
        '<select id="pv-stav"><option value="bezne">Všetky okrem zamietnutých a odobratých</option><option value="kontrola">Na kontrole</option>' +
          '<option value="platba">Čaká na platbu</option><option value="platne">Platné odznaky</option><option value="konci">Končí do 30 dní</option>' +
          '<option value="po">Po platnosti</option><option value="zamietnute">Zamietnuté</option><option value="odobrate">Odobraté</option><option value="">Úplne všetky</option></select></div>' +
      '<div class="sp-prepinace"><div class="sp-filt" role="group" aria-label="Zobraziť"><span class="sp-filt-n">Zobraziť</span>' +
        [["", "Všetko"], ["kancelaria", "Kancelárie"], ["makler", "Makléri"]].map(function (o) {
          var akt = S.pvFilter.druh === o[0], poc = z.filter(function (p) { return (!o[0] || p.druh === o[0]) && pvPrejde(p); }).length;
          return '<button type="button" data-pvd="' + o[0] + '" aria-pressed="' + akt + '"' + (akt ? ' class="akt"' : "") + ">" + o[1] + " <small>" + poc + "</small></button>";
        }).join("") + "</div></div>" +
      '<div id="pv-zoznam"></div>';
    $("#pv-stav").value = S.pvFilter.stav;
    if ($("#pvo-uloz")) $("#pvo-uloz").addEventListener("click", async function () {
      this.disabled = true;
      var r = await sb.rpc("preverenia_odpoved_nastav", { p_zapnuta: $("#pvo-zap").checked, p_predmet: $("#pvo-predmet").value, p_text: $("#pvo-text").value });
      this.disabled = false;
      if (r.error) return toast(chybaText(r.error), true);
      S.pvOdpoved = r.data; toast("Automatická odpoveď je uložená."); pvKresli();
    });
    $("#sp").querySelectorAll("[data-pv-dl]").forEach(function (b) { b.onclick = function () { S.pvFilter.stav = b.dataset.pvDl; S.pvFilter.druh = ""; pvKresli(); var zz = $("#pv-zoznam"); if (zz) zz.scrollIntoView({ behavior: "smooth", block: "start" }); }; });
    $("#pv-q").addEventListener("input", function (e) { S.pvFilter.q = e.target.value; pvZoznam(); });
    $("#pv-stav").addEventListener("change", function (e) { S.pvFilter.stav = e.target.value; pvKresli(); });
    $("#sp").querySelectorAll("[data-pvd]").forEach(function (b) { b.onclick = function () { S.pvFilter.druh = b.dataset.pvd; pvKresli(); }; });
    $("#pv-portal").addEventListener("click", async function () {
      var zap = !S.pv.portal;
      if (zap && !confirm("Zapnúť odznaky na portáli Týpkove nehnuteľnosti?\n\nKupujúci uvidia odznak pri všetkých platných prevereniach prepojených s účtom v Týpkovi.")) return;
      this.disabled = true;
      var r = await sb.rpc("preverenia_portal_nastav", { p_zapnute: zap });
      if (r.error) { this.disabled = false; return toast(chybaText(r.error), true); }
      S.pv.portal = r.data === true; toast(zap ? "Odznaky sú na portáli zapnuté." : "Odznaky sú na portáli vypnuté."); pvKresli();
    });
    pvZoznam();
  }
  // dlaždica, ktorá sa dá odkliknúť: odkaz (#kontrola) alebo filter zoznamu
  function pvDl(ciel, html) {
    return ciel.charAt(0) === "#" ? '<a class="sp-dl-klik" href="' + ciel + '">' + html + "</a>" : '<button type="button" class="sp-dl-klik" data-pv-dl="' + ciel + '">' + html + "</button>";
  }
  function pvRiadok(p, pod) {
    var st = stavPv(p), b = pvBody(p), pct = b.spolu ? Math.round(100 * b.hotove / b.spolu) : 0;
    var typekOk = p.druh === "kancelaria" ? p.kancelaria_id : p.makler_id;
    var pod_t = p.druh === "kancelaria" ? "Kancelária" + (function () { var n = S.pv.zoz.filter(function (x) { return x.nadradena_id === p.id; }).length; return n ? " · " + n + " " + (n === 1 ? "maklér" : n < 5 ? "makléri" : "maklérov") : ""; })()
      : "Maklér · " + pvKancelariaText(p);
    return '<a class="sp-riadok sp-pv' + (pod ? " pv-pod" : "") + (st.pozor ? " pv-pozor" : "") + '" role="row" href="#prev/' + p.id + '">' +
      '<span class="sp-meno"><b>' + esc(p.nazov) + "</b><small>" + esc(pod_t) + (typekOk ? " · v Týpkovi" : "") + "</small></span>" +
      '<span data-n="Stav"><i class="sp-stav ' + st.c + '">' + esc(st.t) + "</i></span>" +
      '<span data-n="Základné body" class="pv-body-b"><span class="pv-pruh' + (b.zle ? " zle" : "") + '"><i style="width:' + pct + '%"></i></span><small>' + b.hotove + " z " + b.spolu + (b.zle ? " · " + b.zle + " nesplnené" : "") + "</small></span>" +
      '<span data-n="Platné do">' + dat(p.platne_do) + "</span>" +
      '<span data-n="Ročne" class="r">' + eur(p.cena) + "</span></a>";
  }
  function pvZoradit(a, b) { return stavPv(a).poradie - stavPv(b).poradie || a.nazov.localeCompare(b.nazov, "sk"); }
  function pvZoznam() {
    var z = S.pv.zoz, f = S.pvFilter, el = $("#pv-zoznam");
    if (!z.length) {
      el.innerHTML = '<div class="sp-prazdne"><img src="typek-postava.png" alt="" width="110" height="124"><h3>Zatiaľ žiadne preverenia</h3>' +
        "<p>Keď kancelária alebo maklér požiada o odznak, zapíš ho sem. Odškrtáš kontrolný zoznam, schváliš a po platbe sa odznak zapne.</p>" +
        '<span class="sp-novy-tl"><a class="btn" href="#prev-novy">+ Samostatný maklér</a><a class="btn primary" href="#prev-nova">+ Kancelária</a></span></div>';
      return;
    }
    var hlava = '<div class="sp-riadok sp-pv sp-th" role="row"><span>Kancelária / maklér</span><span>Stav</span><span>Základné body</span><span>Platné do</span><span class="r">Ročne</span></div>';
    var h = "";
    if (f.druh === "makler") {
      h = z.filter(function (p) { return p.druh === "makler" && pvPrejde(p); }).sort(pvZoradit).map(function (p) { return pvRiadok(p); }).join("");
    } else {
      z.filter(function (p) { return p.druh === "kancelaria"; }).sort(pvZoradit).forEach(function (k) {
        var deti = f.druh === "kancelaria" ? [] : z.filter(function (p) { return p.nadradena_id === k.id && pvPrejde(p); }).sort(pvZoradit);
        if (!pvPrejde(k) && !deti.length) return;
        h += pvRiadok(k) + deti.map(function (p) { return pvRiadok(p, true); }).join("");
      });
      if (!f.druh) {
        var sam = z.filter(function (p) { return p.druh === "makler" && !p.nadradena_id && pvPrejde(p); }).sort(pvZoradit);
        if (sam.length) h += '<div class="sp-riadok pv-skupina" role="row"><span>Samostatní makléri a makléri kancelárií mimo zoznamu</span></div>' + sam.map(function (p) { return pvRiadok(p); }).join("");
      }
    }
    el.innerHTML = h ? '<div class="sp-tab" role="table">' + hlava + h + "</div>" : '<p class="sp-nic">Tomuto filtru nezodpovedá žiadne preverenie.</p>';
  }

  // návrh výsledku podľa vyplnených údajov (len pomôcka – rozhoduje hlavný správca)
  function pvNavrhHtml(nav) {
    return '<small class="pvk-navrh' + (nav ? (nav.ok ? " ok" : " nie") : "") + '"' + (nav ? "" : " hidden") + ">" + (nav ? (nav.ok ? "✓ " : "✗ ") + "Podľa údajov: " + esc(nav.t) : "") + "</small>";
  }
  // pomôcky „Podľa údajov“ sa prepočítajú hneď, ako sa zmenia údaje
  function pvNavrhObnov(druh) {
    var u = pvUdajeZFormu(druh).u, nadr = $("#pv-nadr"), ktext = $("#pv-ktext");
    var sam = !!nadr && !nadr.value && !(ktext && ktext.value.trim());
    document.querySelectorAll("[data-pvk]").forEach(function (row) {
      var el = row.querySelector(".pvk-navrh"); if (el) el.outerHTML = pvNavrhHtml(pvNavrh(row.dataset.pvk, u, sam));
    });
  }
  function pvNavrh(kluc, u, samostatny) {
    var rok = new Date().getFullYear(), n;
    if (kluc === "kancelaria") return samostatny ? { ok: true, t: "samostatný maklér – netýka sa" } : null;
    if (kluc === "prax" && u.prax_od) { n = rok - Number(u.prax_od); return { ok: n >= 2, t: n + " " + (n === 1 ? "rok" : n < 5 && n > 1 ? "roky" : "rokov") + " v realitách / na trhu" }; }
    if (kluc === "obchody" && u.obchody_12m != null) { n = Number(u.obchody_12m); return { ok: n >= 5, t: n + " obchodov za 12 mesiacov" }; }
    if (kluc === "recenzie" && u.google_hodnotenie) {
      return { ok: Number(u.google_hodnotenie) >= 4.5 && Number(u.google_pocet || 0) >= 10, t: "Google " + String(u.google_hodnotenie).replace(".", ",") + " z " + (u.google_pocet || 0) + " recenzií" };
    }
    if (kluc === "aml_skolenie" && u.aml_skolenie) { n = rozdielDni(u.aml_skolenie); return { ok: n >= -365, t: "školenie " + dat(u.aml_skolenie) }; }
    if (kluc === "goaml" && u.goaml) return { ok: true, t: "registrácia " + dat(u.goaml) };
    if (kluc === "opravnenie" && (u.opravnenie || u.opravnenie_druh)) return { ok: true, t: [{ zivnost: "viazaná živnosť – realitná činnosť", sro: "obchodný register", kancelaria: "na základe zmluvy s realitnou kanceláriou" }[u.opravnenie_druh], u.opravnenie].filter(Boolean).join(" · ") };
    if (kluc === "skolenia" && (u.rsc || u.skolenia)) return { ok: true, t: [u.rsc ? "RSc." : "", u.skolenia ? String(u.skolenia).split("\n").filter(Boolean).length + " školení" : ""].filter(Boolean).join(", ") };
    if (kluc === "clenstvo" && (u.narks || u.rusr)) return { ok: true, t: [u.narks ? "NARKS" : "", u.rusr ? "Realitná únia SR" : ""].filter(Boolean).join(", ") };
    if (kluc === "facebook" && u.fb_hodnotenie) return { ok: Number(u.fb_hodnotenie) >= 4.5, t: "Facebook " + String(u.fb_hodnotenie).replace(".", ",") + " z " + (u.fb_pocet || 0) };
    return null;
  }
  function pvPole(f, druh, u) {
    var k = f[0], v = u[k], id = "pvu-" + k, n = k === "prax_od" && druh === "kancelaria" ? "Na trhu od roku" : f[1];
    if (f[2] === "ano") return '<label class="chk pv-chk"><input type="checkbox" id="' + id + '"' + (v ? " checked" : "") + ">" + esc(n) + "</label>";
    if (f[2] === "volba") {
      return '<fieldset class="pv-zoznam pv-volba" id="' + id + '"><legend>' + esc(n) + "</legend>" + f[4].filter(function (o) { return druh === "kancelaria" ? o[2] : o[1]; }).map(function (o) {
        return '<label class="chk pv-chk"><input type="radio" name="' + id + '" value="' + o[0] + '"' + ((v || "") === o[0] ? " checked" : "") + ">" + esc(druh === "kancelaria" ? o[2] : o[1]) + "</label>";
      }).join("") + "</fieldset>";
    }
    if (f[2] === "zoznam") {
      var zv = Array.isArray(v) ? v : [], ine = zv.filter(function (x) { return PV_SLUZBY.indexOf(x) < 0; });
      return '<fieldset class="pv-zoznam" id="' + id + '"><legend>' + esc(n) + '</legend><div class="sp-moduly">' + PV_SLUZBY.concat(ine).map(function (o) {
        return '<label class="chk pv-chk"><input type="checkbox" data-pvz="' + k + '" value="' + esc(o) + '"' + (zv.indexOf(o) >= 0 ? " checked" : "") + ">" + esc(o) + "</label>";
      }).join("") + "</div></fieldset>";
    }
    if (f[2] === "vyber") return '<label class="field"><span>' + esc(n) + '</span><select id="' + id + '">' + f[4].map(function (o) { return '<option value="' + o[0] + '"' + (v === o[0] ? " selected" : "") + ">" + esc(o[1]) + "</option>"; }).join("") + "</select></label>";
    if (f[2] === "dlhy") return '<label class="field pv-dlhe"><span>' + esc(n) + '</span><textarea id="' + id + '" rows="3" maxlength="' + (k === "odporucanie" ? 300 : 3000) + '"' +
      (k === "odporucanie" ? ' placeholder="' + esc(PV_TEXT[druh]) + '"' : "") + ">" + esc(v || "") + "</textarea></label>";
    var typ = { rok: "number", cislo: "number", datum: "date", url: "url" }[f[2]] || "text";
    var extra = { rok: ' min="1950" max="' + new Date().getFullYear() + '" step="1" inputmode="numeric"', cislo: ' min="0" step="1" inputmode="numeric"', hodnotenie: ' inputmode="decimal" maxlength="4" placeholder="napr. 4,8"', url: ' placeholder="https://"', text: ' maxlength="300"' }[f[2]] || "";
    return pole(id, esc(n), f[2] === "hodnotenie" && v != null ? String(v).replace(".", ",") : v, typ, extra);
  }
  function pvUdajeZFormu(druh) {
    var u = {}, chyba = null;
    PV_UDAJE.forEach(function (g) {
      g[1].forEach(function (f) {
        if (f[3].indexOf(pvPre(druh)) < 0) return;
        var el = $("#pvu-" + f[0]); if (!el) return;
        if (f[2] === "ano") { if (el.checked) u[f[0]] = true; return; }
        if (f[2] === "volba") {
          var zv = el.querySelector("input:checked"); if (zv && zv.value) u[f[0]] = zv.value; return;
        }
        if (f[2] === "zoznam") {
          var vyb = Array.prototype.map.call(el.querySelectorAll('input[data-pvz]:checked'), function (x) { return x.value; });
          if (vyb.length) u[f[0]] = vyb; return;
        }
        var v = el.value.trim(); if (v === "") return;
        if (f[2] === "rok" || f[2] === "cislo") {
          var c = parseInt(v, 10);
          if (isNaN(c) || c < 0 || (f[2] === "rok" && (c < 1950 || c > new Date().getFullYear()))) { chyba = chyba || [el, "Skontroluj pole „" + f[1] + "“."]; return; }
          u[f[0]] = c; return;
        }
        if (f[2] === "hodnotenie") {
          var h = Number(v.replace(",", "."));
          if (!(h >= 1 && h <= 5)) { chyba = chyba || [el, "Priemer hodnotenia musí byť od 1 do 5."]; return; }
          u[f[0]] = Math.round(h * 10) / 10; return;
        }
        if (f[2] === "url" && !/^https?:\/\//i.test(v)) { chyba = chyba || [el, "Odkaz musí začínať https://"]; return; }
        u[f[0]] = v;
      });
    });
    return { u: u, chyba: chyba };
  }
  function pvKontrolyZFormu(p) {
    var stare = p.kontroly || {}, k = {};
    document.querySelectorAll("[data-pvk]").forEach(function (row) {
      var kl = row.dataset.pvk, s = (row.querySelector('input[type="radio"]:checked') || {}).value || "", pz = row.querySelector(".pvk-pozn").value.trim();
      if (!s && !pz) return;
      var x = { s: s }; if (pz) x.p = pz.slice(0, 500);
      x.d = stare[kl] && stare[kl].s === s && stare[kl].d ? stare[kl].d : dnes();
      k[kl] = x;
    });
    return k;
  }
  function pvKontrolyHtml(p) {
    var k = p.kontroly || {}, u = p.udaje || {}, n = pvNadradena(p);
    var prevziat = p.druh === "makler" && n && PV_KONTROLY.some(function (x) { return x[5] && (n.kontroly || {})[x[0]] && n.kontroly[x[0]].s === "ok"; });
    var riadok = function (x) {
      var v = k[x[0]] || {}, nav = pvNavrh(x[0], u, !p.nadradena_id && !p.kancelaria_text);
      return '<div class="pvk' + (v.s ? " pvk-" + v.s : "") + '" data-pvk="' + x[0] + '">' +
        '<div class="pvk-tx"><b>' + esc(x[1]) + (x[2] ? "" : ' <em class="pvk-bonus">plus</em>') + "</b><small>" + esc(x[4]) + "</small>" +
          pvNavrhHtml(nav) +
          (v.s && v.d ? '<small class="pvk-kedy">' + (v.s === "ok" ? "Splnené" : v.s === "nie" ? "Nesplnené" : "Netýka sa") + " · " + dat(v.d) + "</small>" : "") + "</div>" +
        '<div class="sp-seg pvk-seg" role="radiogroup" aria-label="' + esc(x[1]) + '">' + PV_VYSLEDKY.map(function (o) {
          return '<label><input type="radio" name="pvk-' + x[0] + '" value="' + o[0] + '"' + ((v.s || "") === o[0] ? " checked" : "") + "><span>" + o[1] + "</span></label>";
        }).join("") + "</div>" +
        '<input class="pvk-pozn" type="text" maxlength="500" placeholder="Poznámka (napr. čo si overil a kde)" aria-label="Poznámka – ' + esc(x[1]) + '" value="' + esc(v.p || "") + '"></div>';
    };
    var zoz = pvKontroly(p), b = pvBody(p);
    return '<section class="sp-box pv-kontroly"><div class="pv-h"><h3>Kontrolný zoznam</h3><span class="pv-sum" id="pv-sum">Základné body: <b>' + b.hotove + " z " + b.spolu + "</b>" + (b.zle ? " · " + b.zle + " nesplnené" : "") + "</span></div>" +
      '<p class="sp-pozn">Pečať sa dá schváliť, keď sú splnené všetky základné body (alebo sa netýkajú). Plusové body nie sú podmienkou – čo je splnené, ukáže sa na portáli ako výhoda. Maklér overenej kancelárie preberá jej recenzie Google, goAML, zálohy a zmluvu automaticky. „Podľa údajov“ je len pomôcka z vyplnených údajov.</p>' +
      (prevziat ? '<div><button type="button" class="btn" id="pv-prevziat">Prevziať splnené body kancelárie ' + esc(n.nazov) + "</button></div>" : "") +
      zoz.filter(function (x) { return x[2]; }).map(riadok).join("") +
      '<h4 class="pv-podnadpis">Plusové body</h4>' + zoz.filter(function (x) { return !x[2]; }).map(riadok).join("") + "</section>";
  }
  function pvTypekHtml(p) {
    var t = S.pv.typek, kanc = p.druh === "kancelaria";
    var obsadene = S.pv.zoz.filter(function (x) { return x.id !== p.id; }).map(function (x) { return kanc ? x.kancelaria_id : x.makler_id; }).filter(Boolean);
    var knazov = {}; (t.kancelarie || []).forEach(function (k) { knazov[k.id] = k.nazov; });
    var moznosti = kanc
      ? (t.kancelarie || []).map(function (k) { return [k.id, k.nazov + (k.typ === "makler" ? " (samostatný maklér)" : "") + (k.aktivna ? "" : " – neaktívna")]; })
      : (t.makleri || []).map(function (m) { return [m.id, m.meno + " – " + (knazov[m.kancelaria_id] || "kancelária " + m.kancelaria_id) + (m.aktivny ? "" : " (neaktívny)")]; });
    var akt = kanc ? p.kancelaria_id : p.makler_id;
    return '<section class="sp-box"><h3>Prepojenie s Týpkom</h3>' +
      '<label class="field"><span>' + (kanc ? "Kancelária v Týpkovi" : "Maklér v Týpkovi") + '</span><select id="pv-typek"><option value="">Nie je v Týpkovi (bez odznaku na portáli)</option>' +
        moznosti.map(function (o) {
          var zab = obsadene.indexOf(o[0]) >= 0 && String(o[0]) !== String(akt);
          return '<option value="' + esc(o[0]) + '"' + (String(o[0]) === String(akt) ? " selected" : "") + (zab ? " disabled" : "") + ">" + esc(o[1]) + (zab ? " – už má preverenie" : "") + "</option>";
        }).join("") + "</select></label>" +
      '<p class="sp-pozn">Odznak sa na portáli ukáže len pri preverení prepojenom s účtom v Týpkovi. Kancelária alebo maklér mimo Týpka môže byť preverený aj tak – odznak sa ukáže, keď sa do Týpka pridá.</p>' +
      '<div id="pv-vtypku" class="pv-vtypku"></div></section>';
  }
  // pečať Overený maklér / Overená kancelária (rovnaká ako na portáli)
  var PV_HRANA = "60.0,1.0 65.3,5.8 71.5,2.1 75.8,7.8 82.6,5.5 85.7,11.9 92.8,10.9 94.6,17.9 101.7,18.3 102.1,25.4 109.1,27.2 108.1,34.3 114.5,37.4 112.2,44.2 117.9,48.5 114.2,54.7 119.0,60.0 114.2,65.3 117.9,71.5 112.2,75.8 114.5,82.6 108.1,85.7 109.1,92.8 102.1,94.6 101.7,101.7 94.6,102.1 92.8,109.1 85.7,108.1 82.6,114.5 75.8,112.2 71.5,117.9 65.3,114.2 60.0,119.0 54.7,114.2 48.5,117.9 44.2,112.2 37.4,114.5 34.3,108.1 27.2,109.1 25.4,102.1 18.3,101.7 17.9,94.6 10.9,92.8 11.9,85.7 5.5,82.6 7.8,75.8 2.1,71.5 5.8,65.3 1.0,60.0 5.8,54.7 2.1,48.5 7.8,44.2 5.5,37.4 11.9,34.3 10.9,27.2 17.9,25.4 18.3,18.3 25.4,17.9 27.2,10.9 34.3,11.9 37.4,5.5 44.2,7.8 48.5,2.1 54.7,5.8", PV_N = 0;
  function pvPecat(kanc, zena) {
    var a = "pvs" + (++PV_N), b = "pvs" + (++PV_N), hore = kanc ? "OVERENÁ KANCELÁRIA" : zena ? "OVERENÁ MAKLÉRKA" : "OVERENÝ MAKLÉR";
    return '<svg class="pv-pecat" viewBox="0 0 120 120" role="img" aria-label="Pečať ' + (kanc ? "Overená kancelária" : zena ? "Overená maklérka" : "Overený maklér") + '">' +
      '<defs><path id="' + a + '" d="M23 60A37 37 0 0 1 97 60"/><path id="' + b + '" d="M15.5 60A44.5 44.5 0 0 0 104.5 60"/></defs>' +
      '<polygon points="' + PV_HRANA + '" fill="#DB9522"/><circle cx="60" cy="60" r="51" fill="#1E2A35"/>' +
      '<circle cx="60" cy="60" r="47.5" fill="none" stroke="#DB9522" stroke-width="1.3"/><circle cx="60" cy="60" r="29.5" fill="none" stroke="#DB9522" stroke-width="1"/>' +
      '<text fill="#F2E4C6" font-size="' + (kanc ? "7.9" : zena ? "8.6" : "9.4") + '" font-weight="800" letter-spacing="' + (kanc ? ".4" : zena ? ".7" : "1.1") + '" text-anchor="middle"><textPath href="#' + a + '" startOffset="50%">' + hore + "</textPath></text>" +
      '<text fill="#DB9522" font-size="7.6" font-weight="800" letter-spacing="1.3" text-anchor="middle"><textPath href="#' + b + '" startOffset="50%">REALITNÝ TÝPEK</textPath></text>' +
      '<path d="M17.5 57.5l2.5 2.5-2.5 2.5-2.5-2.5zM102.5 57.5l2.5 2.5-2.5 2.5-2.5-2.5z" fill="#DB9522"/>' +
      '<path d="M47 60.5l9 9L74 51" fill="none" stroke="#DB9522" stroke-width="6.5" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  }
  // čo uvidia kupujúci po kliknutí na odznak – výhody len z bodov označených ako splnené (preverenie_nahlad, migrácia 179)
  async function pvNahlad(p) {
    var el = $("#pv-nahlad"); if (!el) return;
    var r = await sb.rpc("preverenie_nahlad", { p_id: p.id });
    if (!$("#pv-nahlad")) return;
    if (r.error || !r.data) { el.hidden = true; return; }
    var x = r.data, kanc = p.druh === "kancelaria", v = x.vyhody || [], o = x.overene || [];
    var kde = !(kanc ? p.kancelaria_id : p.makler_id) ? "Nie je prepojené s účtom v Týpkovi, preto sa na portáli neukáže."
      : !pvPlatne(p) ? "Na portáli sa ukáže, keď bude odznak schválený a zaplatený."
      : !S.pv.portal ? "Odznaky na portáli sú vypnuté – zapneš ich v prehľade Preverení." : "Kupujúci to na portáli vidia po kliknutí na odznak.";
    el.innerHTML = "<h3>Čo uvidia kupujúci po kliknutí na odznak</h3>" +
      '<div class="pv-nahlad-hl">' + pvPecat(kanc, x.zena) + "<div><b>" + (kanc ? "Overená kancelária" : x.zena ? "Overená maklérka" : "Overený maklér") + "</b><p>" + esc(x.text || PV_TEXT[x.zena ? "maklerka" : p.druh]) + "</p></div></div>" +
      (v.length ? '<ul class="pv-nahlad-v">' + v.map(function (a) { return "<li><b>" + esc(a.t) + "</b>" + (a.d ? "<small>" + esc(a.d) + "</small>" : "") + "</li>"; }).join("") + "</ul>"
        : '<p class="sp-nic">Zatiaľ žiadne výhody – ukážu sa pri bodoch, ktoré označíš ako splnené (RSc. pri školeniach, prax, obchody, recenzie, členstvo, zálohy, goAML, skúšobný dopyt).</p>') +
      ((x.sluzby || []).length ? '<p class="pv-nahlad-sl"><b>' + (kanc ? "Čo pre vás kancelária zabezpečí:" : "Čo pre vás zabezpečí:") + "</b> " + x.sluzby.map(function (a) { return "<span>" + esc(a) + "</span>"; }).join("") + "</p>" : "") +
      (x.kancelaria ? '<p class="sp-pozn"><b>' + (x.kancelaria.bez ? "Bez kamennej kancelárie" : "Kancelária:") + "</b> " + (x.kancelaria.bez ? (kanc ? "prídu za vami" : "príde za vami") : esc(x.kancelaria.adresa)) + "</p>" : "") +
      (o.length ? '<p class="sp-pozn"><b>Overili sme:</b> ' + esc(o.join(", ")) + "</p>" : "") +
      '<p class="sp-pozn">' + esc(kde) + " Náhľad je podľa uložených údajov.</p>" + '<p class="sp-pozn" id="pv-zaujem"></p>';
    pvZaujem(p);
  }
  // podnety z portálu (Nahlásiť problém) k tomuto overeniu
  async function pvPodnety(p) {
    var r = await sb.from("preverenia_podnety").select("*").eq("preverenie_id", p.id).order("vytvorene", { ascending: false });
    var el = $("#pv-podnety"); if (!el || r.error || !(r.data || []).length) return;
    var otv = r.data.filter(function (x) { return !x.vybavene; }).length;
    el.innerHTML = '<section class="sp-box pv-podnety' + (otv ? " pozor" : "") + '"><h3>Podnety z portálu' + (otv ? " – " + otv + " nevybavené" : "") + "</h3>" + r.data.map(function (x) {
      return '<div class="pv-podnet' + (x.vybavene ? " hotovy" : "") + '"><p>' + esc(x.sprava) + "</p><small>" + dat(x.vytvorene) + (x.kontakt ? " · kontakt: " + esc(x.kontakt) : " · bez kontaktu") +
        (x.vybavene ? " · vybavené " + dat(x.vybavene) : "") + "</small>" + (x.vybavene ? "" : '<button type="button" class="btn" data-podnet="' + x.id + '">Označiť ako vybavené</button>') + "</div>";
    }).join("") + "</section>";
    el.querySelectorAll("[data-podnet]").forEach(function (b) {
      b.addEventListener("click", async function () {
        b.disabled = true;
        var u = await sb.from("preverenia_podnety").update({ vybavene: new Date().toISOString() }).eq("id", Number(b.dataset.podnet));
        if (u.error) { b.disabled = false; return toast(chybaText(u.error), true); }
        toast("Podnet je vybavený."); pvPodnety(p);
      });
    });
  }
  // záujem o pečať na portáli: rozbalenia a kliky na kontakt
  async function pvZaujem(p) {
    var r = await sb.from("preverenia_statistika").select("den,rozbalenia,kontakty").eq("preverenie_id", p.id);
    var el = $("#pv-zaujem"); if (!el || r.error) return;
    var od = new Date(Date.now() - 30 * 864e5).toISOString().slice(0, 10), s30 = [0, 0], sv = [0, 0];
    (r.data || []).forEach(function (x) { sv[0] += x.rozbalenia; sv[1] += x.kontakty; if (x.den >= od) { s30[0] += x.rozbalenia; s30[1] += x.kontakty; } });
    el.innerHTML = "<b>Záujem na portáli:</b> za posledných 30 dní " + s30[0] + "× rozbalená pečať, " + s30[1] + "× klik na kontakt" +
      (sv[0] + sv[1] > s30[0] + s30[1] ? " · spolu " + sv[0] + "× a " + sv[1] + "×" : "") + ".";
  }
  async function pvVTypku(p) {
    var el = $("#pv-vtypku"); if (!el || !(p.kancelaria_id || p.makler_id)) return;
    var r = await sb.rpc("preverenie_v_typku", { p_id: p.id });
    if (r.error || !r.data || !$("#pv-vtypku")) return;
    var d = r.data, pol = [];
    if (d.od) pol.push(["V Týpkovi od", dat(d.od)]);
    if (d.makleri != null) pol.push(["Aktívni makléri", d.makleri]);
    pol.push(["Aktívne ponuky", d.ponuky], ["Dokončené obchody za 12 mesiacov", d.obchody_12m],
      ["Recenzie v Týpkovi", d.recenzie ? String(d.recenzie_priemer).replace(".", ",") + " z " + d.recenzie : "žiadne"]);
    el.innerHTML = '<h4 class="pv-podnadpis">Čo vie Týpek sám' + (d.aktivny === false ? ' <i class="sp-stav zly">účet je neaktívny</i>' : "") + "</h4>" +
      '<dl class="pv-dl">' + pol.map(function (x) { return "<div><dt>" + esc(x[0]) + "</dt><dd>" + esc(x[1]) + "</dd></div>"; }).join("") + "</dl>";
  }
  function pvAkcie(p) {
    var b = [];
    if (p.stav === "ziadost") b.push(["preverovanie", "Začať preverovanie", "primary"], ["zamietnute", "Zamietnuť", "ghost danger"]);
    if (p.stav === "preverovanie") b.push(["schvalene", "Schváliť", "primary"], ["doplnit", "Treba doplniť podklady", ""], ["zamietnute", "Zamietnuť", "ghost danger"]);
    if (p.stav === "doplnit") b.push(["preverovanie", "Podklady sú doplnené – preverovať ďalej", "primary"], ["zamietnute", "Zamietnuť", "ghost danger"]);
    if (p.stav === "schvalene") {
      if (p.platne_do && rozdielDni(p.platne_do) >= 0) b.push(["aktivne", "Zapnúť odznak – zaplatené do " + dat(p.platne_do), "primary"]);
      else b.push(["platba", "💶 Uhradené – zapísať platbu", "primary"]);
      b.push(["preverovanie", "Vrátiť do preverovania", ""]);
    }
    if (p.stav === "aktivne") b.push(["platba", "Predĺžiť o rok", ""], ["odobrate", "Odobrať odznak", "ghost danger"]);
    if (p.stav === "zamietnute" || p.stav === "odobrate") b.push(["preverovanie", "Otvoriť znova", ""]);
    return '<div class="sp-akcie">' + b.map(function (x) {
        return '<button type="button" class="btn ' + x[2] + '"' + (x[0] === "platba" ? " data-pv-platba" : ' data-pv-stav="' + x[0] + '"') + ">" + esc(x[1]) + "</button>";
      }).join("") +
      (p.telefon ? '<a class="btn ghost" href="tel:' + esc(p.telefon.replace(/\s/g, "")) + '">📞 ' + esc(p.telefon) + "</a>" : "") +
      (p.email ? '<a class="btn ghost" href="mailto:' + esc(p.email) + '">✉ ' + esc(p.email) + "</a>" : "") + "</div>";
  }
  // ---- spoločný formulár platby: 1 obdobie → 2 cena → 3 zľava → suma na faktúru
  // o = { id, obdobia: [{ n, mes, zaklad, pozn }], od, zlavy: [[%, popis]], poznId, poznPopis, poznPh, tlacidlo }
  function platbaForm(o) {
    var P = o.id;
    return '<form id="' + P + '-form" class="sp-pl-form pl2" novalidate>' +
      '<div class="pl2-krok"><span class="pl2-c">1</span><div><b>Obdobie</b><div class="pl2-volby" role="group" aria-label="Obdobie">' +
        o.obdobia.map(function (x, i) { return '<button type="button" class="pl2-v" data-pl-obd="' + i + '" aria-pressed="false">' + esc(x.n) + "</button>"; }).join("") + "</div>" +
        '<div class="pl2-datumy">' + pole(P + "-od", "Od", o.od, "date") + pole(P + "-do", "Do", "", "date") + "</div></div></div>" +
      '<div class="pl2-krok"><span class="pl2-c">2</span><div><b>Cena bez zľavy</b><div class="pl2-cena"><input id="' + P + '-zaklad" type="text" inputmode="decimal" maxlength="9" aria-label="Cena bez zľavy v eurách"><span>€ s DPH</span>' +
        '<small class="sp-pozn">Doplní sa podľa obdobia, dá sa prepísať.</small></div></div></div>' +
      '<div class="pl2-krok"><span class="pl2-c">3</span><div><b>Zľava</b><div class="pl2-volby" role="group" aria-label="Zľava">' +
        o.zlavy.map(function (x) { return '<button type="button" class="pl2-v" data-pl-zlava="' + x[0] + '" aria-pressed="' + (x[0] === 0) + '">' + (x[0] ? x[0] + " %" : "Bez zľavy") + (x[1] ? " <small>" + esc(x[1]) + "</small>" : "") + "</button>"; }).join("") +
        '<label class="pl2-vlastna">vlastná <input id="' + P + '-zlava" type="text" inputmode="decimal" maxlength="5" aria-label="Vlastná zľava v percentách"> %</label></div></div></div>' +
      '<div class="pl2-vysledok"><span>Na faktúru</span><output id="' + P + '-vysledok" aria-live="polite">–</output><small id="' + P + '-rozpis"></small><input type="hidden" id="' + P + '-suma"></div>' +
      '<div class="form-grid pl2-dalsie">' + pole(P + "-datum", "Dátum platby", dnes(), "date") + pole(P + "-fa", "Číslo faktúry", "") + pole(o.poznId, o.poznPopis, "", "text", o.poznPh ? ' placeholder="' + esc(o.poznPh) + '"' : "") + "</div>" +
      '<div class="form-actions"><button type="submit" class="btn primary">' + esc(o.tlacidlo) + "</button></div></form>";
  }
  function platbaNapoj(o) {
    var P = o.id, f = $("#" + P + "-form"); if (!f) return null;
    var zak = $("#" + P + "-zaklad"), zl = $("#" + P + "-zlava"), su = $("#" + P + "-suma"), vy = $("#" + P + "-vysledok"), ro = $("#" + P + "-rozpis"), pz = $("#" + o.poznId);
    var obd = null, pc = 0, autoPozn = "";
    function cislo(v) { var t = String(v).replace(",", ".").replace(/[^0-9.]/g, ""); return t === "" ? NaN : Number(t); }
    function prepocet() {
      var z = cislo(zak.value);
      if (!(z >= 0)) { su.value = ""; vy.textContent = "–"; ro.textContent = zak.value.trim() ? "Cena musí byť číslo." : "Vyber obdobie alebo napíš cenu."; return; }
      var suma = Math.round(z * (100 - pc)) / 100;
      su.value = suma; vy.textContent = eur(suma);
      ro.textContent = pc ? eur(z) + " − " + String(pc).replace(".", ",") + " % (zľava " + eur(Math.round((z - suma) * 100) / 100) + ")" : "bez zľavy";
      // poznámka sa dopĺňa sama, kým ju správca neprepíše
      if (pz && (pz.value === autoPozn || !pz.value)) {
        autoPozn = [obd != null ? o.obdobia[obd].pozn : "", pc ? "zľava " + String(pc).replace(".", ",") + " % z " + eur(z) : ""].filter(Boolean).join(" · ");
        pz.value = autoPozn;
      }
    }
    function nastavObd(i) {
      obd = i; var x = o.obdobia[i], od = $("#" + P + "-od").value || dnes();
      $("#" + P + "-do").value = plusDni(plusMes(od, x.mes), -1);
      if (x.zaklad != null) zak.value = String(x.zaklad).replace(".", ",");
      f.querySelectorAll("[data-pl-obd]").forEach(function (b) { b.setAttribute("aria-pressed", String(Number(b.dataset.plObd) === i)); });
      prepocet();
    }
    function nastavZlavu(n, zPola) {
      pc = n >= 0 && n <= 100 ? n : 0;
      if (!zPola) zl.value = "";
      f.querySelectorAll("[data-pl-zlava]").forEach(function (b) { b.setAttribute("aria-pressed", String(Number(b.dataset.plZlava) === pc && (!zPola || !zl.value.trim()))); });
      prepocet();
    }
    f.querySelectorAll("[data-pl-obd]").forEach(function (b) { b.addEventListener("click", function () { nastavObd(Number(b.dataset.plObd)); }); });
    f.querySelectorAll("[data-pl-zlava]").forEach(function (b) { b.addEventListener("click", function () { nastavZlavu(Number(b.dataset.plZlava), false); }); });
    zl.addEventListener("input", function () { var n = cislo(zl.value); if (zl.value.trim() && !(n >= 0 && n <= 100)) { ro.textContent = "Zľava je číslo od 0 do 100."; return; } nastavZlavu(zl.value.trim() ? n : 0, true); });
    zak.addEventListener("input", prepocet);
    $("#" + P + "-od").addEventListener("change", function () { if (obd != null) $("#" + P + "-do").value = plusDni(plusMes(this.value || dnes(), o.obdobia[obd].mes), -1); });
    f.addEventListener("keydown", function (e) { if (e.key === "Enter" && (e.target === zl || e.target === zak)) e.preventDefault(); });
    prepocet();
    return { obdobie: nastavObd };
  }
  function pvPlatbaNastav(p, od) {
    var c = p.cena != null ? Number(p.cena) : null;
    return { id: "pvp", od: od || dnes(), tlacidlo: "Zapísať platbu a zapnúť odznak", poznId: "pvp-pozn", poznPopis: "Poznámka (na faktúru)",
      obdobia: [{ n: "1 rok", mes: 12, zaklad: c, pozn: "pečať na rok" }, { n: "1 mesiac", mes: 1, zaklad: c != null ? Math.round(c * 100 / 12) / 100 : null, pozn: "pečať na mesiac" }],
      zlavy: p.druh === "makler" ? [[0], [10], [20], [50, "k webu z Týpka"]] : [[0], [10], [20], [50]] };
  }
  function pvPlatbyHtml(p) {
    var pl = S.pv.platby.filter(function (x) { return x.preverenie_id === p.id; });
    var mozno = p.stav === "schvalene" || p.stav === "aktivne";
    var od = p.platne_do && rozdielDni(p.platne_do) >= 0 ? plusDni(p.platne_do, 1) : dnes();
    return '<section class="sp-box sp-platby" id="pv-platby"><h3>Platby za odznak</h3>' +
      (mozno ? platbaForm(pvPlatbaNastav(p, od))
        : '<p class="sp-nic">Platbu zapíšeš až po schválení – platí sa až po preverení.</p>') +
      (pl.length ? '<div class="sp-pl-zoznam">' + pl.map(function (x) {
        return '<div class="sp-pl"><span class="sp-pl-d">' + dat(x.datum) + "</span><b>" + eur(x.suma) + "</b><span>" + dat(x.obdobie_od) + " – " + dat(x.obdobie_do) +
          (x.cislo_faktury ? " · FA " + esc(x.cislo_faktury) : "") + (x.poznamka ? " · " + esc(x.poznamka) : "") + "</span>" +
          '<button type="button" class="btn ghost danger" data-pvp-zmaz="' + x.id + '" title="Zmazať platbu" aria-label="Zmazať platbu">×</button></div>';
      }).join("") + "</div>" : "") + "</section>";
  }
  function pvMakleriHtml(p) {
    var deti = S.pv.zoz.filter(function (x) { return x.nadradena_id === p.id; }).sort(pvZoradit);
    return '<section class="sp-box"><div class="pv-h"><h3>Makléri kancelárie</h3><a class="btn" href="#prev-novy/' + p.id + '">+ Pridať makléra tejto kancelárie</a></div>' +
      (deti.length ? '<div class="sp-tab pv-vnutri" role="table">' + deti.map(function (x) { return pvRiadok(x); }).join("") + "</div>"
        : '<p class="sp-nic">Každý maklér kancelárie sa preveruje zvlášť a má vlastný odznak. Zatiaľ žiadny.</p>') + "</section>";
  }
  function pvHistoriaHtml(p) {
    var h = (p.historia || []).slice().reverse();
    if (!h.length) return "";
    return '<section class="sp-box"><h3>História</h3><ul class="pv-hist">' + h.map(function (x) {
      return "<li><span>" + esc(cas(x.kedy)) + "</span><b>" + esc(PV_STAV[x.stav] || x.stav) + "</b>" + (x.dovod ? "<em>" + esc(x.dovod) + "</em>" : "") + "</li>";
    }).join("") + "</ul></section>";
  }

  async function pvDetail(id, druh, nadradena) {
    if (!S.pv) {
      $("#sp").innerHTML = zalozky("pv") + '<div class="boot">Načítavam…</div>';
      try { await nacitajPv(); } catch (e) { return hlaska("Preverenia sa nepodarilo načítať", chybaText(e), '<a class="btn" href="#preverenia">Späť</a>'); }
    }
    var p = id ? S.pv.zoz.find(function (x) { return x.id === id; }) : null;
    if (id && !p) { location.hash = "#preverenia"; return; }
    var novy = !p;
    if (novy) {
      var nk = nadradena ? S.pv.zoz.find(function (x) { return x.id === nadradena && x.druh === "kancelaria"; }) : null;
      p = { druh: druh, nazov: "", stav: "ziadost", nadradena_id: nk ? nk.id : null, udaje: {}, kontroly: {}, historia: [],
            cena: druh === "kancelaria" ? PV_CENA.kancelaria : nk ? PV_CENA.makler_pod : PV_CENA.makler };
    }
    var kanc = p.druh === "kancelaria", st = novy ? null : stavPv(p), n = pvNadradena(p), b = pvBody(p);
    var kancelarie = S.pv.zoz.filter(function (x) { return x.druh === "kancelaria"; }).sort(function (a, c) { return a.nazov.localeCompare(c.nazov, "sk"); });
    $("#sp").innerHTML = zalozky("pv") +
      '<a class="sp-spat" href="' + (n ? "#prev/" + n.id : "#preverenia") + '">← ' + (n ? esc(n.nazov) : "Preverenia") + "</a>" +
      '<div class="sp-uvod"><div><h1>' + (novy ? (kanc ? "Nová kancelária na preverenie" : n ? "Nový maklér kancelárie " + esc(n.nazov) : "Nový samostatný maklér na preverenie") : esc(p.nazov)) + "</h1>" +
        (novy ? "<p>Vyplň, čo vieš. Kontrolný zoznam odškrtáš postupne.</p>"
          : '<p><i class="sp-stav ' + st.c + '">' + esc(st.t) + "</i> · " + (kanc ? "Kancelária" : "Maklér · " + (n ? 'pod kanceláriou <a href="#prev/' + n.id + '">' + esc(n.nazov) + "</a>" : esc(pvKancelariaText(p)))) +
            " · žiadosť od " + dat(p.vytvorene) + (p.dovod && (p.stav === "doplnit" || p.stav === "zamietnute" || p.stav === "odobrate") ? '<br><span class="pv-dovod">' + esc(p.dovod) + "</span>" : "") + "</p>") + "</div>" +
        (novy ? "" : '<div class="sp-sumar"><span>Základné body</span><b>' + b.hotove + " z " + b.spolu + "</b></div>") + "</div>" +
      (novy ? "" : pvAkcie(p)) + (p.stav === "schvalene" && !novy ? pvPlatbyHtml(p) : "") +
      (!novy && p.stav === "aktivne" && p.pecat_token ? '<section class="sp-box pv-pecat-odkaz"><div><h3>Pečať na stiahnutie</h3><p class="sp-pozn">Pošli tento odkaz ' + (kanc ? "kancelárii" : "maklérovi") +
        ' – stiahne si pečať ako obrázok (PNG, SVG) na web, sociálne siete a vizitky. Funguje len počas platnosti pečate.</p><input id="pv-pecat-url" readonly value="https://realitnytypek.sk/nehnutelnosti/?pecat=' + esc(p.pecat_token) + '"></div>' +
        '<button type="button" class="btn primary" id="pv-pecat-kopiruj">Skopírovať odkaz</button></section>' : "") +
      (!novy && !kanc && (p.stav === "schvalene" || p.stav === "aktivne") && p.pecat_token ? '<section class="sp-box pv-pecat-odkaz"><div><h3>Ukážka webu z overenia</h3><p class="sp-pozn">Náhľad webu poskladaný z údajov tohto overenia (meno, fotka, kontakt, oblasť, prax, kancelária) s ukážkovými ponukami. Je to len ukážka – po objednaní si maklér web vyskladá sám podľa seba. Pošli odkaz maklérovi ako ponuku webu z Týpka – pečať k webu má o polovicu lacnejšie (' +
        (p.cena != null ? eur(Math.round(p.cena * 50) / 100) + " ročne alebo " + eur(Math.round(p.cena * 50 / 12) / 100) + " mesačne" : "zľava 50 %") + ').</p><input id="pv-ukazka-url" readonly value="https://app.realitnytypek.sk/stranka.html?ukazka=' + esc(p.pecat_token) + '"></div>' +
        '<span class="pv-odkaz-tl"><a class="btn" id="pv-ukazka-otvor" target="_blank" rel="noopener" href="stranka.html?ukazka=' + esc(p.pecat_token) + '">Pozrieť</a><button type="button" class="btn primary" data-kopiruj="#pv-ukazka-url">Skopírovať odkaz</button></span></section>' : "") +
      (novy ? "" : '<div id="pv-podnety"></div>') +
      '<form id="pv-form" class="sp-form" novalidate>' +
        '<section class="sp-box"><h3>' + (kanc ? "Kancelária" : "Maklér") + "</h3>" +
          (kanc ? "" : '<div class="form-grid"><label class="field"><span>Kancelária, v ktorej pracuje</span><select id="pv-nadr"><option value="">Samostatný maklér alebo kancelária mimo zoznamu</option>' +
            kancelarie.map(function (k) { return '<option value="' + k.id + '"' + (p.nadradena_id === k.id ? " selected" : "") + ">" + esc(k.nazov) + "</option>"; }).join("") + "</select></label>" +
            '<label class="field" id="pv-ktext-pole"><span>Kancelária mimo zoznamu (ak nie je samostatný)</span><input id="pv-ktext" maxlength="160" value="' + esc(p.kancelaria_text || "") + '"></label></div>') +
          '<div class="form-grid">' + pole("pv-nazov", kanc ? "Názov kancelárie *" : "Meno a priezvisko *", p.nazov, "text", ' required maxlength="160"') +
            (kanc ? pole("pv-ico", "IČO", p.ico, "text", ' maxlength="20"') + pole("pv-kontakt", "Kontaktná osoba / konateľ", p.kontakt_meno, "text", ' maxlength="120"') : "") +
            pole("pv-tel", "Telefón", p.telefon, "tel", ' maxlength="60"') + pole("pv-email", "E-mail", p.email, "email", ' maxlength="160"') + pole("pv-web", "Web", p.web, "url", ' maxlength="300" placeholder="https://"') +
          "</div>" + '<div class="form-grid">' + (kanc ? pole("pv-adresa", "Adresa kancelárie", p.adresa, "text", ' maxlength="300" placeholder="ulica, mesto – ukáže sa kupujúcim"') : "") + pole("pv-oblast", "Kde pôsobí", p.oblast, "text", ' maxlength="300" placeholder="okresy, mestá"') + "</div>" + pvFotoHtml(p, novy) + "</section>" +
        pvTypekHtml(p) +
        '<section class="sp-box pv-udaje"><h3>Údaje</h3>' + PV_UDAJE.map(function (g) {
          var polia = g[1].filter(function (f) { return f[3].indexOf(pvPre(p.druh)) >= 0; });
          var ano = polia.filter(function (f) { return f[2] === "ano"; }), ine = polia.filter(function (f) { return f[2] !== "ano" && f[2] !== "zoznam" && f[2] !== "volba"; });
          var zoz = polia.filter(function (f) { return f[2] === "zoznam" || f[2] === "volba"; });
          return '<h4 class="pv-podnadpis">' + esc(g[0]) + "</h4>" + zoz.map(function (f) { return pvPole(f, p.druh, p.udaje || {}); }).join("") +
            (ano.length ? '<div class="sp-moduly">' + ano.map(function (f) { return pvPole(f, p.druh, p.udaje || {}); }).join("") + "</div>" : "") +
            '<div class="form-grid">' + ine.map(function (f) { return pvPole(f, p.druh, p.udaje || {}); }).join("") + "</div>";
        }).join("") + "</section>" +
        pvKontrolyHtml(p) +
        (novy ? "" : '<section class="sp-box pv-nahlad" id="pv-nahlad" aria-live="polite"></section>') +
        '<section class="sp-box"><h3>Cena a poznámky</h3><div class="form-grid">' +
          '<label class="field"><span>Cena odznaku ročne s DPH (€)</span><span class="sp-s-tl"><input type="number" id="pv-cena" min="0" step="0.01" value="' + esc(p.cena == null ? "" : p.cena) + '"><button type="button" class="btn" id="pv-cena-navrh">Podľa návrhu</button></span></label>' +
          pole("pv-zdroj", "Odkiaľ žiadosť prišla", p.zdroj, "text", ' maxlength="120" placeholder="telefonát, portál, odporúčanie…"') + "</div>" +
          '<p class="sp-pozn">Návrh: kancelária ' + eur(PV_CENA.kancelaria) + ", maklér " + eur(PV_CENA.makler) + ", maklér preverenej kancelárie " + eur(PV_CENA.makler_pod) + " ročne.</p>" +
          '<label class="field"><span>Poznámky pre mňa</span><textarea id="pv-pozn" rows="3" maxlength="5000">' + esc(p.poznamky || "") + "</textarea></label></section>" +
        '<div class="sp-uloz"><button type="submit" class="btn primary">' + (novy ? "Uložiť žiadosť" : "Uložiť zmeny") + '</button><a class="btn ghost" href="' + (n ? "#prev/" + n.id : "#preverenia") + '">Zrušiť</a>' +
          (novy ? "" : '<button type="button" class="btn danger sp-zmaz" id="pv-zmaz">Zmazať</button>') + "</div>" +
      "</form>" +
      (novy ? "" : (p.stav === "schvalene" ? "" : pvPlatbyHtml(p)) + (kanc ? pvMakleriHtml(p) : "") + pvHistoriaHtml(p));

    var form = $("#pv-form");
    function ktextObnov() { var pl = $("#pv-ktext-pole"); if (pl) pl.hidden = !!$("#pv-nadr").value; pvNavrhObnov(p.druh); }
    form.addEventListener("input", function (e) { if (e.target.id && (e.target.id.indexOf("pvu-") === 0 || e.target.id === "pv-ktext")) pvNavrhObnov(p.druh); });
    if ($("#pv-nadr")) { $("#pv-nadr").addEventListener("change", ktextObnov); ktextObnov(); }
    $("#pv-cena-navrh").addEventListener("click", function () {
      $("#pv-cena").value = kanc ? PV_CENA.kancelaria : $("#pv-nadr").value ? PV_CENA.makler_pod : PV_CENA.makler;
    });
    // priebežný súčet povinných bodov
    form.addEventListener("change", function (e) {
      if (!e.target.closest("[data-pvk]")) return;
      var row = e.target.closest("[data-pvk]"), s = (row.querySelector('input[type="radio"]:checked') || {}).value || "";
      row.className = "pvk" + (s ? " pvk-" + s : "");
      var tmp = Object.assign({}, p, { kontroly: pvKontrolyZFormu(p) }), bb = pvBody(tmp);
      $("#pv-sum").innerHTML = "Základné body: <b>" + bb.hotove + " z " + bb.spolu + "</b>" + (bb.zle ? " · " + bb.zle + " nesplnené" : "");
    });
    var pz = $("#pv-prevziat");
    if (pz) pz.addEventListener("click", function () {
      var nk = (n.kontroly || {}), pocet = 0;
      PV_KONTROLY.forEach(function (x) {
        if (!x[5] || !nk[x[0]] || nk[x[0]].s !== "ok") return;
        var row = document.querySelector('[data-pvk="' + x[0] + '"]'); if (!row) return;
        if ((row.querySelector('input[type="radio"]:checked') || {}).value) return;
        row.querySelector('input[value="ok"]').checked = true;
        var po = row.querySelector(".pvk-pozn"); if (!po.value) po.value = "podľa kancelárie " + n.nazov;
        row.className = "pvk pvk-ok"; pocet++;
      });
      var r0 = document.querySelector("[data-pvk] input"); if (r0) r0.dispatchEvent(new Event("change", { bubbles: true }));
      toast(pocet ? "Prevzaté body: " + pocet + ". Nezabudni uložiť." : "Nie je čo prevziať – body sú už vyplnené.");
    });
    // maklér / maklérka: kým nie je zvolené ručne, odhad podľa priezviska (-ová, -á)
    var pohl = $("#pvu-pohlavie");
    if (pohl) {
      var pohlRucne = !!(p.udaje && p.udaje.pohlavie);
      var pohlOdhad = function () {
        if (pohlRucne) return;
        var z = /(ová|á)$/i.test(($("#pv-nazov").value || "").split(",")[0].trim());
        var r = pohl.querySelector('input[value="' + (z ? "z" : "m") + '"]'); if (r) r.checked = true;
      };
      pohl.addEventListener("change", function () { pohlRucne = true; });
      $("#pv-nazov").addEventListener("input", pohlOdhad);
      pohlOdhad();
    }
    form.addEventListener("submit", function (e) { e.preventDefault(); pvUloz(novy ? null : p, p); });
    if (!novy) {
      document.querySelectorAll("[data-pv-stav]").forEach(function (btn) { btn.addEventListener("click", function () { pvZmenStav(p, btn.dataset.pvStav); }); });
      document.querySelectorAll("[data-pv-platba]").forEach(function (btn) {
        btn.addEventListener("click", function () {
          var sek = $("#pv-platby"); if (!sek) return;
          if (S.pvPlatba) S.pvPlatba.obdobie(0);
          sek.scrollIntoView({ behavior: "smooth", block: "start" });
          var su = $("#pvp-zaklad"); if (su) su.focus({ preventScroll: true });
        });
      });
      pvNahlad(p);
      pvFotoUdalosti(p);
      pvPodnety(p);
      document.querySelectorAll("#sp [data-kopiruj]").forEach(function (b) {
        b.addEventListener("click", function () {
          var u = $(b.dataset.kopiruj); u.select();
          (navigator.clipboard && navigator.clipboard.writeText ? navigator.clipboard.writeText(u.value) : Promise.reject()).then(function () { toast("Odkaz je skopírovaný."); },
            function () { try { document.execCommand("copy"); toast("Odkaz je skopírovaný."); } catch (e) { toast("Odkaz označ a skopíruj ručne.", true); } });
        });
      });
      if ($("#pv-pecat-kopiruj")) $("#pv-pecat-kopiruj").addEventListener("click", function () {
        var u = $("#pv-pecat-url"); u.select();
        (navigator.clipboard && navigator.clipboard.writeText ? navigator.clipboard.writeText(u.value) : Promise.reject()).then(function () { toast("Odkaz je skopírovaný."); },
          function () { try { document.execCommand("copy"); toast("Odkaz je skopírovaný."); } catch (e) { toast("Odkaz označ a skopíruj ručne.", true); } });
      });
      $("#pv-zmaz").addEventListener("click", function () { pvZmaz(p); });
      pvPlatbyUdalosti(p);
      pvVTypku(p);
    } else {
      $("#pv-nazov").focus();
    }
    window.scrollTo(0, 0);
  }
  // fotka makléra / logo kancelárie na portáli (úložisko „preverenia“, v DB len odkaz)
  function pvFotoHtml(p, novy) {
    var kanc = p.druh === "kancelaria";
    return '<div class="pv-foto" id="pv-foto">' +
      '<span class="pv-foto-nahlad' + (kanc ? " logo" : "") + '">' + (p.foto ? '<img src="' + esc(p.foto) + '" alt="">' : "<i>" + (kanc ? "Logo" : "Fotka") + "</i>") + "</span>" +
      "<div><b>" + (kanc ? "Logo kancelárie na portáli" : "Fotka makléra na portáli") + "</b>" +
      '<p class="sp-pozn">' + (novy ? "Fotku pridáš po uložení žiadosti."
        : "Ukáže sa na karte " + (kanc ? "kancelárie" : "makléra") + " v Týpkových nehnuteľnostiach, keď má " + (kanc ? "kancelária" : "maklér") + " pečať. Má prednosť pred " + (kanc ? "logom z nastavení kancelárie" : "fotkou z profilu a webu") + ". JPG, PNG alebo WebP.") + "</p>" +
      (novy ? "" : '<div class="pv-foto-tl"><label class="btn"><input type="file" id="pv-foto-subor" accept="image/jpeg,image/png,image/webp" hidden>' + (p.foto ? "Zmeniť" : "Nahrať") + (kanc ? " logo" : " fotku") + "</label>" +
        (p.foto ? '<button type="button" class="btn ghost" id="pv-foto-zmaz">Odstrániť</button>' : "") + "</div>") +
      "</div></div>";
  }
  function pvFotoUdalosti(p) {
    var f = $("#pv-foto-subor"), z = $("#pv-foto-zmaz");
    if (f) f.addEventListener("change", function () { if (f.files && f.files[0]) pvFotoNahraj(p, f.files[0]); f.value = ""; });
    if (z) z.addEventListener("click", function () { pvFotoZmaz(p); });
  }
  function pvFotoPrekresli(p) {
    var b = $("#pv-foto"); if (!b) return;
    b.outerHTML = pvFotoHtml(p, false);
    pvFotoUdalosti(p);
  }
  // zmenší obrázok na najviac 800 px; fotka → JPG, logo/PNG → WebP (s priehľadnosťou), inak PNG
  function pvZmensi(subor) {
    return new Promise(function (ok, chyba) {
      var img = new Image(), u = URL.createObjectURL(subor);
      img.onload = function () {
        URL.revokeObjectURL(u);
        var k = Math.min(1, 800 / Math.max(img.naturalWidth || 1, img.naturalHeight || 1));
        var c = document.createElement("canvas"); c.width = Math.max(1, Math.round(img.naturalWidth * k)); c.height = Math.max(1, Math.round(img.naturalHeight * k));
        var x = c.getContext("2d"), alfa = subor.type !== "image/jpeg";
        if (!alfa) { x.fillStyle = "#fff"; x.fillRect(0, 0, c.width, c.height); }
        x.drawImage(img, 0, 0, c.width, c.height);
        c.toBlob(function (b) {
          if (!b) return chyba(new Error("Obrázok sa nepodarilo spracovať."));
          var typ = /^image\/(jpeg|png|webp)$/.test(b.type) ? b.type : "image/png";
          ok({ blob: b, typ: typ, pripona: typ.split("/")[1].replace("jpeg", "jpg") });
        }, alfa ? "image/webp" : "image/jpeg", 0.86);
      };
      img.onerror = function () { URL.revokeObjectURL(u); chyba(new Error("Súbor sa nedá otvoriť ako obrázok.")); };
      img.src = u;
    });
  }
  function pvFotoCesta(url) { var m = /\/object\/public\/preverenia\/(.+)$/.exec(url || ""); return m ? decodeURIComponent(m[1]) : null; }
  async function pvFotoNahraj(p, subor) {
    if (!/^image\/(jpeg|png|webp)$/.test(subor.type)) return toast("Vyber obrázok JPG, PNG alebo WebP.", true);
    if (subor.size > 20 * 1024 * 1024) return toast("Obrázok je príliš veľký (najviac 20 MB).", true);
    var box = $("#pv-foto"); if (box) box.classList.add("nahravam");
    try {
      var z = await pvZmensi(subor);
      var cesta = p.id + "/" + Date.now().toString(36) + "." + z.pripona;
      var up = await sb.storage.from("preverenia").upload(cesta, z.blob, { contentType: z.typ, upsert: false, cacheControl: "31536000" });
      if (up.error) throw up.error;
      var url = sb.storage.from("preverenia").getPublicUrl(cesta).data.publicUrl;
      var r = await sb.from("preverenia").update({ foto: url }).eq("id", p.id).select("foto").single();
      if (r.error) throw r.error;
      var stara = pvFotoCesta(p.foto);
      p.foto = r.data.foto;
      if (stara) sb.storage.from("preverenia").remove([stara]).catch(function () {});
      pvFotoPrekresli(p);
      toast((p.druh === "kancelaria" ? "Logo je uložené." : "Fotka je uložená.") + (p.stav === "aktivne" ? " Na portáli sa ukáže hneď." : ""));
    } catch (e) {
      if (box) box.classList.remove("nahravam");
      toast("Fotku sa nepodarilo uložiť: " + chybaText(e), true);
    }
  }
  async function pvFotoZmaz(p) {
    if (!confirm(p.druh === "kancelaria" ? "Odstrániť logo z overenia?" : "Odstrániť fotku z overenia?")) return;
    var r = await sb.from("preverenia").update({ foto: null }).eq("id", p.id);
    if (r.error) return toast(chybaText(r.error), true);
    var stara = pvFotoCesta(p.foto);
    p.foto = null;
    if (stara) sb.storage.from("preverenia").remove([stara]).catch(function () {});
    pvFotoPrekresli(p);
    toast("Odstránené.");
  }
  function pvDataZFormu(p) {
    var nazov = $("#pv-nazov").value.trim();
    if (!nazov) { $("#pv-nazov").focus(); toast("Doplň " + (p.druh === "kancelaria" ? "názov kancelárie." : "meno makléra."), true); return null; }
    var ud = pvUdajeZFormu(p.druh);
    if (ud.chyba) { ud.chyba[0].focus(); toast(ud.chyba[1], true); return null; }
    var web = hodnota("#pv-web");
    if (web && !/^https?:\/\//i.test(web)) { $("#pv-web").focus(); toast("Web musí začínať https://", true); return null; }
    var cena = hodnota("#pv-cena"), typek = $("#pv-typek").value || null, kanc = p.druh === "kancelaria";
    var d = {
      druh: p.druh, nazov: nazov, telefon: hodnota("#pv-tel"), email: hodnota("#pv-email"), web: web, oblast: hodnota("#pv-oblast"),
      udaje: ud.u, kontroly: pvKontrolyZFormu(p), cena: cena == null ? null : Number(cena), zdroj: hodnota("#pv-zdroj"), poznamky: hodnota("#pv-pozn"),
      kancelaria_id: kanc && typek ? Number(typek) : null, makler_id: !kanc && typek ? typek : null,
    };
    if (kanc) { d.ico = hodnota("#pv-ico"); d.kontakt_meno = hodnota("#pv-kontakt"); d.adresa = hodnota("#pv-adresa"); }
    else { d.nadradena_id = $("#pv-nadr").value ? Number($("#pv-nadr").value) : null; d.kancelaria_text = d.nadradena_id ? null : hodnota("#pv-ktext"); }
    return d;
  }
  async function pvUloz(p, vzor, zmena) {
    var d = pvDataZFormu(vzor); if (!d) return false;
    if (zmena) Object.assign(d, zmena);
    var btn = $("#pv-form").querySelector('[type="submit"]'); btn.disabled = true;
    try {
      var r = p ? await sb.from("preverenia").update(d).eq("id", p.id).select().single() : await sb.from("preverenia").insert(d).select().single();
      if (r.error) throw r.error;
      await nacitajPv();
      if (!zmena) toast(p ? "Zmeny sú uložené." : "Žiadosť o preverenie je zapísaná.");
      if (p) pvDetail(r.data.id); else location.hash = "#prev/" + r.data.id;
      return true;
    } catch (e) {
      btn.disabled = false;
      toast(/preverenia_makler_jeden|preverenia_kancelaria_jedna/.test(chybaText(e)) ? "Tento účet v Týpkovi už má preverenie." : chybaText(e), true);
      return false;
    }
  }
  async function pvZmenStav(p, stav) {
    var zmena = { stav: stav };
    if (stav === "doplnit" || stav === "zamietnute" || stav === "odobrate") {
      var otazka = { doplnit: "Čo treba doplniť? (uloží sa do histórie)", zamietnute: "Prečo zamietnuť? (uloží sa do histórie)", odobrate: "Prečo odobrať odznak? Z portálu zmizne hneď." }[stav];
      var dovod = prompt(otazka, "");
      if (dovod == null) return;
      zmena.dovod = dovod.trim() || null;
    }
    if (stav === "schvalene") {
      var tmp = Object.assign({}, p, { kontroly: pvKontrolyZFormu(p) }), b = pvBody(tmp);
      if (b.hotove < b.spolu && !confirm("Ešte nie sú splnené všetky základné body (" + b.hotove + " z " + b.spolu + (b.zle ? ", " + b.zle + " nesplnené" : "") + ").\n\nSchváliť aj tak?")) return;
    }
    var ok = await pvUloz(p, p, zmena);
    if (ok) toast({ preverovanie: "Preveruje sa.", doplnit: "Označené: treba doplniť podklady.", schvalene: "Schválené – zapíš platbu a odznak sa zapne.", aktivne: "Odznak je zapnutý.",
      zamietnute: "Žiadosť je zamietnutá.", odobrate: "Odznak je odobratý." }[stav] || "Uložené.");
  }
  async function pvZmaz(p) {
    var deti = S.pv.zoz.filter(function (x) { return x.nadradena_id === p.id; }).length;
    if (deti) return toast("Kancelária má pod sebou " + deti + " " + (deti === 1 ? "makléra" : "maklérov") + " – najprv ich zmaž alebo presuň.", true);
    var pl = S.pv.platby.filter(function (x) { return x.preverenie_id === p.id; }).length;
    if (!confirm("Naozaj zmazať preverenie „" + p.nazov + "“" + (pl ? " aj so " + pl + " zapísanými platbami" : "") + "?\n\nAk už odznak nemá mať, radšej ho odober – história ostane.")) return;
    var r = await sb.from("preverenia").delete().eq("id", p.id);
    if (r.error) return toast(chybaText(r.error), true);
    var fc = pvFotoCesta(p.foto); if (fc) sb.storage.from("preverenia").remove([fc]).catch(function () {});
    await nacitajPv(); toast("Preverenie je zmazané."); location.hash = p.nadradena_id ? "#prev/" + p.nadradena_id : "#preverenia";
  }
  function pvPlatbyUdalosti(p) {
    var f = $("#pvp-form");
    if (f) {
      S.pvPlatba = platbaNapoj(pvPlatbaNastav(p));
      f.addEventListener("submit", async function (e) {
        e.preventDefault();
        var suma = hodnota("#pvp-suma"), od = hodnota("#pvp-od"), d = hodnota("#pvp-do");
        if (suma == null || !(Number(suma) >= 0)) { $("#pvp-zaklad").focus(); return toast("Vyber obdobie alebo zadaj cenu.", true); }
        if (!od || !d) { (od ? $("#pvp-do") : $("#pvp-od")).focus(); return toast("Vyplň, od kedy do kedy odznak platí.", true); }
        if (d < od) return toast("„Platí do“ je pred „Platí od“.", true);
        var btn = f.querySelector('[type="submit"]'); btn.disabled = true;
        var r = await sb.from("preverenia_platby").insert({ preverenie_id: p.id, datum: hodnota("#pvp-datum") || dnes(), suma: Number(suma), obdobie_od: od, obdobie_do: d,
          cislo_faktury: hodnota("#pvp-fa"), poznamka: hodnota("#pvp-pozn") });
        if (r.error) { btn.disabled = false; return toast(chybaText(r.error), true); }
        await nacitajPv();
        var np = S.pv.zoz.find(function (x) { return x.id === p.id; });
        toast("Platba je zapísaná – odznak platí do " + dat(np.platne_do) + "." + (S.pv.portal ? "" : " Na portáli sa ukáže, keď zapneš odznaky."));
        pvDetail(p.id);
      });
    }
    document.querySelectorAll("[data-pvp-zmaz]").forEach(function (b) {
      b.addEventListener("click", async function () {
        if (!confirm("Zmazať túto platbu? Platnosť odznaku sa prepočíta.")) return;
        var r = await sb.from("preverenia_platby").delete().eq("id", Number(b.dataset.pvpZmaz));
        if (r.error) return toast(chybaText(r.error), true);
        await nacitajPv(); toast("Platba je zmazaná."); pvDetail(p.id);
      });
    });
  }

  // svetlý / tmavý režim (rovnaké nastavenie ako v aplikácii)
  (function () {
    var b = document.getElementById("sp-tema"); if (!b) return;
    function tmava() { var t = document.documentElement.dataset.theme; return t ? t === "dark" : !!(window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches); }
    function popis() { var t = tmava(); b.textContent = t ? "☀" : "☾"; b.title = t ? "Prepnúť na svetlý režim" : "Prepnúť na tmavý režim"; b.setAttribute("aria-label", b.title); b.setAttribute("aria-pressed", t ? "true" : "false"); }
    b.addEventListener("click", function () {
      var nova = tmava() ? "light" : "dark";
      document.documentElement.dataset.theme = nova;
      try { localStorage.setItem("alpha-skener-tema", nova); } catch (e) { /* nevadí */ }
      popis();
    });
    popis();
  })();

  start().catch(function (e) { hlaska("Niečo sa pokazilo", chybaText(e)); });
})();
