import os, subprocess
from playwright.sync_api import sync_playwright
# Zamknutá podrubrika Dokumentov (migrácia 192): maklér vidí len dlaždicu so zámkom, admin všetko a zámok prepína
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
RUB=sql("select id from dokumenty_rubriky where kancelaria_id = 1 and nazov = 'Školiaci program'")
sql("insert into dokumenty (kancelaria_id, rubrika_id, nazov, popis, cesta, velkost, strany) values (1, %s, 'Lekcia 1 – Vstup do realitného biznisu', '', '1/zamok-test-0001.pdf', 1000, 7)" % RUB)
def prihlas(b, vp, email, mobil=False):
    ctx=b.new_context(viewport=vp, is_mobile=mobil, has_touch=mobil, device_scale_factor=2 if mobil else 1)
    pg=ctx.new_page(); pg.on("pageerror", lambda e: errs.append(str(e)))
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",email); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1200); return pg
def dokumenty(pg):
    pg.goto(URL+"#dokumenty"); pg.wait_for_selector(".dok-rubriky", timeout=15000); pg.wait_for_timeout(500)
    return pg.locator(".dok-rub", has_text="Školiaci program")

with sync_playwright() as p:
    b=p.chromium.launch()
    # ---------------------------------------------------------------- maklérka: dlaždica so zámkom, dnu sa nedostane
    pj=prihlas(b, {"width":390,"height":844}, "jana@test.sk", mobil=True)
    t=dokumenty(pj)
    check("maklérka vidí dlaždicu Školiaci program", t.count()==1)
    check("dlaždica hovorí Zamknuté – pripravujeme", "Zamknuté – pripravujeme" in t.inner_text())
    check("dlaždica nepíše počet dokumentov", "dokument" not in t.inner_text().split("Zamknuté")[1])
    check("dlaždica je označená ako nedostupná", t.locator('.dok-rub-otvor[aria-disabled="true"]').count()==1)
    pj.locator(".dok-rubriky").screenshot(path=SH+"dokumenty_zamknute_maklerka.png")
    t.locator(".dok-rub-otvor").click(force=True); pj.wait_for_timeout(700)
    check("klik ukáže, že je zamknuté", "zamknutá" in pj.inner_text("#toast"))
    check("po kliku ostane na zozname", pj.locator(".dok-rub-detail").count()==0 and pj.locator(".dok-rubriky").count()==1)
    pj.evaluate("history.pushState({tab:'dokumenty', rub:%s}, '', '#dokumenty'); dispatchEvent(new PopStateEvent('popstate', {state: history.state}))" % RUB); pj.wait_for_timeout(700)
    check("ani cez históriu sa dnu nedostane", pj.locator(".dok-rub-detail").count()==0)
    check("dokument zo zamknutej nie je v aplikácii", pj.evaluate("document.body.innerText").find("Lekcia 1")<0)
    pj.close()
    # ---------------------------------------------------------------- admin: vidí dnu, pás, odomkne
    pa=prihlas(b, {"width":1300,"height":900}, "admin@test.sk")
    t=dokumenty(pa)
    check("admin vidí počet aj zámok", "1 dokument" in t.inner_text() and "Zamknuté pre maklérov" in t.inner_text())
    t.locator(".dok-rub-otvor").click(); pa.wait_for_selector(".dok-rub-detail .dok-pol", timeout=8000)
    check("admin je v podrubrike a vidí lekciu", "Lekcia 1" in pa.inner_text(".dok-rub-detail"))
    check("pás Zamknuté pre maklérov", pa.locator(".dok-zamk-pas").count()==1)
    check("tlačidlo Odomknúť pre maklérov", "Odomknúť pre maklérov" in pa.inner_text('[data-dok="zamok"]'))
    pa.locator(".dok-rub-detail").screenshot(path=SH+"dokumenty_zamknute_admin.png")
    pa.once("dialog", lambda d: d.dismiss()); pa.click('[data-dok="zamok"]'); pa.wait_for_timeout(700)
    check("zrušené potvrdenie nechá zamknuté", sql("select zamknuta from dokumenty_rubriky where id = %s" % RUB)=="t")
    pa.once("dialog", lambda d: d.accept()); pa.click('[data-dok="zamok"]'); pa.wait_for_timeout(1200)
    check("odomknuté v databáze", sql("select zamknuta from dokumenty_rubriky where id = %s" % RUB)=="f")
    check("pás zmizol a tlačidlo je Zamknúť", pa.locator(".dok-zamk-pas").count()==0 and "Zamknúť" in pa.inner_text('[data-dok="zamok"]'))
    # ---------------------------------------------------------------- maklér po odomknutí číta
    pp=prihlas(b, {"width":1300,"height":900}, "peter@test.sk")
    t=dokumenty(pp)
    check("po odomknutí dlaždica bez zámku", "Zamknuté" not in t.inner_text() and "1 dokument" in t.inner_text())
    t.locator(".dok-rub-otvor").click(); pp.wait_for_selector(".dok-rub-detail .dok-pol", timeout=8000)
    check("maklér vidí lekciu", "Lekcia 1" in pp.inner_text(".dok-rub-detail"))
    # ---------------------------------------------------------------- admin znova zamkne cez úpravu podrubriky
    pa.click('[data-dok="uprav-rub"]'); pa.wait_for_selector('.dok-form [name="zamknuta"]')
    check("vo formulári je prepínač zámku vypnutý", not pa.is_checked('.dok-form [name="zamknuta"]'))
    pa.check('.dok-form [name="zamknuta"]'); pa.click('.dok-form [type="submit"]'); pa.wait_for_timeout(1200)
    check("zamknuté cez úpravu", sql("select zamknuta from dokumenty_rubriky where id = %s" % RUB)=="t")
    check("názov ostal", sql("select nazov from dokumenty_rubriky where id = %s" % RUB)=="Školiaci program")
    pp.reload(); pp.wait_for_selector("#obsah", timeout=20000); pp.wait_for_timeout(1500)
    check("po zamknutí maklér vypadne na zoznam", pp.locator(".dok-rub-detail").count()==0)
    t=dokumenty(pp)
    check("a vidí znova zámok", "Zamknuté – pripravujeme" in t.inner_text())
    # nová podrubrika so zámkom
    dokumenty(pa); pa.click('[data-dok="nova-rub"]'); pa.fill('.dok-form [name="nazov"]', "Pripravujeme"); pa.check('.dok-form [name="zamknuta"]')
    pa.click('.dok-form [type="submit"]'); pa.wait_for_selector(".dok-rub-detail", timeout=8000)
    check("nová podrubrika je zamknutá", sql("select zamknuta from dokumenty_rubriky where nazov = 'Pripravujeme'")=="t" and pa.locator(".dok-zamk-pas").count()==1)
    check("prázdna zamknutá: text pre admina", "až keď podrubriku odomkneš" in pa.inner_text(".dok-rub-detail"))
    b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
