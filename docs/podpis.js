/* Podpis na diaľku – stránka pre klienta (podpis.html?t=…) a overenie pravosti (podpis.html?over=KÓD).
   1. prečíta si dokument (PDF vykreslí pdf.js priamo na stránke), 2. overí sa kódom z e-mailu, 3. podpíše sa prstom.
   Podpis a kód overuje databáza (podpis_podpisat), kód posiela a PDF skladá funkcia „podpis“. */
var T = window.TYPEK, esc = T.esc, CFG = T.CFG || window.SKENER_CONFIG || {};
var FUNKCIA = CFG.supabaseUrl + "/functions/v1/podpis?forceFunctionRegion=eu-central-1";
var obsah = document.getElementById("obsah");
var token = T.param("t"), over = T.param("over");

function funkcia(telo) {
  return fetch(FUNKCIA, {
    method: "POST", headers: { apikey: CFG.supabaseKey, Authorization: "Bearer " + CFG.supabaseKey, "Content-Type": "application/json" },
    body: JSON.stringify(telo),
  }).then(function (r) {
    return r.json().catch(function () { return {}; }).then(function (d) {
      if (!r.ok || (d && d.chyba)) throw new Error((d && d.chyba) || "Niečo sa pokazilo. Skúste to o chvíľu znova.");
      return d || {};
    });
  });
}
// súbor zo súkromného úložiska (prístup dáva kľúč dokumentu v ceste)
function stiahni(cesta) {
  return fetch(CFG.supabaseUrl + "/storage/v1/object/authenticated/podpisy/" + cesta.split("/").map(encodeURIComponent).join("/"), {
    headers: { apikey: CFG.supabaseKey, Authorization: "Bearer " + CFG.supabaseKey },
  }).then(function (r) {
    if (!r.ok) throw new Error("Dokument sa nepodarilo načítať.");
    return r.arrayBuffer();
  }).then(function (b) { if (!b || b.byteLength < 100) throw new Error("Dokument sa nepodarilo načítať."); return b; });
}
function koniec(ik, h, p, extra) {
  obsah.innerHTML = '<div class="v-box p-koniec"><div class="ik">' + ik + "</div><h1>" + h + "</h1><p>" + p + "</p>" + (extra || "") + "</div>";
}
function cas(iso) { return iso ? T.datum(iso, true) : ""; }
function kodPekne(k) { return k ? k.slice(0, 4) + "-" + k.slice(4) : ""; }
function stiahniOdkaz(buf, nazov) {
  var url = URL.createObjectURL(new Blob([buf], { type: "application/pdf" }));
  return '<div class="p-akcie"><a class="v-btn zlate" href="' + url + '" download="' + esc(nazov) + '">⬇️ Stiahnuť podpísané PDF</a>' +
    '<a class="v-btn" href="' + url + '" target="_blank" rel="noopener">Otvoriť</a></div>';
}
async function sha256(buf) {
  var h = await crypto.subtle.digest("SHA-256", buf);
  return Array.from(new Uint8Array(h)).map(function (x) { return x.toString(16).padStart(2, "0"); }).join("");
}

// ---------------------------------------------------------------- vykreslenie PDF (pdf.js sa načíta až tu)
var pdfjsSlub = null;
function pdfjs() {
  if (!pdfjsSlub) pdfjsSlub = import("./kniznice/pdfjs/pdf.min.js").then(function (m) {
    m.GlobalWorkerOptions.workerSrc = new URL("kniznice/pdfjs/pdf.worker.min.js", location.href).href;
    return m;
  });
  return pdfjsSlub;
}
async function vykresliPdf(buf, box) {
  var lib = await pdfjs();
  var doc = await lib.getDocument({ data: new Uint8Array(buf.slice(0)), standardFontDataUrl: new URL("kniznice/pdfjs/standard_fonts/", location.href).href, isEvalSupported: false }).promise;
  box.innerHTML = "";
  var sirka = Math.max(320, Math.min(box.clientWidth - 20, 900)), dpr = Math.min(2, window.devicePixelRatio || 1);
  for (var i = 1; i <= doc.numPages; i++) {
    var str = await doc.getPage(i), v0 = str.getViewport({ scale: 1 }), v = str.getViewport({ scale: (sirka / v0.width) * dpr });
    var c = document.createElement("canvas"); c.width = Math.round(v.width); c.height = Math.round(v.height);
    c.setAttribute("aria-label", "Strana " + i + " z " + doc.numPages);
    box.appendChild(c);
    await str.render({ canvasContext: c.getContext("2d"), viewport: v }).promise;
  }
  return doc.numPages;
}

