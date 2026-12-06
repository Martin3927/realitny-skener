# Administrátor nahrá maklérovi fotku v detaile makléra (tlačidlo aj klik na fotku), zvolí avatar alebo fotku odstráni.
# V zozname maklérov vidí, komu fotka chýba. Maklér fotku vidí vo svojom profile.
import os
from playwright.sync_api import sync_playwright
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
JANA="22222222-2222-2222-2222-222222222222"
FOTKA=os.path.join(os.path.dirname(os.path.abspath(__file__)), "fotka_test.jpg")
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def prihlas(b, email, vp):
    pg=b.new_context(viewport=vp).new_page(); pg.on("pageerror", lambda e: errs.append(str(e))); pg.on("dialog", lambda d: d.accept())
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",email); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1000)
    return pg
def riadok_jany(pa): return pa.locator('.mk-riadok[data-mk-otvor="%s"]' % JANA)
with sync_playwright() as p:
    b=p.chromium.launch()
    for vp in [{"width":1300,"height":900}, {"width":390,"height":844}]:
        m = vp["width"] < 641; t = "mobil: " if m else ""
        pa=prihlas(b, "admin@test.sk", vp)
        pa.goto(URL+"#makleri"); pa.wait_for_selector('[data-mk-otvor="%s"]' % JANA, timeout=20000); pa.wait_for_timeout(500)
        if not m: check("zoznam: pri Jane bez fotky je značka „bez fotky“", riadok_jany(pa).locator(".chip-bez-foto").count()==1)
        riadok_jany(pa).click(); pa.wait_for_selector(".mk-detail-hl .mk-foto-akcie", timeout=10000); pa.wait_for_timeout(400)
        check(t+"detail: tlačidlo Nahrať fotku je vidieť", pa.locator(".mk-foto-akcie label.btn").is_visible())
        check(t+"detail: starý malý výber Zmeniť… už nie je", pa.locator("[data-foto-sel]").count()==0)
        with pa.expect_file_chooser() as fc:
            (pa.locator(".mk-foto-hl") if m else pa.locator(".mk-foto-akcie label.btn")).click()
        fc.value.set_files(FOTKA)
        pa.wait_for_selector(".orez-karta", timeout=8000); pa.wait_for_timeout(300)
        check(t+"otvorí sa okno na orezanie fotky", pa.locator(".orez-karta").is_visible())
        pa.click('[data-orez="ok"]'); pa.wait_for_timeout(1800)
        src=pa.evaluate("(function(){var i=document.querySelector('.mk-detail-hl .av img'); return i ? i.getAttribute('src') : ''})()") or ""
        check(t+"fotka je hneď v hlavičke detailu", src.startswith("data:image/"))
        check(t+"stránka sa nerozťahuje do strany", pa.evaluate("document.documentElement.scrollWidth") <= vp["width"])
        pa.screenshot(path=SH+("fotka_maklera_mobil.png" if m else "fotka_maklera.png"))
        if not m:
            pa.click(".mk-spat"); pa.wait_for_selector('[data-mk-otvor="%s"]' % JANA, timeout=10000); pa.wait_for_timeout(500)
            check("zoznam: po nahratí značka „bez fotky“ pri Jane zmizne", riadok_jany(pa).locator(".chip-bez-foto").count()==0)
            check("zoznam: fotka je aj v riadku", (riadok_jany(pa).locator(".av img").get_attribute("src") or "").startswith("data:image/"))
            pj=prihlas(b, "jana@test.sk", {"width":1300,"height":900})
            check("maklér: fotku od admina vidí pri sebe", pj.evaluate("(function(){var i=document.querySelector('.av[data-av=\"%s\"] img'); return !!(i && i.getAttribute('src').indexOf('data:image/')===0)})()" % JANA))
            riadok_jany(pa).click(); pa.wait_for_selector(".mk-foto-akcie", timeout=10000)
            pa.click('.mk-foto-akcie [data-foto="avatar:zena"]'); pa.wait_for_timeout(1500)
            check("avatar Žena sa uloží", pa.evaluate("(function(){var a=document.querySelector('.mk-detail-hl .av'); return !!a && !a.querySelector('img') && !!a.querySelector('svg')})()"))
        else:
            pa.click('.mk-foto-akcie [data-foto=""]'); pa.wait_for_timeout(1500)
            check(t+"Bez fotky fotku odstráni", pa.locator(".mk-detail-hl .av img").count()==0)
    b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
