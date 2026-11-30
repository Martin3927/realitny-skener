import os, subprocess
from playwright.sync_api import sync_playwright
# Trh: prehľad zo skenera (dlaždice, grafy, izby, najdlhšie na trhu, zlacnené, po mesiacoch), filtre, príspevok s obrázkom,
# PDF pre majiteľa, pripomienka pre administrátora; na karte inzerátu doba na trhu aj s predošlým inzerátom.
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
sql("update inzeraty set okres = 'Spišská Nová Ves' where okres = 'Levoča'")
sql("""insert into inzeraty (id, portal, nazov, typ, izby, cena, plocha, okres, obec, predajca_typ, publikovane, prvy_krat, naposledy, aktivny, historia_cien, url)
values
  ('t:stary', 'bazos', 'Starý byt Levoča', 'byt', 3, 99000, 70, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 180)::timestamptz, now(), true, '[]', 'https://example.sk/1'),
  ('t:predany', 'bazos', 'Predaný byt', 'byt', 2, 90000, 60, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 70)::timestamptz, (current_date - 30)::timestamptz, false,
     jsonb_build_array(jsonb_build_array(to_char(current_date - 70, 'YYYY-MM-DD'), 95000), jsonb_build_array(to_char(current_date - 50, 'YYYY-MM-DD'), 90000)), 'https://example.sk/2'),
  ('t:lacnie', 'bazos', 'Zlacnený byt Levoča', 'byt', 3, 100000, 80, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 120)::timestamptz, now(), true,
     jsonb_build_array(jsonb_build_array(to_char(current_date - 120, 'YYYY-MM-DD'), 120000), jsonb_build_array(to_char(current_date - 60, 'YYYY-MM-DD'), 110000), jsonb_build_array(to_char(current_date - 5, 'YYYY-MM-DD'), 100000)), 'https://example.sk/3'),
  ('t:predtym', 'bazos', 'Byt znova', 'byt', 1, 70000, 35, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 60)::timestamptz, (current_date - 10)::timestamptz, false, '[]', 'https://example.sk/4'),
  ('t:znova', 'bazos', 'Byt znova Levoča', 'byt', 1, 69000, 35, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 8)::timestamptz, now(), true, '[]', 'https://example.sk/5'),
  ('t:dom', 'bazos', 'Dom Levoča', 'dom', 5, 200000, 150, 'Levoča', 'Levoča', 'sukromny', null, (current_date - 20)::timestamptz, now(), true, '[]', 'https://example.sk/6')""")
sql("""insert into inzeraty_predtym (inzerat_id, zhody) values ('t:znova', jsonb_build_array(jsonb_build_object('id', 't:predtym', 'od', (current_date - 60)::timestamptz, 'do', (current_date - 10)::timestamptz,
       'fotiek', 3, 'cena', 70000, 'portal', 'bazos', 'nazov', 'Byt znova')))""")