// ---------------------------------------------------------------- podpisová plocha (prst, myš, pero)
function podpisovaPlocha(cv, priZmene) {
  var dpr = Math.max(1, Math.min(3, window.devicePixelRatio || 1)), g, tah = false, posl = null, prazdny = true;
  function priprav() {
    var w = Math.max(1, Math.round(cv.offsetWidth * dpr)), h = Math.max(1, Math.round(cv.offsetHeight * dpr));
    if (g && cv.width === w && cv.height === h) return;
    cv.width = w; cv.height = h; g = cv.getContext("2d");
    g.setTransform(dpr, 0, 0, dpr, 0, 0); g.lineWidth = 2.6; g.lineCap = "round"; g.lineJoin = "round"; g.strokeStyle = "#13254a"; g.fillStyle = "#13254a";
    prazdny = true;
  }
  priprav();
  function bod(e) { var r = cv.getBoundingClientRect(); return [(e.clientX - r.left) * (cv.offsetWidth / (r.width || 1)), (e.clientY - r.top) * (cv.offsetHeight / (r.height || 1))]; }
  cv.addEventListener("pointerdown", function (e) {
    e.preventDefault(); if (prazdny) priprav();
    try { cv.setPointerCapture(e.pointerId); } catch (x) { /* nevadí */ }
    tah = true; posl = bod(e); g.beginPath(); g.arc(posl[0], posl[1], 1.3, 0, Math.PI * 2); g.fill(); prazdny = false; priZmene();
  });
  cv.addEventListener("pointermove", function (e) {
    if (!tah) return; e.preventDefault();
    var b = bod(e); g.beginPath(); g.moveTo(posl[0], posl[1]); g.lineTo(b[0], b[1]); g.stroke(); posl = b;
  });
  ["pointerup", "pointercancel", "lostpointercapture"].forEach(function (t) { cv.addEventListener(t, function () { tah = false; }); });
  return {
    prazdny: function () { return prazdny; },
    vymaz: function () { g.setTransform(1, 0, 0, 1, 0, 0); g.clearRect(0, 0, cv.width, cv.height); g.setTransform(dpr, 0, 0, dpr, 0, 0); prazdny = true; priZmene(); },
    // PNG orezané na podpis (najviac 600 × 200 px); príliš malá čiarka nie je podpis
    data: function () {
      if (prazdny) return null;
      var W = cv.width, H = cv.height, px = g.getImageData(0, 0, W, H).data, x0 = W, y0 = H, x1 = -1, y1 = -1;
      for (var y = 0; y < H; y += 2) for (var x = 0; x < W; x += 2) if (px[(y * W + x) * 4 + 3] > 20) { if (x < x0) x0 = x; if (x > x1) x1 = x; if (y < y0) y0 = y; if (y > y1) y1 = y; }
      if (x1 < 0 || (x1 - x0 < 30 * dpr && y1 - y0 < 12 * dpr)) return null;
      var pad = 6 * dpr; x0 = Math.max(0, x0 - pad); y0 = Math.max(0, y0 - pad); x1 = Math.min(W, x1 + pad); y1 = Math.min(H, y1 + pad);
      var k = Math.min(1, 600 / (x1 - x0), 200 / (y1 - y0)), out = document.createElement("canvas");
      out.width = Math.max(1, Math.round((x1 - x0) * k)); out.height = Math.max(1, Math.round((y1 - y0) * k));
      out.getContext("2d").drawImage(cv, x0, y0, x1 - x0, y1 - y0, 0, 0, out.width, out.height);
      return out.toDataURL("image/png");
    },
  };
}

