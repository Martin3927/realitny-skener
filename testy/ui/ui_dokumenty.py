import os, json, subprocess
from playwright.sync_api import sync_playwright
# Dokumenty: karta v menu aj na Prehľade, dve podrubriky Alpha, admin nahrá / premenuje / presunie / nahradí / zmaže PDF,
# maklér ich len číta – strany sú obrázky, bez odkazu na stiahnutie, bez kontextového menu a bez tlače (migrácia 173).
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()

def pdf(strany, nadpis):
    """Malé PDF s textom na každej strane (A4)."""
    obj=[]; kids=" ".join("%d 0 R" % (3+2*i) for i in range(strany))
    obj.append("<< /Type /Catalog /Pages 2 0 R >>")
    obj.append("<< /Type /Pages /Kids [%s] /Count %d >>" % (kids, strany))
    for i in range(strany):
        txt=("BT /F1 28 Tf 70 760 Td (%s) Tj 0 -40 Td /F1 18 Tf (Strana %d) Tj ET" % (nadpis, i+1)).encode("latin1")
        obj.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents %d 0 R /Resources << /Font << /F1 %d 0 R >> >> >>" % (4+2*i, 3+2*strany))
        obj.append(b"<< /Length %d >>\nstream\n" % len(txt) + txt + b"\nendstream")
    obj.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    out=b"%PDF-1.4\n"; pos=[]
    for n,o in enumerate(obj):
        pos.append(len(out)); o=o if isinstance(o,bytes) else o.encode("latin1")
        out+=b"%d 0 obj\n" % (n+1) + o + b"\nendobj\n"
    x=len(out)
    out+=b"xref\n0 %d\n0000000000 65535 f \n" % (len(obj)+1) + b"".join(b"%010d 00000 n \n" % p for p in pos)
    out+=b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(obj)+1, x)
    return out
os.makedirs("/tmp/typek-dok", exist_ok=True)
open("/tmp/typek-dok/Manual_skenera.pdf","wb").write(pdf(6, "Manual Realitny skener"))
open("/tmp/typek-dok/Telefonaty.pdf","wb").write(pdf(2, "Telefonaty"))
open("/tmp/typek-dok/Manual_v2.pdf","wb").write(pdf(9, "Manual verzia 2"))
open("/tmp/typek-dok/nie-pdf.pdf","wb").write(b"toto nie je pdf")

# úložisko „dokumenty“ v pamäti testu (brána ho len napodobňuje prázdnymi odpoveďami)
ULOZ={}; stiahnute=[]
def uloz(route, req):
    u=req.url.split("?")[0]; cesta=u.split("/storage/v1/object/dokumenty",1)[1].lstrip("/")
    if req.method=="POST" and cesta:
        ULOZ[cesta]=req.post_data_buffer
        sql("insert into storage.objects (bucket_id, name) values ('dokumenty', '%s') on conflict do nothing" % cesta.replace("'","''"))
        return route.fulfill(status=200, content_type="application/json", body=json.dumps({"Key":"dokumenty/"+cesta}))
    if req.method=="GET" and cesta:
        stiahnute.append(cesta)
        if cesta in ULOZ: return route.fulfill(status=200, content_type="application/pdf", body=ULOZ[cesta])
        return route.fulfill(status=400, content_type="application/json", body=json.dumps({"statusCode":"404","error":"not_found","message":"Object not found"}))
    if req.method=="DELETE":
        for c in json.loads(req.post_data or "{}").get("prefixes",[]): ULOZ.pop(c, None)
        return route.fulfill(status=200, content_type="application/json", body="[]")
    return route.fulfill(status=200, content_type="application/json", body="{}")

def prihlas(b, vp, email, mobil=False):
    ctx=b.new_context(viewport=vp, is_mobile=mobil, has_touch=mobil, device_scale_factor=2 if mobil else 1)
    pg=ctx.new_page(); pg.on("pageerror", lambda e: errs.append(str(e))); pg.on("dialog", lambda d: d.accept())
    pg.route("**/storage/v1/object/dokumenty**", uloz)
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",email); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1500); return pg
def nakreslene(pg): return pg.locator(".dok-strana.hotova canvas").count()

