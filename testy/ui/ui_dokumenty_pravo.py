import os
import subprocess
from playwright.sync_api import sync_playwright
# Dokumenty ako prepínač makléra (migrácia 175): admin vypne / zapne v Makléroch, maklér podľa toho vidí menu, dlaždicu aj stránku
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
JANA="22222222-2222-2222-2222-222222222222"
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def prihlas(b, mail, vp):
    pg=b.new_page(viewport=vp); pg.add_init_script("Object.defineProperty(Notification, 'permission', {get: () => 'default'});"); pg.on("pageerror", lambda e: errs.append(str(e)))
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",mail); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1200); return pg
def jana_vidi(b, vp):
    pg=prihlas(b,"jana@test.sk",vp)
    menu=pg.locator('[data-tab="dokumenty"]').count()
    pg.goto(URL+"#domov"); pg.wait_for_timeout(1200)
    dlazdica=pg.locator('[data-domov="dokumenty"]').count()
    pg.goto(URL+"#dokumenty"); pg.wait_for_timeout(1500)
    stranka=pg.locator(".dok-box").count()
    return pg, menu, dlazdica, stranka
with sync_playwright() as p:
    b=p.chromium.launch()
    check("Jana má Dokumenty predvolene", sql("select 'dokumenty' = any(pristup) from makleri where id = '%s'" % JANA)=="t")
    pg, menu, dl, st = jana_vidi(b, {"width":1300,"height":900})
    check("zapnuté: menu %d, dlaždica %d, stránka %d" % (menu, dl, st), menu>=1 and dl>=1 and st==1)
    pg.close()
    # admin vypne
    pa=prihlas(b,"admin@test.sk",{"width":1300,"height":900})
    pa.goto(URL+"#makleri"); pa.wait_for_timeout(1500); pa.click('[data-mk-otvor="%s"]' % JANA)
    sel='[data-m="%s"] [data-pravo="dokumenty"]' % JANA
    pa.wait_for_selector(sel, timeout=10000)
    check("prepínač Vidí Dokumenty je zapnutý", pa.is_checked(sel))
    check("prepínač má popis", "Vidí Dokumenty" in pa.locator(sel).locator("xpath=..").inner_text())
    pa.uncheck(sel); pa.wait_for_timeout(1300)
    check("admin vypol Jane Dokumenty", sql("select 'dokumenty' = any(pristup) from makleri where id = '%s'" % JANA)=="f")
    pa.locator(sel).locator("xpath=..").screenshot(path=SH+"dokumenty_pravo_prepinac.png")
    check("admin sám Dokumenty vidí", pa.locator('[data-tab="dokumenty"]').count()>=1)
    pg, menu, dl, st = jana_vidi(b, {"width":390,"height":844})
    check("vypnuté (mobil): menu %d, dlaždica %d, stránka %d" % (menu, dl, st), menu==0 and dl==0 and st==0)
    check("vypnuté: adresa #dokumenty skončí na Prehľade", "#dokumenty" not in pg.url or pg.locator(".dok-box").count()==0)
    pg.close()
    # admin zapne späť
    pa.reload(); pa.wait_for_selector("#obsah", timeout=20000); pa.wait_for_timeout(1000)
    pa.goto(URL+"#makleri"); pa.wait_for_timeout(1500); pa.click('[data-mk-otvor="%s"]' % JANA); pa.wait_for_selector(sel, timeout=10000)
    check("po obnovení je prepínač vypnutý", not pa.is_checked(sel))
    pa.check(sel); pa.wait_for_timeout(1300)
    check("admin zapol Jane Dokumenty", sql("select 'dokumenty' = any(pristup) from makleri where id = '%s'" % JANA)=="t")
    pa.close()
    pg, menu, dl, st = jana_vidi(b, {"width":1300,"height":900})
    check("znova zapnuté: menu %d, dlaždica %d, stránka %d" % (menu, dl, st), menu>=1 and dl>=1 and st==1)
    pg.close(); b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