// ---------------------------------------------------------------- podpisovanie
function ludiaHtml(x) {
  if (!x.ostatni || !x.ostatni.length) return "";
  return '<div class="meta" style="margin-top:8px">Podpisujú aj:</div><div class="p-ludia">' + x.ostatni.map(function (o) {
    return '<span class="' + (o.podpisane ? "ano" : "") + '">' + (o.podpisane ? "✓ " : "○ ") + esc(o.meno) + "</span>"; }).join("") + "</div>";
}
async function hotove(x) {
  var bunka = "";
  if (x.stav === "podpisane" && x.podpisany_subor) {
    try { bunka = stiahniOdkaz(await stiahni(x.podpisany_subor), x.nazov + " (podpísané).pdf"); } catch (e) { bunka = ""; }
    return koniec("✅", "Dokument je podpísaný", "„" + esc(x.nazov) + "“ podpísali všetci" + (x.dokoncene ? " " + esc(cas(x.dokoncene)) : "") +
      ". Podpísané PDF sme poslali aj e-mailom. Pravosť overíte kódom <b>" + esc(kodPekne(x.kod)) + "</b>.", bunka);
  }
  var zost = (x.ostatni || []).filter(function (o) { return !o.podpisane; });
  koniec("✍️", "Ďakujeme, podpísali ste", zost.length ?
    "Dokument ešte musí podpísať " + zost.map(function (o) { return esc(o.meno); }).join(", ") + ". Keď ho podpíšu všetci, pošleme vám podpísané PDF e-mailom." :
    "Podpísali ste ako posledný. Podpísané PDF pripravujeme – o chvíľu vám príde e-mailom.", ludiaHtml(x));
}

