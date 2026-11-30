import os, subprocess
from playwright.sync_api import sync_playwright
# Konanie o vklade v karte obchodu: číslo konania (v jednotnom tvare), pracovisko z ponuky, prerušené konanie zastaví
# lehotu, „vklad povolený“ odklikne Rozhodnutie katastra; karta obchodu má aj podpis na diaľku.
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
JANA="22222222-2222-2222-2222-222222222222"
sql("update makleri set pristup = array_append(pristup, 'obchody') where id = '%s'" % JANA)
sql("""insert into nehnutelnosti (makler_id, nazov, stav, transakcia, kategoria, typ, cena, obec, okres, ulica, historia_cien)
       values ('%s', 'Byt Kataster Levoča', 'rezervovane', 'predaj', 'byty', '2-izbový byt', 99000, 'Levoča', 'Levoča', 'Nová', '[]')""" % JANA)
BYT=sql("select id from nehnutelnosti where nazov = 'Byt Kataster Levoča'")
sql("""insert into obchody (kancelaria_id, nehnutelnost_id, makler_id, nazov, stav, transakcia, kupujuci_meno, kupujuci_email, kroky)
       values (1, %s, '%s', 'Obchod Kataster', 'kataster', 'predaj', 'Karol Kupec', 'karol@example.sk',
       jsonb_build_object('navrh_kz', '2026-11-10', 'podpis_kz', '2026-11-11', 'kupna_cena', '2026-11-12', 'vklad', to_char(current_date - 5, 'YYYY-MM-DD')))""" % (BYT, JANA))
OB=sql("select id from obchody where nazov = 'Obchod Kataster'")
with sync_playwright() as p:
    b=p.chromium.launch()
    pj=b.new_context(viewport={"width":1300,"height":900}).new_page(); pj.on("pageerror", lambda e: errs.append(str(e)))
    pj.on("dialog", lambda d: d.accept())
    pj.goto(URL); pj.wait_for_selector("#l-email"); pj.fill("#l-email","jana@test.sk"); pj.fill("#l-heslo","Test12345"); pj.click("#f-login button[type=submit]")
    pj.wait_for_selector("#obsah", timeout=20000); pj.wait_for_timeout(1500)
    pj.goto(URL+"#obchody"); pj.wait_for_selector(".obch-r", timeout=15000); pj.wait_for_timeout(400)
    pj.click('[data-obch-upr="%s"]' % OB); pj.wait_for_selector("#obch-det-panel [data-obch-konanie]", timeout=10000); pj.wait_for_timeout(400)
    box="#obch-det-panel [data-obch-konanie] "
    check("pracovisko predvyplnené z ponuky", pj.input_value(box+"[data-obch-kon-prac]") == "Levoča")
    check("lehota katastra beží", pj.locator("#obch-det-panel .obch-lehota").count() == 1)
    pj.fill(box+"[data-obch-kon-cislo]", "v-1234/26"); pj.press(box+"[data-obch-kon-cislo]", "Tab"); pj.wait_for_timeout(1200)
    check("číslo konania v jednotnom tvare", sql("select vklad_cislo || '|' || vklad_pracovisko from obchody where id = %s" % OB) == "V 1234/2026|Levoča"
          and pj.input_value(box+"[data-obch-kon-cislo]") == "V 1234/2026")
    pj.select_option(box+"[data-obch-kon-stav]", "prerusene"); pj.wait_for_timeout(1200)
    check("prerušené: lehota stojí", pj.locator("#obch-det-panel .obch-lehota").count() == 0 and "lehota katastra stojí" in pj.inner_text("#obch-det-panel [data-obch-konanie]"))
    pj.locator("#obch-det-panel [data-obch-konanie]").screenshot(path=SH+"konanie_prerusene.png")
    pj.select_option(box+"[data-obch-kon-stav]", "povolene"); pj.wait_for_timeout(1500)
    check("povolený vklad odklikol rozhodnutie katastra", sql("select kroky ? 'kataster' from obchody where id = %s" % OB) == "t"
          and pj.get_attribute('#obch-det-panel [data-obch-krok="kataster"]', "aria-pressed") == "true")
    check("na karte ostáva číslo a stav", pj.input_value(box+"[data-obch-kon-cislo]") == "V 1234/2026" and "Vklad povolený" in pj.inner_text("#obch-det-panel .obch-konanie-hl"))
    check("karta obchodu má podpis na diaľku", pj.locator("#pd-podpisy-o").count() == 1)
    pj.click('#pd-podpisy-o [data-podpis-novy]'); pj.wait_for_selector("#podpis-okno", timeout=8000)
    check("obchod: druh rezervačná a kupujúci", pj.input_value('#podpis-okno [name="druh"]') == "rezervacna" and pj.input_value('#podpis-okno .podpis-strana [name="meno"]') == "Karol Kupec")
    pj.select_option('#podpis-okno [name="druh"]', "sprostredkovanie"); pj.wait_for_timeout(200)
    check("zmena druhu zmení názov", pj.input_value('#podpis-okno [name="nazov"]').startswith("Dohoda o sprostredkovaní – Obchod Kataster"))
    pj.click("#podpis-okno [data-zavri] >> nth=0")
    pj.locator("#obch-det-panel").screenshot(path=SH+"konanie_povolene.png")
    b.close()
print("\n".join(ok)); print("JS chyby:", errs[:5] if errs else "bez chýb JS")
