import os, subprocess, urllib.parse, hashlib
from playwright.sync_api import sync_playwright
# Podpis na diaľku: maklérka pošle dohodu (PDF) na podpis z detailu ponuky, klient na stránke podpis.html vidí dokument
# (pdf.js), overí sa kódom a podpíše prstom; po dokončení je dohoda v ponuke podpísaná; overenie pravosti kódom.
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def stranka(n): return URL.replace("index.html", n)
JANA="22222222-2222-2222-2222-222222222222"
sql("""insert into nehnutelnosti (makler_id, nazov, stav, transakcia, kategoria, typ, cena, obec, okres, ulica, historia_cien)
       values ('%s', 'Byt Podpis Levoča', 'aktivne', 'predaj', 'byty', '3-izbový byt', 129000, 'Levoča', 'Levoča', 'Nová', '[]')""" % JANA)
BYT=sql("select id from nehnutelnosti where nazov = 'Byt Podpis Levoča'")
sql("""insert into nehnutelnosti_interne (nehnutelnost_id, majitel_meno, majitel_telefon, majitel_email, spoluvlastnici)
       values (%s, 'Ján Majiteľ', '0905 111 222', 'jan@example.sk', '[{"meno":"Eva Majiteľová","email":"eva@example.sk","telefon":"0905 333 444","podiel":"1/2"}]')""" % BYT)