with sync_playwright() as p:
    b=p.chromium.launch()
    pa=b.new_context(viewport={"width":1300,"height":900}).new_page(); pa.on("pageerror", lambda e: errs.append(str(e)))
    pa.goto(URL); pa.wait_for_selector("#l-email"); pa.fill("#l-email","admin@test.sk"); pa.fill("#l-heslo","Test12345"); pa.click("#f-login button[type=submit]")
    pa.wait_for_selector("#obsah", timeout=20000); pa.wait_for_timeout(1500)
    check("Trh v menu", pa.locator('[data-tab="trh"], a[href="#trh"]').count() >= 1 or "Trh" in pa.inner_text("body"))
    pa.goto(URL+"#trh"); pa.wait_for_selector(".ptr-dlazdice", timeout=15000); pa.wait_for_timeout(500)
    # okres SNV je prvý; prepneme na Levoču
    pa.select_option('[data-ptrf="okres"]', "Levoča"); pa.wait_for_selector(".ptr-dlazdice", timeout=15000); pa.wait_for_timeout(800)
    t=pa.inner_text(".ptr-dlazdice").replace("\xa0", " ")
    check("dlaždice: na trhu 3, medián 1 414 €/m², málo údajov o predaji (2)", "3" in t and "1 414 €" in t and "z 2 zmiznutých" in t and "90 dní" in t)
    check("graf ceny a pohybu", pa.locator(".ptr-ciara polyline").count() == 1 and pa.locator(".ptr-dva").count() >= 6)
    check("byty podľa izieb", "Byty podľa počtu izieb" in pa.inner_text(".ptr") and "3-izbové" in pa.inner_text(".ptr"))
    zoz=pa.inner_text(".ptr-zoz >> nth=0")
    check("najdlhšie na trhu: starý byt (aspoň), znova zverejnený", "Starý byt Levoča" in zoz and "aspoň 180 dní" in zoz and "zverejnený znova" in zoz)
    check("najviac zlacnené", "Zlacnený byt Levoča" in pa.inner_text(".ptr-zoz >> nth=1") and "16,7 %" in pa.inner_text(".ptr-zoz >> nth=1"))
    check("tabuľka po mesiacoch", pa.locator(".ptr-tab >> nth=1").locator("tbody tr").count() >= 6)
    pa.screenshot(path=SH+"trh_pc.png", full_page=True)
    # filter izieb a druhu
    pa.select_option('[data-ptrf="izby"]', "3"); pa.wait_for_timeout(1500)
    check("filter 3-izbové", "3-izbové byty" in pa.inner_text(".ptr-hl") and pa.locator(".ptr-dl b >> nth=0").inner_text().strip() == "2")
    pa.select_option('[data-ptrf="typ"]', "dom"); pa.wait_for_timeout(1500)
    check("domy: bez izieb", pa.locator('[data-ptrf="izby"]').count() == 0 and pa.locator(".ptr-dl b >> nth=0").inner_text().strip() == "1")
    pa.select_option('[data-ptrf="typ"]', "byt"); pa.wait_for_timeout(1500)
    # príspevok
    pa.click('[data-ptr="prispevok"]'); pa.wait_for_selector("#ptr-prisp", timeout=8000); pa.wait_for_timeout(1500)
    txt=pa.input_value("#ptr-text")
    check("text príspevku", "📊 Ako sa v mesiaci" in txt and "okrese Levoča" in txt and "Bazoš" not in txt and "bazos" not in txt.lower())
    check("obrázok príspevku 1080 × 1080", pa.evaluate("(() => { var c = document.getElementById('ptr-obr'); return c.width + 'x' + c.height; })()") == "1080x1080")
    pa.locator("#ptr-obr").screenshot(path=SH+"trh_prispevok.png")
    with pa.expect_download() as d: pa.click('[data-ptr="obrazok"]')
    check("obrázok sa stiahne", d.value.suggested_filename.startswith("prehlad-trhu-"))
    # PDF pre majiteľa
    with pa.expect_popup() as po: pa.click('[data-ptr="pdf"]')
    pdf=po.value; pdf.wait_for_load_state()
    tp=pdf.inner_text("body").replace("\xa0", " ").lower()
    check("PDF pre majiteľa", "prehľad trhu" in tp and "levoča" in tp and "po mesiacoch" in tp and "nie o skutočné predajné ceny" in tp and "\n0\n" not in tp)
    pdf.screenshot(path=SH+"trh_pdf.png", full_page=True); pdf.close()
    # pripomienka
    pa.uncheck("[data-ptr-pripominat]"); pa.wait_for_timeout(800)
    check("pripomienka vypnutá", sql("select _nk('trh_pripomenut', 1)") == "false" and sql("select _trh_mesiac_cron()") == "0")
    pa.check("[data-ptr-pripominat]"); pa.wait_for_timeout(800)
    check("pripomienka zapnutá", sql("select _trh_mesiac_cron()") == "1")
    # mobil
    pm=b.new_context(viewport={"width":390,"height":844}).new_page(); pm.on("pageerror", lambda e: errs.append(str(e)))
    pm.goto(URL); pm.wait_for_selector("#l-email"); pm.fill("#l-email","jana@test.sk"); pm.fill("#l-heslo","Test12345"); pm.click("#f-login button[type=submit]")
    pm.wait_for_selector("#obsah", timeout=20000); pm.wait_for_timeout(1500)
    pm.goto(URL+"#trh"); pm.wait_for_selector(".ptr-dlazdice", timeout=15000); pm.select_option('[data-ptrf="okres"]', "Levoča"); pm.wait_for_timeout(1500)
    check("mobil: bez posúvania do strany", pm.evaluate("document.documentElement.scrollWidth") <= 392)
    pm.screenshot(path=SH+"trh_mobil.png", full_page=True)
    # karta inzerátu: doba na trhu
    pm.goto(URL+"#inzeraty"); pm.wait_for_timeout(2500)
    pm.goto(URL+"#inzeraty/t:znova"); pm.wait_for_timeout(2000)
    c=pm.locator('article.card[data-id="t:znova"]')
    check("karta: spolu s predošlým inzerátom 60 dní", c.count() == 1 and "spolu s predošlým inzerátom 60 dní" in c.inner_text())
    b.close()
print("\n".join(ok)); print("JS chyby:", errs[:5] if errs else "bez chýb JS")
