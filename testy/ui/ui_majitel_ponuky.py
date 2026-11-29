import os, subprocess
from playwright.sync_api import sync_playwright
# Majiteľ v ponuke: pri novej ponuke povinné meno, priezvisko, telefón; výber z klientov; spoluvlastníci; GDPR;
# podpísaná dohoda o sprostredkovaní (PDF) priamo v ponuke; stará ponuka bez majiteľa sa dá upraviť.
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
JANA="22222222-2222-2222-2222-222222222222"
sql("insert into dopyty (makler_id, transakcia, kategorie, obce, cena_do) values ('%s', 'predaj', '{byty}', '{Levoča}', 130000)" % JANA)
D=sql("select max(id) from dopyty")
sql("insert into dopyty_kontakty (dopyt_id, meno, telefon, email) values (%s, 'Karol Majiteľský', '0905 123 456', 'karol@x.sk')" % D)
sql("""insert into nehnutelnosti (makler_id, nazov, stav, transakcia, kategoria, typ, cena, obec, okres, historia_cien)
       values ('%s', 'Stará ponuka bez majiteľa', 'aktivne', 'predaj', 'byty', '2-izbový byt', 80000, 'Levoča', 'Levoča', '[]')""" % JANA)
STARA=sql("select id from nehnutelnosti where nazov = 'Stará ponuka bez majiteľa'")
with sync_playwright() as p:
    b=p.chromium.launch()
    pg=b.new_context(viewport={"width":1300,"height":900}).new_page(); pg.on("pageerror", lambda e: errs.append(str(e))); pg.on("dialog", lambda d: d.accept())
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email", "jana@test.sk"); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1500)
    pg.goto(URL+"#nehnutelnosti"); pg.wait_for_selector('[data-ponuka="nova"]', timeout=10000); pg.click('[data-ponuka="nova"]'); pg.wait_for_selector(".pf-pata", timeout=10000)
    pg.click('[data-kat="byty"]'); pg.wait_for_timeout(300)
    pg.click('[data-pf="koncept"]'); pg.wait_for_timeout(800)
    check("nová ponuka bez majiteľa sa neuloží", sql("select count(*) from nehnutelnosti") == "1" and pg.locator('[data-i="majitel_krstne"].pf-chyba').count() == 1)
    check("formulár skočil na Interné k majiteľovi", pg.locator("#pf-maj-hladaj").count() == 1 and pg.locator(".pf-povinne").count() == 3)
    # výber z klientov
    pg.fill("#pf-maj-hladaj", "karol"); pg.wait_for_selector("#pf-maj-vysl [data-maj]", timeout=8000)
    pg.click("#pf-maj-vysl [data-maj]"); pg.wait_for_timeout(500)
    check("výber z klientov doplní meno, priezvisko, telefón aj e-mail",
          pg.input_value('[data-i="majitel_krstne"]') == "Karol" and pg.input_value('[data-i="majitel_priezvisko"]') == "Majiteľský" and pg.input_value('[data-i="majitel_telefon"]') == "0905 123 456" and pg.input_value('[data-i="majitel_email"]') == "karol@x.sk")
    # spoluvlastník a GDPR
    pg.click("[data-sv-pridaj]"); pg.wait_for_selector('[data-sv="0"]')
    pg.fill('[data-sv="0"] [data-svk="meno"]', "Mária Majiteľská"); pg.fill('[data-sv="0"] [data-svk="telefon"]', "0911 000 111"); pg.fill('[data-sv="0"] [data-svk="podiel"]', "1/2")
    pg.check('[data-i="gdpr_suhlas"]'); pg.wait_for_timeout(200)
    check("GDPR s dnešným dátumom", pg.input_value('[data-i="gdpr_datum"]') == sql("select current_date"))
    # podpísaná dohoda (PDF) priamo v ponuke
    pg.set_input_files("[data-dok-dohoda]", {"name": "Dohoda o sprostredkovaní.pdf", "mimeType": "application/pdf", "buffer": b"%PDF-1.4 test"})
    pg.wait_for_selector(".pf-dok-dohoda .chip-obec", timeout=8000)
    check("dohoda priložená a odkliknutá ako podpísaná", pg.is_checked('[data-i="zmluva"]') and "Dohoda o sprostredkovaní.pdf" in pg.inner_text(".pf-dok-dohoda"))
    pg.screenshot(path=SH+"ponuka_majitel.png", full_page=True)
    pg.click('[data-pf="koncept"]'); pg.wait_for_timeout(2000)
    r=sql("select i.majitel_krstne || '|' || i.majitel_priezvisko || '|' || i.majitel_meno || '|' || i.majitel_telefon || '|' || i.gdpr_suhlas || '|' || jsonb_array_length(i.spoluvlastnici) || '|' || (i.spoluvlastnici->0->>'podiel') || '|' || i.zmluva || '|' || (i.dokumenty->0->>'druh') from nehnutelnosti_interne i join nehnutelnosti n on n.id = i.nehnutelnost_id where n.id <> %s order by n.id desc limit 1" % STARA)
    check("uložené: meno, priezvisko, celé meno, telefón, GDPR, spoluvlastník, dohoda", r == "Karol|Majiteľský|Karol Majiteľský|0905 123 456|true|1|1/2|true|dohoda")
    # detail ponuky
    pg.wait_for_selector(".pd-interne", timeout=10000)
    t=pg.inner_text(".pd-interne")
    check("detail: majiteľ, GDPR, spoluvlastník, dohoda s PDF", "Karol Majiteľský" in t and "GDPR" in t and "Mária Majiteľská (1/2)" in t and "Dohoda o sprostredkovaní" in t and pg.locator('.pd-interne [data-dok-otvor]').count() == 1)
    pg.screenshot(path=SH+"ponuka_detail_majitel.png", full_page=True)
    # stará ponuka bez majiteľa sa dá upraviť a uložiť
    pg.evaluate("id => { location.hash = '#nehnutelnosti/' + id; }", STARA); pg.wait_for_selector(".pd-interne, .ponuka-detail", timeout=10000); pg.wait_for_timeout(500)
    up=pg.locator('[data-pdn="upravit"]')
    if up.count(): up.first.click()
    else: pg.locator("button", has_text="Upraviť").first.click()
    pg.wait_for_selector(".pf-pata", timeout=10000)
    pg.click('[data-pf="koncept"]'); pg.wait_for_timeout(1500)
    check("stará ponuka bez majiteľa sa uloží", pg.locator(".pf-pata").count() == 0 and sql("select stav from nehnutelnosti where id = %s" % STARA) == "aktivne")
    # mobil
    pm=b.new_context(viewport={"width":390,"height":800}).new_page(); pm.on("pageerror", lambda e: errs.append(str(e))); pm.on("dialog", lambda d: d.accept())
    pm.goto(URL); pm.wait_for_selector("#l-email"); pm.fill("#l-email", "jana@test.sk"); pm.fill("#l-heslo","Test12345"); pm.click("#f-login button[type=submit]")
    pm.wait_for_selector("#obsah", timeout=20000); pm.wait_for_timeout(1500)
    pm.goto(URL+"#nehnutelnosti"); pm.wait_for_selector('[data-ponuka="nova"]', timeout=10000); pm.click('[data-ponuka="nova"]'); pm.wait_for_selector(".pf-pata", timeout=10000)
    pm.click('[data-pf="koncept"]'); pm.wait_for_timeout(800); pm.click("[data-sv-pridaj]"); pm.wait_for_timeout(300)
    sirka=pm.evaluate("document.documentElement.scrollWidth")
    check("mobil: interné údaje sa neposúvajú do strán (%s)" % sirka, sirka <= 392)
    pm.screenshot(path=SH+"ponuka_majitel_mobil.png", full_page=True)
    b.close()
print("\n".join(ok)); print("bez chýb JS" if not errs else "\n".join(["ZLE  JS: "+e for e in errs]))
