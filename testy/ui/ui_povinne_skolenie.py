import os, subprocess
from playwright.sync_api import sync_playwright
# Povinné školenie (migrácia 195): okno nepustí ďalej, kým maklér neprečíta manuál po poslednú stranu, nepotvrdí
# „Prečítal som si“ a nezloží test; po neúspechu späť k manuálu; počas testu sa manuál zavrie aj v inom okne.
# Otázky sú vymyslené – skutočné testy sú len v produkčnej databáze.
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
JANA="22222222-2222-2222-2222-222222222222"; PETER="33333333-3333-3333-3333-333333333333"; ADMIN="11111111-1111-1111-1111-111111111111"
def pdf(strany):
    obj=[]; kids=" ".join("%d 0 R" % (3+2*i) for i in range(strany))
    obj.append("<< /Type /Catalog /Pages 2 0 R >>"); obj.append("<< /Type /Pages /Kids [%s] /Count %d >>" % (kids, strany))
    for i in range(strany):
        txt=("BT /F1 28 Tf 70 760 Td (AML manual) Tj 0 -40 Td /F1 18 Tf (Strana %d) Tj ET" % (i+1)).encode("latin1")
        obj.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents %d 0 R /Resources << /Font << /F1 %d 0 R >> >> >>" % (4+2*i, 3+2*strany))
        obj.append(b"<< /Length %d >>\nstream\n" % len(txt) + txt + b"\nendstream")
    obj.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    out=b"%PDF-1.4\n"; pos=[]
    for n,o in enumerate(obj):
        pos.append(len(out)); o=o if isinstance(o,bytes) else o.encode("latin1"); out+=b"%d 0 obj\n" % (n+1) + o + b"\nendobj\n"
    x=len(out); out+=b"xref\n0 %d\n0000000000 65535 f \n" % (len(obj)+1) + b"".join(b"%010d 00000 n \n" % p for p in pos)
    out+=b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(obj)+1, x)
    return out
PDF=pdf(3)
RUB=sql("insert into dokumenty_rubriky (kancelaria_id, nazov, popis, ikona, poradie, zamknuta, postupne) values (1, 'AML', 'Povinné školenie', 'paragraf', 50, true, true) returning id").splitlines()[0]
DOK=sql("insert into dokumenty (kancelaria_id, rubrika_id, nazov, cesta, velkost, strany, poradie) values (1, %s, 'AML manuál pre maklérov', '1/pov-ui-0001.pdf', %d, 3, 1) returning id" % (RUB, len(PDF))).splitlines()[0]
sql("insert into storage.objects (bucket_id, name) values ('dokumenty', '1/pov-ui-0001.pdf') on conflict do nothing")
TEST=sql("""insert into skolenie_testy (kancelaria_id, rubrika_id, dokument_id, nazov, popis, otazky, min_body, minuty) values
 (1, %s, %s, 'AML – povinný test', 'Otázky z manuálu', '[{"t":"Kedy overím totožnosť?","m":[{"t":"pred podpisom zmluvy","ok":true},{"t":"po podpise","ok":false},{"t":"nikdy","ok":false}]},{"t":"Kto hlási FSJ?","m":[{"t":"Určená osoba","ok":true},{"t":"cez goAML","ok":true},{"t":"maklér telefonicky","ok":false}]}]', 6, 15) returning id""" % (RUB, DOK)).splitlines()[0]
sql("insert into skolenie_povinne (kancelaria_id, test_id, makler_id) values (1, %s, '%s')" % (TEST, JANA))

def uloz(route, req):
    if req.method=="GET" and "pov-ui-" in req.url: return route.fulfill(status=200, content_type="application/pdf", body=PDF)
    return route.fulfill(status=200, content_type="application/json", body="{}")