async function podpisovanie() {
  var x;
  try { x = await T.rpc("podpis_info", { p_token: token }); }
  catch (e) { return koniec("⚠️", "Niečo sa pokazilo", "Skúste stránku otvoriť znova o chvíľu."); }
  if (!x) return koniec("🔗", "Odkaz nie je platný", "Skontrolujte, či ste ho otvorili celý, alebo sa ozvite maklérovi, ktorý vám ho poslal.");
  T.kancelaria(x.kancelaria_id, x.kanc);
  document.title = "Podpis: " + x.nazov;
  if (x.stav === "zrusene") return koniec("🚫", "Podpisovanie je zrušené", "Maklér tento dokument stiahol z podpisovania. Ak ste niečo čakali, ozvite sa mu.");
  if (x.stav === "podpisane" || (x.ja && x.ja.podpisane)) return hotove(x);

  obsah.innerHTML =
    '<section class="v-box p-hl"><div class="p-mk" id="mk"></div>' +
      '<span class="meta">Dokument na podpis' + (x.ponuka ? " · " + esc(x.ponuka) : "") + "</span><h1>" + esc(x.nazov) + "</h1>" +
      '<span class="meta">Podpisujete ako <b>' + esc(x.ja.meno) + "</b></span>" +
      (x.sprava ? '<p class="p-sprava">' + esc(x.sprava) + "</p>" : "") + ludiaHtml(x) + "</section>" +
    '<section class="v-box"><h2 class="p-krok" id="k1"><i>1</i>Prečítajte si dokument</h2><p class="meta" id="dok-pocet" style="margin:-4px 0 8px" hidden></p>' +
      '<div class="p-dok" id="dok"><div class="meta">Načítavam dokument…</div></div>' +
      '<div class="p-akcie" id="dok-akcie" hidden></div></section>' +
    '<section class="v-box"><h2 class="p-krok" id="k2"><i>2</i>Overenie e-mailom</h2>' +
      '<p style="margin:0 0 10px">Pošleme vám 6-miestny kód na e-mail <b>' + esc(x.ja.email) + "</b>. Tak overíme, že podpisujete naozaj vy.</p>" +
      '<button type="button" class="v-btn zlate" id="posli-kod">Poslať kód na e-mail</button>' +
      '<div id="kod-box" hidden><label class="meta" for="kod" style="display:block;margin:12px 0 6px">Kód z e-mailu (platí 15 minút)</label>' +
        '<div class="p-kod"><input id="kod" inputmode="numeric" autocomplete="one-time-code" maxlength="7" placeholder="••••••" aria-label="Overovací kód">' +
        '<button type="button" class="v-btn" id="znova" disabled>Poslať znova</button></div></div>' +
      '<div id="kod-info" class="meta" style="margin-top:8px"></div></section>' +
    '<section class="v-box"><h2 class="p-krok" id="k3"><i>3</i>Podpis</h2>' +
      '<p style="margin:0 0 10px">Podpíšte sa prstom (v počítači myšou) do rámčeka.</p>' +
      '<div class="p-pad"><canvas id="pad" aria-label="Podpisová plocha"></canvas><span class="ciara"></span><span class="ph" id="pad-ph">podpis</span></div>' +
      '<div class="p-akcie"><button type="button" class="v-btn" id="vymaz">Vymazať podpis</button></div>' +
      '<label class="p-suhlas"><input type="checkbox" id="suhlas"><span>Prečítal(a) som si dokument „' + esc(x.nazov) + '“ a súhlasím s jeho obsahom. Podpisujem ho elektronicky.</span></label>' +
      '<div class="chyba" id="chyba" hidden></div>' +
      '<button type="button" class="v-btn zlate" id="podpisat" style="width:100%;min-height:50px;justify-content:center;font-size:17px">Podpísať dokument</button>' +
      '<p class="p-pravne">Ide o jednoduchý elektronický podpis. K dokumentu sa zapíše čas podpisu, overenie e-mailom, IP adresa a druh zariadenia. ' +
      'Keď dokument podpíšu všetci, dostanete podpísané PDF e-mailom.</p></section>';

  if (x.makler) T.rpc("verejny_makler", { p_id: x.makler }).then(function (m) {
    var el = document.getElementById("mk");
    if (m && el) el.innerHTML = T.avatar(m, 52) + "<div><b>" + esc(m.meno_cele || m.meno) + '</b><span class="meta">' + esc([m.telefon, m.email].filter(Boolean).join(" · ")) + "</span></div>";
    else if (el) el.hidden = true;
  }).catch(function () { var el = document.getElementById("mk"); if (el) el.hidden = true; });
  else document.getElementById("mk").hidden = true;

  // 1 · dokument
  var dokBox = document.getElementById("dok"), dokAkcie = document.getElementById("dok-akcie");
  stiahni(x.subor).then(function (buf) {
    var url = URL.createObjectURL(new Blob([buf], { type: "application/pdf" }));
    dokAkcie.innerHTML = '<a class="v-btn" href="' + url + '" target="_blank" rel="noopener">Otvoriť celé PDF</a><a class="v-btn" href="' + url + '" download="' + esc(x.nazov) + '.pdf">⬇️ Stiahnuť</a>';
    dokAkcie.hidden = false;
    return vykresliPdf(buf, dokBox).then(function (n) {
      var pc = document.getElementById("dok-pocet");
      pc.textContent = n === 1 ? "Dokument má 1 stranu." : "Dokument má " + n + (n < 5 ? " strany" : " strán") + " – posúvajte nadol.";
      pc.hidden = false;
    }, function () { dokBox.innerHTML = '<div class="meta">Dokument sa tu nedá zobraziť – otvorte ho tlačidlom nižšie.</div>'; });
  }).catch(function () { dokBox.innerHTML = '<div class="meta">Dokument sa nepodarilo načítať. Skúste stránku obnoviť, alebo sa ozvite maklérovi.</div>'; });

  // 2 · kód
  var posliKod = document.getElementById("posli-kod"), znova = document.getElementById("znova"), kodBox = document.getElementById("kod-box"),
    kodInfo = document.getElementById("kod-info"), kod = document.getElementById("kod"), odpocet = null;
  function cakaj(s) {
    clearInterval(odpocet); znova.disabled = true;
    odpocet = setInterval(function () { s--; znova.textContent = s > 0 ? "Poslať znova (" + s + " s)" : "Poslať znova"; if (s <= 0) { clearInterval(odpocet); znova.disabled = false; } }, 1000);
  }
  function poslat(b) {
    b.disabled = true; kodInfo.className = "meta"; kodInfo.textContent = "Posielam kód…";
    funkcia({ akcia: "kod", t: token }).then(function (r) {
      posliKod.hidden = true; kodBox.hidden = false; kodInfo.className = "ok";
      kodInfo.textContent = "Kód sme poslali na " + (r.email || x.ja.email) + ". Ak ho nevidíte, pozrite aj priečinok Spam alebo Hromadné.";
      kod.focus(); cakaj(60);
    }, function (e) { b.disabled = false; kodInfo.className = "chyba"; kodInfo.textContent = e.message; });
  }
  posliKod.onclick = function () { poslat(posliKod); };
  znova.onclick = function () { poslat(znova); };
  if (x.ja.kod_plati) { posliKod.hidden = true; kodBox.hidden = false; kodInfo.textContent = "Kód sme vám už poslali e-mailom – zadajte ho alebo si nechajte poslať nový."; znova.disabled = false; }
  kod.addEventListener("input", function () { kod.value = kod.value.replace(/[^\d ]/g, "").slice(0, 7); });

  // 3 · podpis
  var pad = podpisovaPlocha(document.getElementById("pad"), function () { document.getElementById("pad-ph").hidden = !pad || !pad.prazdny(); });
  document.getElementById("vymaz").onclick = function () { pad.vymaz(); };
  var chyba = document.getElementById("chyba"), btn = document.getElementById("podpisat");
  function zle(t, el) { chyba.textContent = t; chyba.hidden = false; if (el) el.scrollIntoView({ block: "center", behavior: "smooth" }); }
  btn.onclick = async function () {
    chyba.hidden = true;
    var k = kod.value.replace(/\D/g, ""), png = pad.data();
    if (k.length !== 6) return zle(kodBox.hidden ? "Najprv si nechajte poslať overovací kód na e-mail (krok 2)." : "Zadajte 6-miestny kód z e-mailu (krok 2).", document.getElementById("k2"));
    if (!png) return zle("Podpíšte sa prstom do rámčeka.");
    if (!document.getElementById("suhlas").checked) return zle("Potvrďte, že ste si dokument prečítali a súhlasíte s ním.");
    btn.disabled = true; btn.textContent = "Podpisujem…";
    try {
      var r = await T.rpc("podpis_podpisat", { p_token: token, p_kod: k, p_podpis: png, p_suhlas: true });
      if (!r || r.chyba) { btn.disabled = false; btn.textContent = "Podpísať dokument"; return zle((r && r.chyba) || "Podpis sa nepodarilo uložiť."); }
      if (r.vsetci) {
        koniec("⏳", "Ďakujeme, podpísali ste", "Ste posledný, kto podpisoval. Pripravujeme podpísané PDF…");
        await funkcia({ akcia: "dokoncit", t: token }).catch(function () { /* dokončí ho plánovač */ });
      }
      hotove(await T.rpc("podpis_info", { p_token: token }));
    } catch (e) { btn.disabled = false; btn.textContent = "Podpísať dokument"; zle((e && e.message) || "Podpis sa nepodarilo uložiť. Skúste to znova."); }
  };
}

