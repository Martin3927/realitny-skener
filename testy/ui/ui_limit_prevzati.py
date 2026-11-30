# Administrátor maklérovi vypne preberanie inzerátov v skeneri alebo nastaví limit za týždeň; maklér vidí počet.
import os
from playwright.sync_api import sync_playwright
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
JANA="22222222-2222-2222-2222-222222222222"
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def prihlas(b, email, vp={"width":1300,"height":900}):
    pg=b.new_context(viewport=vp).new_page(); pg.on("pageerror", lambda e: errs.append(str(e))); pg.on("dialog", lambda d: d.accept())
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",email); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1000)
    return pg
def detail_jany(pa):
    pa.goto(URL+"#makleri"); pa.wait_for_selector('[data-mk-otvor="%s"]' % JANA, timeout=20000); pa.click('[data-mk-otvor="%s"]' % JANA)
    pa.wait_for_selector(".mk-prev", timeout=10000); pa.wait_for_timeout(500)
with sync_playwright() as p:
    b=p.chromium.launch()
    pa=prihlas(b, "admin@test.sk"); detail_jany(pa)
    check("admin: v detaile makléra je Preberanie inzerátov", "Preberanie inzerátov v skeneri" in pa.inner_text(".mk-prev"))
    check("admin: predvolene bez obmedzenia", "Bez obmedzenia" in pa.inner_text(".mk-prev") and pa.is_checked("[data-prev-smie]"))
    pa.fill("[data-prev-limit]", "1"); pa.press("[data-prev-limit]", "Enter"); pa.wait_for_timeout(1200)
    check("admin: limit 1 za týždeň sa uložil", "Najviac 1 za týždeň" in pa.inner_text(".mk-prev"))
    pa.screenshot(path=SH+"limit_prevzati_admin.png")
    pj=prihlas(b, "jana@test.sk"); pj.goto(URL+"#inzeraty"); pj.wait_for_selector(".card", timeout=20000); pj.wait_for_timeout(1500)
    box=pj.locator("#prev-limit")
    check("maklér: v skeneri vidí počet prevzatí", box.count()==1 and "Tento týždeň ste prevzali 0 z 1" in box.inner_text())
    volne=pj.locator(".card [data-act='prevziat']"); n0=volne.count()
    check("maklér: má voľné inzeráty s Prevziať", n0>=1)
    if n0:
        volne.first.click(); pj.wait_for_timeout(2000)
        check("maklér: po prevzatí vidí 1 z 1", "1 z 1" in pj.inner_text("#prev-limit"))
        check("maklér: limit vyčerpaný – ďalšie nejde prevziať", pj.locator(".card [data-act='prevziat']").count()==0 and (n0<2 or pj.locator(".card button:has-text('limit vyčerpaný')").count()>=1))
        pj.screenshot(path=SH+"limit_prevzati_makler.png")
    pa.click("[data-prev-smie]"); pa.wait_for_timeout(1200)
    check("admin: preberanie vypnuté", "Vypnuté" in pa.inner_text(".mk-prev") and pa.is_disabled("[data-prev-limit]"))
    pj.reload(); pj.wait_for_selector(".card", timeout=20000); pj.wait_for_timeout(1500)
    check("maklér: vidí, že má preberanie vypnuté", "Preberanie inzerátov máte vypnuté" in pj.inner_text("#prev-limit"))
    check("maklér: tlačidlo Prevziať nie je", pj.locator(".card [data-act='prevziat']").count()==0)
    pm=prihlas(b, "jana@test.sk", {"width":390,"height":844}); pm.goto(URL+"#inzeraty"); pm.wait_for_selector(".card", timeout=20000); pm.wait_for_timeout(1200)
    check("mobil: hlásenie je vidieť a bez posúvania do strany", pm.locator("#prev-limit").count()==1 and pm.evaluate("document.documentElement.scrollWidth")<=390)
    pm.screenshot(path=SH+"limit_prevzati_mobil.png")
    pa.click("[data-prev-smie]"); pa.fill("[data-prev-limit]", ""); pa.press("[data-prev-limit]", "Enter"); pa.wait_for_timeout(1200)
    check("admin: späť bez obmedzenia", "Bez obmedzenia" in pa.inner_text(".mk-prev"))
    b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