def pdf(strany=2):
    # malé platné PDF s textom na každej strane
    obj=["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [%s] /Count %d >>" % (" ".join("%d 0 R" % (4 + i * 2) for i in range(strany)), strany),
         "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    for i in range(strany):
        obsah=("BT /F1 22 Tf 60 760 Td (Dohoda o sprostredkovani - strana %d) Tj ET" % (i + 1)).encode()
        obj.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 3 0 R >> >> /Contents %d 0 R >>" % (5 + i * 2))
        obj.append("<< /Length %d >>\nstream\n%s\nendstream" % (len(obsah), obsah.decode()))
    out=b"%PDF-1.4\n"; poz=[]
    for i, o in enumerate(obj):
        poz.append(len(out)); out += ("%d 0 obj\n%s\nendobj\n" % (i + 1, o)).encode()
    x=len(out); out += ("xref\n0 %d\n0000000000 65535 f \n" % (len(obj) + 1)).encode() + b"".join(("%010d 00000 n \n" % q).encode() for q in poz)
    out += ("trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(obj) + 1, x)).encode()
    return out
PDF=pdf(2)
def detail(pg):
    pg.goto(URL); pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1200)
    pg.goto(URL+"#nehnutelnosti/"+BYT); pg.wait_for_selector("#pd-podpisy-n .podpis-riadok", timeout=15000); pg.wait_for_timeout(500)
def podpis(pg, sel):
    bx=pg.locator(sel).bounding_box(); x=bx["x"]; y=bx["y"]+bx["height"]/2
    pg.mouse.move(x+30, y); pg.mouse.down()
    for i in range(1, 14): pg.mouse.move(x+30+i*16, y+(14 if i % 2 else -14), steps=2)
    pg.mouse.up()

with sync_playwright() as p:
    b=p.chromium.launch()
    pj=b.new_context(viewport={"width":1300,"height":900}).new_page(); pj.on("pageerror", lambda e: errs.append(str(e)))
    pj.on("dialog", lambda d: d.accept())
    pj.goto(URL); pj.wait_for_selector("#l-email"); pj.fill("#l-email","jana@test.sk"); pj.fill("#l-heslo","Test12345"); pj.click("#f-login button[type=submit]")
    pj.wait_for_selector("#obsah", timeout=20000); pj.wait_for_timeout(1500)
    pj.goto(URL+"#nehnutelnosti/"+BYT); pj.wait_for_selector("#pd-podpisy-n", timeout=15000); pj.wait_for_timeout(800)
    check("sekcia podpisu na diaľku pri ponuke", "Podpis na diaľku" in pj.inner_text("#pd-podpisy-n") and "overí sa kódom" in pj.inner_text("#pd-podpisy-n"))
    pj.click("[data-podpis-novy]"); pj.wait_for_selector("#podpis-okno", timeout=8000)
    f="#podpis-okno "
    check("predvolený druh a názov", pj.input_value(f+'[name="druh"]') == "sprostredkovanie" and pj.input_value(f+'[name="nazov"]').startswith("Dohoda o sprostredkovaní – "))
    check("predvyplnený majiteľ a spoluvlastníčka", pj.locator(f+".podpis-strana").count() == 2 and pj.input_value(f+'.podpis-strana[data-i="0"] [name="email"]') == "jan@example.sk"
          and pj.input_value(f+'.podpis-strana[data-i="1"] [name="meno"]') == "Eva Majiteľová")
    pj.click(f+'[type="submit"]'); pj.wait_for_timeout(300)
    check("bez PDF sa neodošle", "Vyber PDF" in pj.inner_text(f+"#podpis-chyba"))
    pj.set_input_files(f+'[name="subor"]', {"name": "zly.pdf", "mimeType": "application/pdf", "buffer": b"nie je pdf"})
    pj.click(f+'[type="submit"]'); pj.wait_for_timeout(300)
    check("neplatné PDF sa neodošle", "nie je platné PDF" in pj.inner_text(f+"#podpis-chyba"))
    pj.set_input_files(f+'[name="subor"]', {"name": "Dohoda.pdf", "mimeType": "application/pdf", "buffer": PDF})
    pj.fill(f+'.podpis-strana[data-i="1"] [name="email"]', "zly-email"); pj.click(f+'[type="submit"]'); pj.wait_for_timeout(300)
    check("zlý e-mail podpisujúceho", "Doplň správny e-mail pre Eva Majiteľová" in pj.inner_text(f+"#podpis-chyba"))
    pj.click(f+'[data-odober="1"]')
    check("spoluvlastníčka odobratá", pj.locator(f+".podpis-strana").count() == 1)
    pj.fill(f+'[name="sprava"]', "Dobrý deň, posielam dohodu, ako sme sa dohodli.")
    pj.uncheck(f+'[name="pozvat"]')
    pj.locator(f+".podpis-karta").screenshot(path=SH+"podpis_dialog.png")
    pj.click(f+'[type="submit"]'); pj.wait_for_selector("#podpis-okno", state="detached", timeout=10000); pj.wait_for_timeout(1000)
    r=sql("select stav, druh, (select count(*) from podpisy_strany s where s.podpis_id = p.id), sprava from podpisy p")
    check("v databáze čaká na podpis (%s)" % r, r == "caka|sprostredkovanie|1|Dobrý deň, posielam dohodu, ako sme sa dohodli.")
    check("PDF je v úložisku", sql("select count(*) from storage.objects o join podpisy p on o.name = p.subor where o.bucket_id = 'podpisy'") == "1")
    tok=sql("select token from podpisy_strany")
    sek=pj.inner_text("#pd-podpisy-n")
    check("v zozname čaká (0 z 1)", "Čaká · podpísali 0 z 1" in sek and "Ján Majiteľ" in sek and "odkaz ešte neotvoril" in sek)
    wa=urllib.parse.unquote(pj.get_attribute('#pd-podpisy-n a.wa', "href") or "")
    check("WhatsApp s odkazom na podpis", "421905111222" in wa and ("podpis.html?t="+tok) in wa and "overovací kód" in wa)
    pj.click("[data-podpis-zaznam]"); pj.wait_for_timeout(300)
    check("priebeh podpisovania", "Odoslaný na podpis" in pj.inner_text("#pd-podpisy-n .podpis-zaznam"))
    pj.locator("#pd-podpisy-n").screenshot(path=SH+"podpis_sekcia_caka.png")

    # klient na mobile
    pk=b.new_context(viewport={"width":390,"height":844}, has_touch=True).new_page(); pk.on("pageerror", lambda e: errs.append(str(e)))
    pk.goto(stranka("podpis.html?t="+tok)); pk.wait_for_selector("#dok canvas", timeout=20000); pk.wait_for_timeout(800)
    t=pk.inner_text("#obsah")
    check("stránka: názov, meno, skrytý e-mail, správa", "Dohoda o sprostredkovaní" in t and "Ján Majiteľ" in t and "j***@e***.sk" in t and "posielam dohodu" in t)
    check("stránka: PDF vykreslené (2 strany)", pk.locator("#dok canvas").count() == 2 and "2 strany" in pk.inner_text("#dok-pocet"))
    check("stránka bez posúvania do strany", pk.evaluate("document.documentElement.scrollWidth") <= 390)
    check("otvorenie odkazu zapísané", sql("select otvorene is not null from podpisy_strany") == "t")
    pk.click("#posli-kod"); pk.wait_for_selector("#kod-box:not([hidden])", timeout=8000)
    sql("select _podpis_kod_ulozit('%s', '%s', null, null)" % (tok, hashlib.sha256((tok + ":123456").encode()).hexdigest()))
    pk.click("#podpisat"); pk.wait_for_timeout(300)
    check("bez kódu nepodpíše", "6-miestny kód" in pk.inner_text("#chyba"))
    pk.fill("#kod", "123 456"); pk.click("#podpisat"); pk.wait_for_timeout(300)
    check("bez podpisu nepodpíše", "Podpíšte sa" in pk.inner_text("#chyba"))
    pk.locator("#pad").scroll_into_view_if_needed(); podpis(pk, "#pad")
    pk.click("#podpisat"); pk.wait_for_timeout(300)
    check("bez súhlasu nepodpíše", "Potvrďte" in pk.inner_text("#chyba"))
    pk.check("#suhlas")
    pk.screenshot(path=SH+"podpis_stranka_mobil.png", full_page=True)
    pk.fill("#kod", "654321"); pk.click("#podpisat"); pk.wait_for_timeout(800)
    check("zlý kód", "Kód nie je správny" in pk.inner_text("#chyba"))
    pk.fill("#kod", "123456"); pk.click("#podpisat"); pk.wait_for_selector(".p-koniec", timeout=10000); pk.wait_for_timeout(600)
    check("po podpise poďakovanie", "Ďakujeme, podpísali ste" in pk.inner_text("#obsah") and "pripravujeme" in pk.inner_text("#obsah"))
    r=sql("select podpisane is not null, podpis like 'data:image/png;base64,%', kod_pokusy from podpisy_strany")
    check("podpis uložený (%s)" % r, r == "t|t|1")
    pk.screenshot(path=SH+"podpis_hotovo_mobil.png")

    # maklérka: čaká sa na PDF, potom (ako po funkcii „podpis“) je podpísané a dohoda v ponuke podpísaná
    detail(pj)
    check("u makléra: pripravuje sa PDF + Dokončiť teraz", "Pripravuje sa PDF" in pj.inner_text("#pd-podpisy-n") and pj.locator("[data-podpis-dokoncit]").count() == 1)
    check("zvonček o podpise", sql("select count(*) from pripomienky where podpis_id is not null and poznamka like '✍️ Ján Majiteľ podpísal(a)%podpísali všetci%'") == "1")
    sql("""select _podpis_dokoncene(id, jsonb_build_object('subor', kancelaria_id || '/' || token || '/podpisany.pdf', 'odtlacok', repeat('b', 64),
           'odtlacok_povodny', repeat('a', 64), 'ponuka_cesta', '%s/podpis-' || kod || '.pdf')) from podpisy""" % JANA)
    detail(pj)
    sek=pj.inner_text("#pd-podpisy-n")
    check("u makléra: podpísané, PDF a kód", "✓ Podpísané" in sek and pj.locator("#pd-podpisy-n [data-podpis-pdf]").count() == 2 and "Poslať PDF znova" in sek)
    interne=pj.inner_text(".pd-interne")
    check("dohoda o sprostredkovaní v ponuke podpísaná s PDF", "Dohoda o sprostredkovaní" in interne and "✓" in interne and "(podpísané).pdf" in interne)
    pj.locator("#pd-podpisy-n").screenshot(path=SH+"podpis_sekcia_podpisane.png")
    # stránka klienta po dokončení + overenie pravosti
    pk.goto(stranka("podpis.html?t="+tok)); pk.wait_for_selector(".p-koniec", timeout=10000)
    kod=sql("select kod from podpisy")
    check("klient vidí podpísaný dokument a kód", "Dokument je podpísaný" in pk.inner_text("#obsah") and (kod[:4] + "-" + kod[4:]) in pk.inner_text("#obsah"))
    pk.goto(stranka("podpis.html?over="+kod[:4]+"-"+kod[4:])); pk.wait_for_selector("#vysl .ok", timeout=10000)
    t=pk.inner_text("#vysl")
    check("overenie pravosti: dokument, iniciály, odtlačok", "Dohoda o sprostredkovaní" in t and "J. M." in t and "b" * 64 in t and "Ján" not in t)
    pk.goto(stranka("podpis.html?over=ZZZZZZZZ")); pk.wait_for_selector("#vysl .chyba", timeout=10000)
    check("neznámy kód pravosti", "nepoznáme" in pk.inner_text("#vysl"))
    pk.goto(stranka("podpis.html?t=" + "0" * 48)); pk.wait_for_selector(".p-koniec", timeout=10000)
    check("neplatný odkaz", "Odkaz nie je platný" in pk.inner_text("#obsah"))
    b.close()
print("\n".join(ok)); print("JS chyby:", errs[:5] if errs else "bez chýb JS")