// ---------------------------------------------------------------- overenie pravosti
function overovanie() {
  document.getElementById("titul").textContent = "Overenie podpísaného dokumentu";
  document.title = "Overenie podpisu";
  obsah.innerHTML = '<section class="v-box p-over"><h1 style="font-family:var(--display);font-size:21px;margin:0 0 8px">Overenie pravosti</h1>' +
    '<p style="margin:0 0 10px">Kód nájdete v pätičke každej strany podpísaného PDF.</p>' +
    '<form id="f" class="p-kod"><input type="text" id="k" maxlength="9" placeholder="XXXX-XXXX" aria-label="Kód pravosti" value="' + esc(over || "") + '"><button class="v-btn zlate">Overiť</button></form>' +
    '<div id="vysl" style="margin-top:14px"></div></section>';
  var f = document.getElementById("f"), vysl = document.getElementById("vysl");
  f.onsubmit = function (e) {
    e.preventDefault();
    var k = document.getElementById("k").value;
    vysl.innerHTML = '<span class="meta">Overujem…</span>';
    T.rpc("podpis_overit", { p_kod: k }).then(function (r) {
      if (!r) { vysl.innerHTML = '<p class="chyba">Dokument s týmto kódom nepoznáme. Skontrolujte kód (8 znakov).</p>'; return; }
      T.kancelaria(r.kancelaria_id, r.kanc);
      vysl.innerHTML = '<p class="ok" style="margin:0">✓ Dokument podpísaný cez Realitného týpka</p>' +
        "<p style=\"margin:8px 0 0\"><b>" + esc(r.nazov) + "</b><br><span class=\"meta\">" + esc((r.kanc && (r.kanc.nazov || r.kanc.firma)) || "") +
        " · podpísali všetci " + esc(cas(r.dokoncene)) + "</span></p>" +
        '<div class="p-ludia">' + (r.strany || []).map(function (s) { return '<span class="ano">✓ ' + esc(s["iniciály"] || "") + " · " + esc(cas(s.podpisane)) + "</span>"; }).join("") + "</div>" +
        '<p class="meta" style="margin:14px 0 4px">Odtlačok podpísaného PDF (SHA-256):</p><div class="p-odt">' + esc(r.odtlacok || "") + "</div>" +
        '<p style="margin:14px 0 6px">Chcete skontrolovať, či je váš súbor ten istý? Vyberte ho – porovná sa priamo vo vašom zariadení, nikam sa neposiela.</p>' +
        '<input type="file" id="sub" accept="application/pdf,.pdf"><div id="zhoda" style="margin-top:8px"></div>';
      document.getElementById("sub").onchange = function (ev) {
        var file = ev.target.files && ev.target.files[0], z = document.getElementById("zhoda");
        if (!file) return;
        z.innerHTML = '<span class="meta">Porovnávam…</span>';
        file.arrayBuffer().then(sha256).then(function (h) {
          z.innerHTML = h === r.odtlacok ? '<p class="ok">✅ Súbor je presne ten podpísaný dokument.</p>'
            : h === r.odtlacok_povodny ? '<p class="meta">Toto je pôvodný dokument pred podpisom (bez záznamu o podpise).</p>'
            : '<p class="chyba">❌ Súbor sa od podpísaného dokumentu líši.</p>';
        }, function () { z.innerHTML = '<p class="chyba">Súbor sa nepodarilo prečítať.</p>'; });
      };
    }, function () { vysl.innerHTML = '<p class="chyba">Overenie sa nepodarilo. Skúste to znova.</p>'; });
  };
  if (over) f.requestSubmit ? f.requestSubmit() : f.onsubmit(new Event("submit"));
  else T.kancelaria(1);
}

if (over !== null) overovanie();
else if (token) podpisovanie();
else { T.kancelaria(1); koniec("🔗", "Odkaz nie je úplný", "Otvorte odkaz presne tak, ako vám prišiel – v e-maile alebo v správe od makléra."); }
