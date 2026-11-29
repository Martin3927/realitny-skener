# Farby a štýl aplikácie mení len administrátor kancelárie; maklér si volí len svetlý / tmavý režim.
import os
from playwright.sync_api import sync_playwright
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def prihlas(b, email):
    pg=b.new_context(viewport={"width":1400,"height":900}).new_page(); pg.on("pageerror", lambda e: errs.append(str(e))); pg.on("dialog", lambda d: d.accept())
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",email); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1500)
    if pg.locator("#sprievodca button:has-text('Preskočiť')").count(): pg.locator("#sprievodca button:has-text('Preskočiť')").first.click(); pg.wait_for_timeout(400)
    return pg
with sync_playwright() as p:
    b=p.chromium.launch()
    pg=prihlas(b, "jana@test.sk")
    check("maklér: v menu je len Svetlý a tmavý režim", "Svetlý a tmavý režim" in pg.inner_text(".bocne .dl-farby"))
    pg.click(".bocne .dl-farby"); pg.wait_for_selector("#farby-okno"); pg.wait_for_timeout(300)
    check("maklér: okno nemá farebné sady, štýl ani vlastnú farbu", pg.locator("#farby-okno .fp-set").count()==0 and pg.locator("#farby-okno .fp-styl").count()==0 and pg.locator("#fp-hex").count()==0)
    check("maklér: okno má svetlý / tmavý režim", pg.locator("#farby-okno [data-fp-tema]").count()==3)
    check("maklér: okno vysvetľuje, že farby mení administrátor", "administrátor kancelárie" in pg.inner_text("#farby-okno"))
    pg.screenshot(path=SH+"farby_makler.png")
    pg.click("#farby-okno [data-fp-tema='dark']"); pg.wait_for_timeout(200)
    check("maklér: tmavý režim sa dá zapnúť", pg.evaluate("document.documentElement.dataset.theme")=="dark")
    pg.click("#farby-okno .btn[data-fp='x']"); pg.wait_for_timeout(200)
    check("maklér: Hotovo zavrie okno", pg.locator("#farby-okno").count()==0)
    pa=prihlas(b, "admin@test.sk")
    check("admin: v menu je Farebný režim", "Farebný režim" in pa.inner_text(".bocne .dl-farby"))
    pa.click(".bocne .dl-farby"); pa.wait_for_selector("#farby-okno"); pa.wait_for_timeout(300)
    check("admin: okno má farebné sady a štýl", pa.locator("#farby-okno .fp-set").count()>5 and pa.locator("#farby-okno .fp-styl").count()==2)
    check("admin: môže meniť pre celý tím", pa.locator("[data-fp-komu='tim']").count()==1)
    b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
