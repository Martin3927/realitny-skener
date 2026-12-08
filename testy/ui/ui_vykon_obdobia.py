import os
import subprocess
from playwright.sync_api import sync_playwright
# Výkon: dlhšie obdobia (3 mesiace, tento a minulý rok, od začiatku, vlastné) a graf po týždňoch / mesiacoch
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
# Týpek „používame“ od pred 420 dňami; hovory pred 400, 100, 40 a 2 dňami
sql("update makleri set vytvorene = now() - interval '420 days' where email = 'admin@test.sk'")
sql("delete from aktivity")
for dni in (400, 100, 40, 2):
    sql("insert into aktivity (inzerat_id, makler_id, typ, vysledok, kancelaria_id, vytvorene) values ('bazos:c1','22222222-2222-2222-2222-222222222222','hovor','Nedvíha',1, now() - interval '%d days')" % dni)
zac=sql("select to_char((now() - interval '420 days') at time zone 'Europe/Bratislava', 'FMDD. FMMM. YYYY')")
# prehliadač v CI beží v UTC – medzi 22. a 24. hodinou UTC môže byť dátum o deň iný ako v Bratislave
zac_utc=sql("select to_char((now() - interval '420 days') at time zone 'UTC', 'FMDD. FMMM. YYYY')")
od_v=sql("select to_char((now() - interval '120 days') at time zone 'Europe/Bratislava', 'YYYY-MM-DD')")
do_v=sql("select to_char((now() - interval '60 days') at time zone 'Europe/Bratislava', 'YYYY-MM-DD')")
def prihlas(b, mail, vp):
    pg=b.new_page(viewport=vp); pg.add_init_script("Object.defineProperty(Notification, 'permission', {get: () => 'default'});"); pg.on("pageerror", lambda e: errs.append(str(e)))
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",mail); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1000); return pg
def obdobie(pg, k):
    pg.locator('[data-obd="%s"]' % k).click(); pg.wait_for_selector(".vykon-sum", timeout=15000); pg.wait_for_timeout(800)
def hovory(pg): return pg.locator(".vykon-sum > div").nth(1).locator("b").inner_text().strip()
def graf(pg): return pg.locator(".graf-siroky h4").inner_text().strip()
with sync_playwright() as p:
    b=p.chromium.launch()
    pg=prihlas(b,"admin@test.sk",{"width":1300,"height":900})
    pg.goto(URL+"#vykon"); pg.wait_for_selector(".vykon-sum", timeout=20000); pg.wait_for_timeout(800)
    for k in ("90_dni","tento_rok","minuly_rok","od_zaciatku","vlastne"):
        check("tlačidlo %s" % k, pg.locator('[data-obd="%s"]' % k).count()==1)
    obdobie(pg,"7_dni")
    check("7 dní: 1 hovor, graf po dňoch (%s, %s)" % (hovory(pg), graf(pg)), hovory(pg)=="1" and graf(pg)=="Kontakty po dňoch")
    obdobie(pg,"90_dni")
    check("3 mesiace: 2 hovory, po týždňoch (%s, %s)" % (hovory(pg), graf(pg)), hovory(pg)=="2" and graf(pg)=="Kontakty po týždňoch")
    obdobie(pg,"od_zaciatku")
    meta=pg.locator(".vykon > .meta").first.inner_text()
    check("od začiatku: 4 hovory, po mesiacoch (%s, %s)" % (hovory(pg), graf(pg)), hovory(pg)=="4" and graf(pg)=="Kontakty po mesiacoch")
    check("od začiatku: od dátumu prvého účtu (%s)" % meta[:40], meta.startswith(zac) or meta.startswith(zac_utc))
    n=pg.locator(".gs-den").count()
    check("graf po mesiacoch má 14 – 15 stĺpcov (%d)" % n, 14<=n<=15)
    stlpce=pg.evaluate("Array.from(document.querySelectorAll('.gs-den')).filter(function(e){return e.querySelector('.gs-stack i')}).length")
    check("v grafe sú 4 mesiace s hovorom (%d)" % stlpce, stlpce==4)
    pg.screenshot(path=SH+"vykon_od_zaciatku.png", full_page=False)
    obdobie(pg,"minuly_rok")
    check("minulý rok: zobrazí sa bez chyby", pg.locator(".vykon .error").count()==0)
    pg.locator('[data-obd="vlastne"]').click(); pg.wait_for_selector("#vykon-vlastne", timeout=10000); pg.wait_for_timeout(800)
    check("vlastné: formulár Od – Do", pg.locator('#vykon-vlastne input[name="od"]').count()==1 and pg.locator('#vykon-vlastne input[name="do"]').count()==1)
    pg.fill('#vykon-vlastne input[name="od"]', od_v); pg.fill('#vykon-vlastne input[name="do"]', do_v)
    pg.click('#vykon-vlastne button[type="submit"]'); pg.wait_for_timeout(1500)
    check("vlastné obdobie: 1 hovor (%s)" % hovory(pg), hovory(pg)=="1")
    check("vlastné: dátumy ostanú vo formulári", pg.input_value('#vykon-vlastne input[name="od"]')==od_v)
    pg.locator("#vykon-vlastne").screenshot(path=SH+"vykon_vlastne.png")
    pg.close()
    # mobil
    pg=prihlas(b,"admin@test.sk",{"width":390,"height":844})
    pg.goto(URL+"#vykon"); pg.wait_for_selector(".vykon-sum", timeout=20000); pg.wait_for_timeout(800)
    obdobie(pg,"od_zaciatku")
    check("mobil: bez posúvania do strany", pg.evaluate("document.documentElement.scrollWidth")<=390)
    pg.locator(".vykon-hlava").screenshot(path=SH+"vykon_obdobia_mobil.png")
    pg.close(); b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
