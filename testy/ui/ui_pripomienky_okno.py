# Pripomienky vo vyskakovacom okne a na Prehľade (8. 12. 2026, migrácia 194 odlozit_pripomienku).
# Vyskočia pripomienky, ktoré si maklér nastavil (pripomienka, zavolať, kontakt z webu…) a nie sú staršie ako 3 dni;
# automatické (uvoľnenie) nie. Každá vyskočí v zariadení raz, odložená znova v novom čase.
import os, subprocess
from playwright.sync_api import sync_playwright
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAqc",q],capture_output=True,text=True).stdout.strip()
JANA="22222222-2222-2222-2222-222222222222"
sql("""insert into pripomienky(makler_id,cas,poznamka,druh,kancelaria_id) values
  ('%(j)s', now()-interval '5 minutes', 'Zavolať pani Novej kvôli obhliadke', 'pripomienka', 1),
  ('%(j)s', now()-interval '1 hour', 'Znova zavolať – byt na Mieri', 'volat', 1),
  ('%(j)s', now()-interval '10 minutes', 'Inzerát sa uvoľnil', 'uvolnenie', 1),
  ('%(j)s', now()-interval '5 days', 'Stará pripomienka z minulého týždňa', 'pripomienka', 1),
  ('%(j)s', now()+interval '3 days', 'Podpis zmluvy o 3 dni', 'pripomienka', 1)""" % {"j": JANA})
PA=sql("select id from pripomienky where poznamka like 'Zavolať pani Novej%'"); PB=sql("select id from pripomienky where poznamka like 'Znova zavolať – byt%'")
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def prihlas(ctx, mail):
    pg=ctx.new_page(); pg.on("pageerror", lambda e: errs.append(str(e))); pg.on("dialog", lambda d: d.accept())
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",mail); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1500); return pg
def okno_texty(pg): return [x.inner_text() for x in pg.locator("#prip-okno .prip-text").all()]
with sync_playwright() as p:
    b=p.chromium.launch()
    ctx=b.new_context(viewport={"width":1300,"height":900})
    pg=prihlas(ctx, "jana@test.sk")
    pg.wait_for_selector("#prip-okno", timeout=8000)
    t=" | ".join(okno_texty(pg))
    check("okno vyskočí po prihlásení", pg.locator("#prip-okno .prip-karta").is_visible())
    check("v okne je pripomienka aj Zavolať znova", "pani Novej" in t and "byt na Mieri" in t)
    check("automatické uvoľnenie ani 5 dní stará do okna nevyskočia", "uvoľnil" not in t and "Stará" not in t)
    check("nadpis Pripomienky (2)", "Pripomienky (2)" in pg.inner_text("#prip-okno h3"))
    check("fokus je v okne", pg.evaluate("!!document.activeElement.closest('#prip-okno')"))
    pg.screenshot(path=SH+"pripomienky_okno.png")
    # odložiť o hodinu z okna
    r=pg.locator('#prip-okno [data-prip="%s"]' % PA)
    r.locator('[data-prip-act="odlozit"]').click(); pg.wait_for_timeout(200)
    check("Odložiť ukáže voľby", r.locator('[data-prip-odloz="1h"]').is_visible())
    r.locator('[data-prip-odloz="1h"]').click(); pg.wait_for_timeout(1500)
    check("odložená zmizne z okna", pg.locator('#prip-okno [data-prip="%s"]' % PA).count()==0 and pg.locator("#prip-okno").count()==1)
    check("databáza: čas posunutý o hodinu a znova pošle upozornenie do mobilu", sql("select cas > now()+interval '55 minutes' and cas < now()+interval '65 minutes' and push_odoslany is null and hotovo is null from pripomienky where id=%s" % PA)=="t")
    # hotovo – okno sa zavrie
    pg.locator('#prip-okno [data-prip="%s"] [data-prip-act="hotovo"]' % PB).click(); pg.wait_for_timeout(1500)
    check("po Hotovo poslednej sa okno zavrie", pg.locator("#prip-okno").count()==0)
    check("databáza: hotovo zapísané", sql("select hotovo is not null from pripomienky where id=%s" % PB)=="t")
    # Prehľad
    pg.goto(URL+"#domov"); pg.wait_for_selector(".prip-domov", timeout=10000); pg.wait_for_timeout(500)
    d=pg.locator(".prip-domov")
    check("Prehľad: blok Pripomienky je hore", d.is_visible())
    dt=d.inner_text()
    check("Prehľad: stará pripomienka po termíne, bez uvoľnenia", "Stará pripomienka" in dt and "uvoľnil" not in dt and "1 po termíne" in dt)
    pg.screenshot(path=SH+"pripomienky_prehlad.png")
    d.locator('[data-act="prip-nova-plocha"]').click(); pg.wait_for_timeout(500)
    check("Prehľad: + Nová otvorí formulár pripomienky", pg.locator('#zvon form[data-form="pripomienka"]').is_visible())
    # opätovné načítanie – rovnaké pripomienky znova nevyskočia
    pg.reload(); pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(2500)
    check("po obnovení stránky okno znova nevyskočí", pg.locator("#prip-okno").count()==0)
    # nová pripomienka nastane počas práce – vyskočí do pár sekúnd (kontrola každých 20 s alebo obnova)
    sql("update pripomienky set cas=now()-interval '1 minute' where id=%s" % PA)
    pg.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
    pg.wait_for_selector("#prip-okno", timeout=90000)
    check("odložená pripomienka vyskočí znova v novom čase", "pani Novej" in " ".join(okno_texty(pg)))
    pg.keyboard.press("Escape"); pg.wait_for_timeout(300)
    check("Esc okno zavrie", pg.locator("#prip-okno").count()==0)
    # mobil
    m=prihlas(b.new_context(viewport={"width":390,"height":844}, is_mobile=True, has_touch=True), "jana@test.sk")
    sql("insert into pripomienky(makler_id,cas,poznamka,druh,kancelaria_id) values ('%s', now()-interval '1 minute', 'Obhliadka o pol hodiny – Smižany', 'pripomienka', 1)" % JANA)
    m.evaluate("document.dispatchEvent(new Event('visibilitychange'))"); m.wait_for_selector("#prip-okno", timeout=90000); m.wait_for_timeout(400)
    check("mobil: okno vyskočí a zmestí sa na šírku", m.evaluate("document.querySelector('#prip-okno .prip-karta').getBoundingClientRect().right <= innerWidth"))
    m.screenshot(path=SH+"pripomienky_okno_mobil.png")
    m.locator('#prip-okno [data-pripo="x"]').first.click(); m.wait_for_timeout(300)
    check("mobil: Zavrieť okno zavrie", m.locator("#prip-okno").count()==0)
    b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
