# Skener: hľadanie podľa vloženého odkazu alebo čísla inzerátu (aj keď ho skrývajú filtre, napr. prevzatý kolegom)
# a upozornenie, keď výsledky hľadania skrývajú filtre (15. 12. 2026 – Martin nenašiel dva inzeráty z Bazoša).
import os, subprocess
from playwright.sync_api import sync_playwright
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAqc",q],capture_output=True,text=True).stdout.strip()
JANA="22222222-2222-2222-2222-222222222222"
sql("""insert into inzeraty (id, portal, portaly, url, nazov, typ, izby, cena, obec, okres, predajca, predajca_typ, popis, prvy_krat, naposledy, aktivny)
  values ('bazos:197998565', 'bazos', '{bazos}', 'https://reality.bazos.sk/inzerat/197998565/2-izbovy-byt.php', '2 izbový byt', 'byt', 2, 108000,
          'Spišská Nová Ves', 'Spišská Nová Ves', 'MU', 'sukromny', 'Slnečný byt na sídlisku Mier, ulica Jilemnického', now() - interval '17 days', now(), true),
         ('bazos:198200584', 'bazos', '{bazos}', 'https://reality.bazos.sk/inzerat/198200584/4izbovy-byt.php', '4izbovy byt', 'byt', 4, 157000,
          'Spišská Nová Ves', 'Spišská Nová Ves', 'Kamil', 'sukromny', 'Predám 4-izbový byt na sídl. Mier, ul. J. Wolkera 30.', now() - interval '11 days', now(), true)""")
# 2-izbový prevzal kolega (Jana) – pri filtri Voľné ho admin nevidí
sql("insert into prevzatia (inzerat_id, makler_id, prevzate, kancelaria_id) values ('bazos:197998565', '%s', now(), 1) on conflict (inzerat_id, kancelaria_id) do update set makler_id = excluded.makler_id, prevzate = now()" % JANA)
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def ids(pg): return pg.evaluate("[...document.querySelectorAll('#list .card')].map(c=>c.dataset.id)")
def hladaj(pg, t):
    pg.fill("#q", t); pg.wait_for_timeout(700)
with sync_playwright() as p:
    b=p.chromium.launch(); pg=b.new_page(viewport={"width":1300,"height":900}); pg.on("pageerror", lambda e: errs.append(str(e)))
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email","admin@test.sk"); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1000)
    if pg.locator("#prip-okno").count(): pg.keyboard.press("Escape")
    pg.goto(URL+"#inzeraty"); pg.wait_for_selector("#q", timeout=20000); pg.wait_for_timeout(1500)
    if not pg.locator('[data-seg="praca"] [data-v="volne"]').is_visible() and pg.locator("#f-viac").count(): pg.click("#f-viac"); pg.wait_for_timeout(300)
    pg.click('[data-seg="praca"] [data-v="volne"]'); pg.wait_for_timeout(500)
    hladaj(pg, "https://reality.bazos.sk/inzerat/197998565/2-izbovy-byt.php")
    check("vložený odkaz nájde inzerát, hoci je prevzatý a filter je Voľné", ids(pg)==["bazos:197998565"])
    check("oznam: hľadám podľa odkazu", "podľa odkazu" in pg.inner_text(".hl-oznam"))
    pg.screenshot(path=SH+"hladanie_odkaz.png")
    hladaj(pg, "reality.bazos.sk/inzerat/198200584/4izbovy-byt.php?x=1")
    check("odkaz bez https a s parametrom tiež", ids(pg)==["bazos:198200584"])
    hladaj(pg, "198200584")
    check("číslo inzerátu z Bazoša", ids(pg)==["bazos:198200584"])
    hladaj(pg, "https://reality.bazos.sk/inzerat/111111111/dom.php")
    check("neznámy odkaz: oznam, že v skeneri nie je", pg.locator(".hl-oznam.warn").count()==1 and len(ids(pg))==0)
    hladaj(pg, "Jilemnického")
    check("text pri filtri Voľné prevzatý inzerát nenájde", "bazos:197998565" not in ids(pg))
    check("…ale upozorní, že ho skrývajú filtre", pg.locator("[data-hladaj-vsade]").count()==1 and "ešte 1 inzerát" in pg.inner_text(".hl-oznam"))
    pg.screenshot(path=SH+"hladanie_skryte_filtrami.png")
    pg.click("[data-hladaj-vsade]"); pg.wait_for_timeout(600)
    check("Hľadať vo všetkých ho ukáže", "bazos:197998565" in ids(pg) and pg.locator("[data-hladaj-vsade]").count()==0)
    hladaj(pg, "")
    # celkové hľadanie (lupa hore)
    pg.click('[data-act="hladaj"]'); pg.wait_for_selector("#hladaj-okno input")
    pg.fill("#hladaj-okno input", "https://reality.bazos.sk/inzerat/198200584/4izbovy-byt.php"); pg.wait_for_timeout(600)
    check("lupa hore: odkaz nájde inzerát v skeneri", "4izbovy byt" in pg.inner_text("#hladaj-okno .hladaj-vysl"))
    b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
