# Skener: vložený odkaz, ktorý v skeneri nie je → Týpek prečíta text inzerátu (funkcia precitaj-odkaz, v teste podvrhnutá)
# a ukáže podobné inzeráty: ten istý byt od realitky na inom portáli (rovnaká cena, plocha, slová) a rovnaký telefón.
import os, subprocess, json
from playwright.sync_api import sync_playwright
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAqc",q],capture_output=True,text=True).stdout.strip()
sql("""insert into inzeraty (id, portal, portaly, url, nazov, typ, izby, cena, plocha, obec, okres, predajca, predajca_typ, popis, prvy_krat, naposledy, aktivny) values
  ('nehnutelnosti:Wolk30', 'nehnutelnosti', '{nehnutelnosti}', 'https://www.nehnutelnosti.sk/detail/Wolk30/4-izbovy-byt', 'Na predaj 4-izbový byt na sídlisku Mier', 'byt', 4, 157000, 86.5,
   'Spišská Nová Ves', 'Spišská Nová Ves', 'RK Domov', 'rk', 'Ponúkame na predaj 4-izbový byt na sídlisku Mier, Wolkerova ulica, 86,5 m², tehlové jadro, loggia.', now() - interval '3 days', now(), true),
  ('bazos:111222333', 'bazos', '{bazos}', 'https://reality.bazos.sk/inzerat/111222333/garaz.php', 'Garáž Levoča', 'garaz', null, 15000, 18,
   'Levoča', 'Levoča', 'Peter', 'sukromny', 'Predám garáž v Levoči, volajte 0905 123 456.', now() - interval '20 days', now(), true),
  ('bazos:444555666', 'bazos', '{bazos}', 'https://reality.bazos.sk/inzerat/444555666/3izb.php', '3-izbový byt Mier', 'byt', 3, 120000, 68,
   'Spišská Nová Ves', 'Spišská Nová Ves', 'Jana', 'sukromny', 'Predám 3-izbový byt na sídlisku Tarča.', now() - interval '5 days', now(), true)""")
sql("insert into telefony (inzerat_id, telefon, kancelaria_id) values ('bazos:111222333', '0905123456', 1)")
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
ODK="https://reality.bazos.sk/inzerat/999999999/4izbovy-byt.php"
STRANKA={"ok": True, "titul": "4izbovy byt", "popis": "Predám 4-izbovy byt na sidl. Mier, ul. J. Wolkera 30. Tehlové jadro, loggia, 86,5 m2.",
         "text": "Spišská Nová Ves", "cena": 157000, "plocha": 86.5, "izby": 4, "telefony": ["0905123456"]}
volania=[]
def funkcia(route):
    telo=json.loads(route.request.post_data or "{}"); volania.append(telo.get("url"))
    if "888888888" in (telo.get("url") or ""): return route.fulfill(status=200, content_type="application/json", body=json.dumps({"chyba": "Inzerát na portáli už nie je (stránka neexistuje)."}), headers={"access-control-allow-origin": "*"})
    route.fulfill(status=200, content_type="application/json", body=json.dumps(STRANKA), headers={"access-control-allow-origin": "*"})
with sync_playwright() as p:
    b=p.chromium.launch(); pg=b.new_page(viewport={"width":1300,"height":900}); pg.on("pageerror", lambda e: errs.append(str(e)))
    pg.route("**/functions/v1/precitaj-odkaz**", funkcia)
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email","admin@test.sk"); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1000)
    if pg.locator("#prip-okno").count(): pg.keyboard.press("Escape")
    pg.goto(URL+"#inzeraty"); pg.wait_for_selector("#q", timeout=20000); pg.wait_for_timeout(1500)
    pg.fill("#q", ODK); pg.wait_for_timeout(2000)
    ids=pg.evaluate("[...document.querySelectorAll('#list .card')].map(c=>c.dataset.id)")
    check("Týpek prečítal stránku z odkazu (raz)", volania==[ODK])
    check("prvý je ten istý byt od realitky na inom portáli", bool(ids) and ids[0]=="nehnutelnosti:Wolk30")
    z=pg.inner_text(".zhoda-riadok") if pg.locator(".zhoda-riadok").count() else ""
    check("dôvod zhody: rovnaká cena aj plocha (%s)" % z[:80], "rovnaká cena" in z and "rovnaká plocha" in z)
    check("nájde aj inzerát s rovnakým telefónom", "bazos:111222333" in ids and "rovnaký telefón" in pg.inner_text("#list"))
    check("iný byt (3-izbový, iná cena) medzi výsledkami nie je", "bazos:444555666" not in ids)
    check("oznam: v skeneri nie je, podobajú sa…", "najviac podobajú" in pg.inner_text(".hl-oznam") and "0905 123 456" in pg.inner_text(".hl-oznam"))
    pg.screenshot(path=SH+"hladanie_podla_textu.png")
    pg.fill("#q", "https://reality.bazos.sk/inzerat/888888888/dom.php"); pg.wait_for_timeout(1500)
    check("stránka sa nedá prečítať: zrozumiteľný oznam", pg.locator(".hl-oznam.warn").count()==1 and "už nie je" in pg.inner_text(".hl-oznam"))
    pg.fill("#q", ODK); pg.wait_for_timeout(800)
    check("ten istý odkaz znova – bez ďalšieho sťahovania", volania.count(ODK)==1)
    b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