# zamknutý Školiaci program (migrácia 192) skúša ui_dokumenty_zamknute.py – tu len základ z migrácie 173
sql("delete from dokumenty_rubriky where kancelaria_id = 1 and nazov = 'Školiaci program'")
with sync_playwright() as p:
    b=p.chromium.launch()
    # ---------------------------------------------------------------- administrátor
    pg=prihlas(b, {"width":1300,"height":900}, "admin@test.sk")
    check("karta Dokumenty v bočnom menu (skupina Tím)", pg.locator('.bocne .menu-skup:has(.menu-skup-n:text-is("Tím")) [data-tab="dokumenty"]').count()==1)
    check("dlaždica na Prehľade", pg.locator('[data-domov="dokumenty"]').count()==1)
    pg.click('.bocne [data-tab="dokumenty"]'); pg.wait_for_selector(".dok-box .dok-rubriky", timeout=10000)
    t=pg.inner_text(".dok-rubriky")
    check("dve podrubriky v poradí", t.index("Manuál Týpka – Realitný skener") < t.index("Telefonáty pre maklérov"))
    check("prázdne podrubriky", t.count("Zatiaľ prázdne")==2)
    check("admin vidí + Nová podrubrika", pg.locator('[data-dok="nova-rub"]').count()==1)
    pg.locator(".dok-box").screenshot(path=SH+"dokumenty_prehlad.png")
    # nová podrubrika s ikonou
    pg.click('[data-dok="nova-rub"]'); pg.fill('.dok-form [name="nazov"]', "Zmluvy a vzory"); pg.fill('.dok-form [name="popis"]', "Vzory dohôd")
    pg.click('.dok-ikony label:has(input[value="zmluva"])'); pg.click('.dok-form button[type=submit]')
    pg.wait_for_selector(".dok-rub-detail", timeout=8000)
    check("po založení sa otvorí nová podrubrika", "Zmluvy a vzory" in pg.inner_text(".dok-rub-detail h3"))
    check("ikona uložená", sql("select ikona from dokumenty_rubriky where nazov = 'Zmluvy a vzory'")=="zmluva")
    pg.click('[data-dok="spat"]'); pg.wait_for_selector(".dok-rubriky")
    check("tri podrubriky", pg.locator(".dok-rub").count()==3)
    # poradie šípkou: Telefonáty dopredu
    pg.locator('.dok-rub', has_text="Telefonáty").locator('[data-dok-posun="-1"]').click(); pg.wait_for_timeout(900)
    check("poradie podrubrík zmenené", pg.locator(".dok-rub").first.inner_text().startswith("Telefonáty") or "Telefonáty" in pg.locator(".dok-rub").first.inner_text())
    check("poradie uložené", sql("select string_agg(nazov, '|' order by poradie) from dokumenty_rubriky").startswith("Telefonáty"))
    # nahrať PDF do Manuálu
    pg.locator('.dok-rub', has_text="Manuál Týpka").locator(".dok-rub-otvor").click(); pg.wait_for_selector(".dok-rub-detail")
    check("prázdna podrubrika pre admina", "Nahraj sem prvé PDF" in pg.inner_text(".dok-rub-detail"))
    pg.set_input_files("[data-dok-nahraj]", ["/tmp/typek-dok/Manual_skenera.pdf", "/tmp/typek-dok/nie-pdf.pdf"])
    pg.wait_for_selector(".dok-pol", timeout=20000); pg.wait_for_timeout(800)
    check("PDF nahraté a zapísané", pg.locator(".dok-pol").count()==1 and sql("select count(*) from dokumenty")=="1")
    check("názov zo súboru", "Manual skenera" in pg.inner_text(".dok-pol"))
    check("počet strán", "6 strán" in pg.inner_text(".dok-pol"))
    check("súbor v úložisku kancelárie", sql("select cesta from dokumenty").startswith("1/") and len(ULOZ)==1)
    check("nie-PDF odmietnuté", "nie je PDF" in (pg.inner_text("#toast") if pg.locator("#toast:not([hidden])").count() else "") or sql("select count(*) from dokumenty")=="1")
    # premenovať
    pg.click("[data-dok-uprav]"); pg.fill('.dok-form-pol [name="nazov"]', "Realitný skener – návod"); pg.fill('.dok-form-pol [name="popis"]', "Prevzatie, hovor, SMS")
    pg.click(".dok-form-pol button[type=submit]"); pg.wait_for_timeout(900)
    check("premenované", "Realitný skener – návod" in pg.inner_text(".dok-pol") and "Prevzatie, hovor, SMS" in pg.inner_text(".dok-pol"))
    pg.locator(".dok-box").screenshot(path=SH+"dokumenty_rubrika_admin.png")
    # nahrať do Telefonátov a presunúť
    pg.click('[data-dok="spat"]'); pg.wait_for_selector(".dok-rubriky")
    pg.locator('.dok-rub', has_text="Zmluvy a vzory").locator(".dok-rub-otvor").click(); pg.wait_for_selector(".dok-rub-detail")
    pg.set_input_files("[data-dok-nahraj]", "/tmp/typek-dok/Telefonaty.pdf"); pg.wait_for_selector(".dok-pol", timeout=20000); pg.wait_for_timeout(500)
    pg.click("[data-dok-uprav]"); pg.select_option('.dok-form-pol [name="rubrika_id"]', label="Telefonáty pre maklérov")
    pg.click(".dok-form-pol button[type=submit]"); pg.wait_for_timeout(1000)
    check("presunuté do Telefonátov", pg.locator(".dok-pol").count()==0 and sql("select r.nazov from dokumenty d join dokumenty_rubriky r on r.id = d.rubrika_id where d.nazov = 'Telefonaty'")=="Telefonáty pre maklérov")
    # zmazať prázdnu podrubriku
    pg.click('[data-dok="zmaz-rub"]'); pg.wait_for_selector(".dok-rubriky", timeout=8000)
    check("podrubrika zmazaná", pg.locator(".dok-rub").count()==2)
    check("počty na dlaždiciach", "1 dokument" in pg.locator('.dok-rub', has_text="Telefonáty").inner_text())
    # nahradiť PDF novou verziou
    pg.locator('.dok-rub', has_text="Manuál Týpka").locator(".dok-rub-otvor").click(); pg.wait_for_selector(".dok-pol")
    stara=sql("select cesta from dokumenty where nazov like 'Realitný skener%'")
    pg.set_input_files("[data-dok-nahrad]", "/tmp/typek-dok/Manual_v2.pdf"); pg.wait_for_timeout(2500)
    nova=sql("select cesta from dokumenty where nazov like 'Realitný skener%'")
    check("nahradené – názov ostal, nová verzia", nova!=stara and "9 strán" in pg.inner_text(".dok-pol") and "Realitný skener – návod" in pg.inner_text(".dok-pol"))
    check("stará verzia zmazaná z úložiska", stara not in ULOZ and nova in ULOZ)
    pg.close()

    # ---------------------------------------------------------------- maklérka Jana – len číta
    pg=prihlas(b, {"width":1300,"height":900}, "jana@test.sk")
    check("maklér má kartu Dokumenty", pg.locator('.bocne [data-tab="dokumenty"]').count()==1)
    pg.click('[data-domov="dokumenty"]'); pg.wait_for_selector(".dok-rubriky", timeout=10000)
    check("maklér nevidí tlačidlá admina", pg.locator('[data-dok="nova-rub"], [data-dok-posun]').count()==0)
    pg.locator('.dok-rub', has_text="Manuál Týpka").locator(".dok-rub-otvor").click(); pg.wait_for_selector(".dok-pol")
    check("maklér nevidí nahrávanie ani úpravy", pg.locator("[data-dok-nahraj], [data-dok-uprav], [data-dok-zmaz], [data-dok-nahrad], [data-dok='zmaz-rub']").count()==0)
    pg.click("[data-dok-citaj]"); pg.wait_for_selector(".dok-citac .dok-strana", timeout=20000)
    pg.wait_for_function("document.querySelectorAll('.dok-strana.hotova canvas').length >= 1", timeout=20000)
    check("strany ako obrázky", pg.locator(".dok-strana").count()==9 and nakreslene(pg)>=1)
    check("počítadlo strán", "Strana 1 / 9" in pg.inner_text(".dok-strana-n"))
    check("vodotlač s menom na strane", pg.locator(".dok-strana.hotova canvas[data-vodotlac]").count()>=1 and "označené tvojím menom" in pg.inner_text(".dok-pata"))
    check("vodotlač je v obrázku (sivé pixely mimo textu PDF)", pg.evaluate("""() => { var c = document.querySelector('.dok-strana.hotova canvas'), x = c.getContext('2d');
        var d = x.getImageData(0, Math.round(c.height * .55), c.width, Math.round(c.height * .3)).data, n = 0;
        for (var i = 0; i < d.length; i += 4) if (d[i] < 245 && Math.abs(d[i] - d[i+2]) < 30) n++;
        return n > 500; }"""))
    check("žiadny odkaz na stiahnutie", pg.locator(".dok-citac a, .dok-citac [download], .dok-citac iframe, .dok-citac embed, .dok-citac object").count()==0)
    check("adresa PDF nie je v stránke", stiahnute and stiahnute[-1] not in pg.content())
    check("text sa nedá označiť", pg.evaluate("getComputedStyle(document.querySelector('.dok-citac')).userSelect")=="none")
    check("kontextové menu je vypnuté", pg.evaluate("""() => { var e = new MouseEvent('contextmenu', {bubbles:true, cancelable:true});
        return !document.querySelector('.dok-strana').dispatchEvent(e); }"""))
    check("tlač je vypnutá", pg.evaluate("document.body.classList.contains('dok-citam')"))
    pg.emulate_media(media="print"); pg.wait_for_timeout(200)
    check("pri tlači sa strany neukážu", pg.evaluate("getComputedStyle(document.querySelector('.dok-strana')).display")=="none")
    pg.emulate_media(media="screen")
    pg.keyboard.press("Control+s"); pg.wait_for_timeout(300)
    check("Ctrl+S len upozorní", "len čítať" in pg.inner_text("#toast"))
    pg.screenshot(path=SH+"dokumenty_citacka.png")
    # zväčšenie
    w1=pg.evaluate("document.querySelector('.dok-strana').getBoundingClientRect().width")
    pg.click('[data-dok-zoom="+"]'); pg.wait_for_timeout(600)
    w2=pg.evaluate("document.querySelector('.dok-strana').getBoundingClientRect().width")
    check("zväčšenie strán", w2 > w1*1.15 and "125 %" in pg.inner_text('[data-dok-zoom="0"]'))
    pg.click('[data-dok-zoom="0"]'); pg.wait_for_timeout(300)
    # posun na koniec: strany sa dokresľujú, počítadlo ide s nimi
    pg.evaluate("document.querySelector('.dok-strana[data-s=\"9\"]').scrollIntoView()"); pg.wait_for_timeout(1500)
    check("posledná strana nakreslená", pg.locator('.dok-strana[data-s="9"].hotova canvas').count()==1)
    check("počítadlo na poslednej strane", "Strana 9 / 9" in pg.inner_text(".dok-strana-n") or "Strana 8 / 9" in pg.inner_text(".dok-strana-n"))
    check("vzdialené strany sa uvoľnia (pamäť)", pg.locator('.dok-strana[data-s="1"] canvas').count()==0)
    # späť v prehliadači: čítačka → podrubrika → prehľad
    pg.go_back(); pg.wait_for_selector(".dok-rub-detail", timeout=8000)
    check("Späť z čítačky do podrubriky", pg.locator(".dok-citac").count()==0 and not pg.evaluate("document.body.classList.contains('dok-citam')"))
    pg.go_back(); pg.wait_for_selector(".dok-rubriky", timeout=8000)
    check("Späť na prehľad dokumentov", pg.locator(".dok-rub").count()==2)
    # Telefonáty: jeden dokument
    pg.locator('.dok-rub', has_text="Telefonáty").locator(".dok-rub-otvor").click(); pg.click("[data-dok-citaj]")
    pg.wait_for_function("document.querySelectorAll('.dok-strana.hotova canvas').length >= 2", timeout=20000)
    check("Telefonáty – 2 strany", pg.locator(".dok-strana").count()==2)
    pg.click('[data-dok="spat-rub"]'); pg.wait_for_selector(".dok-rub-detail")
    # iná sekcia a späť cez menu – vždy prehľad
    pg.click('.bocne [data-tab="kalendar"]'); pg.wait_for_timeout(500); pg.click('.bocne [data-tab="dokumenty"]'); pg.wait_for_selector(".dok-rubriky")
    check("z inej sekcie na prehľad dokumentov", pg.locator(".dok-rub-detail").count()==0)
    # maklér cez databázu nič nezmení
    pg.close()

    # ---------------------------------------------------------------- mobil
    pg=prihlas(b, {"width":390,"height":844}, "jana@test.sk", mobil=True)
    pg.goto(URL+"#dokumenty"); pg.wait_for_selector(".dok-rubriky", timeout=10000); pg.wait_for_timeout(400)
    check("mobil: podrubriky pod sebou", pg.evaluate("(() => { var r = document.querySelectorAll('.dok-rub'); return r[1].getBoundingClientRect().top > r[0].getBoundingClientRect().bottom - 1; })()"))
    check("mobil: bez vodorovného posunu", pg.evaluate("document.documentElement.scrollWidth <= window.innerWidth + 1"))
    pg.screenshot(path=SH+"dokumenty_mobil_prehlad.png")
    pg.locator('.dok-rub', has_text="Manuál Týpka").locator(".dok-rub-otvor").click(); pg.click("[data-dok-citaj]")
    pg.wait_for_function("document.querySelectorAll('.dok-strana.hotova canvas').length >= 1", timeout=20000); pg.wait_for_timeout(300)
    sir=pg.evaluate("document.querySelector('.dok-strana').getBoundingClientRect().width")
    check("mobil: strana na šírku obrazovky", 300 <= sir <= 390)
    check("mobil: ostré strany (2× hustota)", pg.evaluate("document.querySelector('.dok-strana canvas').width") >= sir*1.9)
    check("mobil: bez vodorovného posunu v čítačke", pg.evaluate("document.documentElement.scrollWidth <= window.innerWidth + 1"))
    pg.evaluate("window.scrollBy(0, 400)"); pg.wait_for_timeout(300)
    check("mobil: lišta čítačky ostáva hore", pg.evaluate("document.querySelector('.dok-lista').getBoundingClientRect().top") <= 1)
    check("mobil: lišta čítačky v jednom riadku", pg.evaluate("document.querySelector('.dok-lista').getBoundingClientRect().height") < 64)
    check("mobil: počítadlo strán vidno", pg.locator(".dok-strana-n").is_visible() and "/ 9" in pg.inner_text(".dok-strana-n"))
    pg.click('[data-dok-zoom="+"]'); pg.wait_for_timeout(500)
    check("mobil: zväčšenie sa dá posúvať do strany", pg.evaluate("(() => { var s = document.querySelector('.dok-strany'); return s.scrollWidth > s.clientWidth + 20; })()"))
    check("mobil: stránka sa pritom nerozšíri", pg.evaluate("document.documentElement.scrollWidth <= window.innerWidth + 1"))
    pg.click('[data-dok-zoom="-"]'); pg.wait_for_timeout(300)
    pg.screenshot(path=SH+"dokumenty_mobil_citacka.png")
    pg.close()

    # ---------------------------------------------------------------- chýbajúci súbor: zrozumiteľná chyba, nie pád
    sql("insert into dokumenty (kancelaria_id, rubrika_id, nazov, cesta, strany) select 1, id, 'Chýbajúci', '1/chyba000-0000.pdf', 1 from dokumenty_rubriky where nazov like 'Manuál%'")
    pg=prihlas(b, {"width":1300,"height":900}, "jana@test.sk")
    pg.goto(URL+"#dokumenty"); pg.wait_for_selector(".dok-rubriky", timeout=10000)
    pg.locator('.dok-rub', has_text="Manuál Týpka").locator(".dok-rub-otvor").click(); pg.locator(".dok-pol", has_text="Chýbajúci").locator("[data-dok-citaj]").click()
    pg.wait_for_selector(".dok-citac .empty", timeout=10000)
    check("chýbajúci súbor: hláška a Skúsiť znova", "nepodarilo otvoriť" in pg.inner_text(".dok-citac") and pg.locator('[data-dok="znova"]').count()==1)
    pg.close()
    sql("delete from dokumenty where nazov = 'Chýbajúci'")

    # ---------------------------------------------------------------- tmavý režim, admin: zmazať dokument
    pg=prihlas(b, {"width":1300,"height":900}, "admin@test.sk")
    pg.evaluate("document.documentElement.dataset.theme='dark'")
    pg.goto(URL+"#dokumenty"); pg.wait_for_selector(".dok-rubriky", timeout=10000)
    pg.locator('.dok-rub', has_text="Telefonáty").locator(".dok-rub-otvor").click(); pg.wait_for_selector(".dok-pol")
    pg.locator(".dok-box").screenshot(path=SH+"dokumenty_tmavy.png")
    cesta=sql("select cesta from dokumenty where nazov = 'Telefonaty'")
    pg.click("[data-dok-zmaz]"); pg.wait_for_timeout(1200)
    check("dokument zmazaný aj zo zoznamu", pg.locator(".dok-pol").count()==0 and sql("select count(*) from dokumenty where nazov = 'Telefonaty'")=="0")
    check("súbor zmazaný z úložiska", cesta not in ULOZ)
    pg.close()
    b.close()

for x in ok: print(x)
print("chyby JS:", errs if errs else "bez chýb JS")