def prihlas(ctx, email):
    pg=ctx.new_page(); pg.on("pageerror", lambda e: errs.append(str(e))); pg.on("dialog", lambda d: d.accept())
    pg.route("**/storage/v1/object/dokumenty**", uloz)
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",email); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1500); return pg
def okno(pg): return pg.locator("#povinne")
def na_koniec(pg):
    for _ in range(6):
        pg.evaluate("window.scrollTo(0, document.documentElement.scrollHeight)"); pg.wait_for_timeout(350)
def oznac(pg, q, m):
    i=pg.locator('input[data-q="%d"][data-m="%d"]' % (q, m))
    if not i.is_checked(): i.locator("xpath=..").click()

with sync_playwright() as p:
    b=p.chromium.launch()
    ctx=b.new_context(viewport={"width":1280,"height":820})
    pj=prihlas(ctx, "jana@test.sk")
    pj.wait_for_selector("#povinne", timeout=10000)
    t=okno(pj).inner_text()
    check("po prihlásení vyskočí povinné školenie", "povinné školenie" in t.lower() and "AML manuál pre maklérov" in t and "nedá používať" in t)
    check("okno: test 2 otázky, 15 min, 6 z 6 (100 %)", "2 otázky · 15 minút · na úspech aspoň 6 z 6 bodov (100 %)" in t)
    check("Týpek pod oknom je neaktívny a menu skryté", pj.evaluate("document.getElementById('app').inert") and not pj.locator(".bocne").is_visible())
    pj.screenshot(path=SH+"povinne_okno.png")
    # pokus odísť inam – okno ostane
    pj.goto(URL+"#klienti"); pj.wait_for_timeout(2000)
    check("ani cez adresu sa nedá ísť inam", okno(pj).is_visible())
    check("test sa nedá spustiť pred prečítaním", okno(pj).locator('[data-pov="test"]').count()==0)
    # čítanie
    okno(pj).locator('[data-pov="citaj"]').click()
    pj.wait_for_selector(".dok-strana.hotova canvas", timeout=15000)
    check("manuál sa otvoril a okno zmizlo", okno(pj).count()==0 and "AML manuál pre maklérov" in pj.inner_text(".dok-lista"))
    bt=pj.locator('.povinne-lista [data-dok="precital"]')
    check("Prečítal som si je vypnuté na začiatku", bt.is_disabled())
    check("ani v čítačke nie je menu", not pj.locator(".bocne").is_visible() and not pj.locator(".spodna").is_visible())
    na_koniec(pj)
    check("na poslednej strane sa Prečítal som si zapne", bt.is_enabled() and "Si na konci" in pj.inner_text(".povinne-lista"))
    pj.screenshot(path=SH+"povinne_citacka.png")
    # druhé okno s manuálom ešte pred testom
    pj2=ctx.new_page(); pj2.on("pageerror", lambda e: errs.append(str(e))); pj2.on("dialog", lambda d: d.accept())
    pj2.route("**/storage/v1/object/dokumenty**", uloz)
    pj2.goto(URL); pj2.wait_for_selector("#povinne", timeout=15000)
    okno(pj2).locator('[data-pov="citaj"]').click()
    pj2.wait_for_selector(".dok-strana.hotova canvas", timeout=15000)
    check("druhé okno: manuál otvorený", pj2.locator(".dok-strana.hotova canvas").count()>=1)
    # potvrdenie a test
    bt.click()
    pj.wait_for_selector('#povinne [data-pov="test"]', timeout=10000)
    t=okno(pj).inner_text()
    check("po potvrdení: krok Prečítaj hotový, ponúka test", "Hotovo" in t and "Spustiť test" in t)
    check("v databáze je prečítanie", sql("select precital is not null from skolenie_povinne where makler_id = '%s'" % JANA)=="t")
    okno(pj).locator('[data-pov="test"]').click()
    pj.wait_for_selector(".skol-testbox", timeout=10000)
    check("test beží, okno zmizlo", okno(pj).count()==0 and pj.locator(".skol-q").count()==2)
    pj2.wait_for_timeout(1500)
    check("druhé okno: manuál sa počas testu zavrel", pj2.locator(".dok-strana canvas").count()==0 and pj2.locator(".dok-test-blok").count()==1)
    check("druhé okno: znova ukáže okno s testom", okno(pj2).is_visible() and "Pokračovať v teste" in okno(pj2).inner_text())
    pj2.locator('.dok-test-blok [data-dok="znova"]').evaluate("b => b.click()")
    pj2.wait_for_timeout(1500)
    check("druhé okno: ani Skúsiť znova manuál počas testu neotvorí", pj2.locator(".dok-strana canvas").count()==0 and "Počas testu" in pj2.inner_text(".dok-citac"))
    pj2.close()
    # neúspech → späť k manuálu
    oznac(pj, 0, 0)
    pj.click('[data-skol="odovzdat"]'); pj.wait_for_selector(".skol-vysledok", timeout=10000)
    t=pj.inner_text(".skol-vysledok")
    check("neúspech 4 z 6 a návod späť k manuálu", "4" in pj.inner_text(".skol-skore") and "Tentoraz to nevyšlo" in t and "Prejdi si manuál ešte raz" in t)
    check("po neúspechu nie je Skúsiť znova, len Späť na manuál", pj.locator("[data-skol-znova]").count()==0 and pj.locator('[data-skol="povinne-manual"]').count()==1)
    pj.click('[data-skol="povinne-manual"]')
    pj.wait_for_selector(".dok-strana.hotova canvas", timeout=15000)
    bt=pj.locator('.povinne-lista [data-dok="precital"]')
    check("po neúspechu treba manuál prejsť znova", bt.is_disabled())
    na_koniec(pj); bt.click()
    pj.wait_for_selector('#povinne [data-pov="test"]', timeout=10000)
    okno(pj).locator('[data-pov="test"]').click(); pj.wait_for_selector(".skol-testbox", timeout=10000)
    oznac(pj, 0, 0); oznac(pj, 1, 0); oznac(pj, 1, 1)
    pj.click('[data-skol="odovzdat"]'); pj.wait_for_selector(".skol-vysledok", timeout=10000)
    check("úspech: školenie je hotové", "Školenie je hotové" in pj.inner_text(".skol-vysledok"))
    pj.screenshot(path=SH+"povinne_hotovo.png")
    pj.click('[data-skol="povinne-hotovo"]'); pj.wait_for_timeout(1500)
    check("po úspechu je Týpek odomknutý s menu", okno(pj).count()==0 and not pj.evaluate("document.body.classList.contains('povinne-rezim')") and pj.locator(".bocne").is_visible())
    check("v databáze je splnené", sql("select splnene is not null from skolenie_povinne where makler_id = '%s'" % JANA)=="t")
    ctx.close()

    # administrátor: prehľad a zapnutie povinného školenia; makléri v poradí z Makléri (Peter, admin, Jana)
    sql("update makleri set poradie = case id when '%s' then 1 when '%s' then 2 when '%s' then 3 end" % (PETER, ADMIN, JANA))
    ctx=b.new_context(viewport={"width":1280,"height":900})
    pa=prihlas(ctx, "admin@test.sk")
    pa.goto(URL+"#dokumenty"); pa.wait_for_selector(".dok-rubriky", timeout=15000)
    pa.locator(".dok-rub", has_text="AML").locator(".dok-rub-otvor").click()
    pa.wait_for_selector(".skol-zoznam", timeout=10000); pa.wait_for_timeout(500)
    pa.click('[data-skol-pov="%s"]' % TEST); pa.wait_for_selector(".skol-pov-r", timeout=10000)
    t=pa.inner_text(".skol-pov")
    check("admin vidí, že Jana školenie splnila", "Jana Nováková" in t and "Splnené" in t and "6 z 6 bodov" in t)
    mena=[x.split("(")[0].strip() for x in pa.locator(".skol-pov-r b").all_inner_texts()]
    check("povinné pre: makléri v nastavenom poradí", mena[:3]==["Peter Kováč","Martin Testovací","Jana Nováková"])
    pa.locator('.skol-pov input[data-skol-pov-m="%s"]' % PETER).check(); pa.wait_for_timeout(1500)
    check("admin zapol školenie Petrovi", sql("select count(*) from skolenie_povinne where makler_id = '%s' and splnene is null" % PETER)=="1" and "Ešte nezačal" in pa.inner_text(".skol-pov"))
    pa.screenshot(path=SH+"povinne_admin.png")
    pa.locator('.skol-pov input[data-skol-pov-m="%s"]' % ADMIN).check()
    pa.wait_for_selector("#povinne", timeout=10000)
    check("admin si zapol školenie sebe – okno hneď vyskočí", okno(pa).is_visible() and "Zrušiť povinné školenie pre mňa" in okno(pa).inner_text())
    okno(pa).locator('[data-pov="zrusit"]').click(); pa.wait_for_timeout(1500)
    check("admin si ho v okne zrušil", okno(pa).count()==0 and sql("select count(*) from skolenie_povinne where makler_id = '%s'" % ADMIN)=="0")
    # to isté v Makléroch pri každom maklérovi zvlášť (migrácia 196)
    pa.goto(URL+"#makleri"); pa.wait_for_timeout(1500); pa.click('[data-mk-otvor="%s"]' % PETER)
    pa.wait_for_selector('[data-mk-pov="%s"] [data-mk-pov-t]' % PETER, timeout=10000)
    box=pa.locator('[data-mk-pov="%s"]' % PETER); t=box.inner_text()
    check("Makléri: pri Petrovi je test zapnutý a čaká", "AML – povinný test" in t and "Ešte nezačal" in t and box.locator('[data-mk-pov-t="%s"]' % TEST).is_checked())
    pa.screenshot(path=SH+"povinne_makler.png", full_page=False)
    box.locator('[data-mk-pov-t="%s"]' % TEST).uncheck(); pa.wait_for_timeout(1500)
    check("Makléri: vypnutie zruší povinnosť", sql("select count(*) from skolenie_povinne where makler_id = '%s'" % PETER)=="0" and not box.locator('[data-mk-pov-t="%s"]' % TEST).is_checked())
    box.locator('[data-mk-pov-t="%s"]' % TEST).check(); pa.wait_for_timeout(1500)
    check("Makléri: zapnutie priradí školenie", sql("select count(*) from skolenie_povinne where makler_id = '%s' and splnene is null" % PETER)=="1")
    pa.click('.mk-spat'); pa.wait_for_timeout(800); pa.click('[data-mk-otvor="%s"]' % JANA)
    pa.wait_for_selector('[data-mk-pov="%s"] .skol-pov-stav' % JANA, timeout=10000)
    check("Makléri: pri Jane je školenie splnené so Zopakovať", "Splnené" in pa.inner_text('[data-mk-pov="%s"]' % JANA) and pa.locator('[data-mk-pov="%s"] [data-mk-pov-znova]' % JANA).count()==1)
    ctx.close()

    # Peter v mobile: okno, bez spodnej lišty
    ctx=b.new_context(viewport={"width":390,"height":844}, is_mobile=True, has_touch=True, device_scale_factor=2)
    pp=prihlas(ctx, "peter@test.sk")
    pp.wait_for_selector("#povinne", timeout=10000)
    check("mobil: okno vyskočí aj Petrovi", "AML manuál pre maklérov" in okno(pp).inner_text() and not pp.locator(".spodna").is_visible())
    pp.screenshot(path=SH+"povinne_mobil.png")
    okno(pp).locator('[data-pov="citaj"]').click()
    pp.wait_for_selector(".dok-strana.hotova canvas", timeout=15000)
    check("mobil: lišta Prečítal som si je viditeľná", pp.locator(".povinne-lista").is_visible())
    pp.screenshot(path=SH+"povinne_mobil_citacka.png")
    ctx.close()
    b.close()

for o in ok: print(o)
print("bez chýb JS" if not errs else "chyby JS: " + " | ".join(errs[:5]))
