import os
import subprocess
from playwright.sync_api import sync_playwright
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAqc",q],capture_output=True,text=True).stdout.strip()
def sqlas(mail, q): return subprocess.run(["bash", os.path.join(os.path.dirname(__file__), "..", "prostredie", "sqlas.sh"), mail, q], capture_output=True, text=True)
# dva hovory Jany na dva rôzne inzeráty, jeden získaný do ponuky → úspešnosť 50 %; tri hovory na ten istý inzerát sa rátajú ako jeden oslovený
sql("""insert into aktivity(inzerat_id, makler_id, typ, vysledok, kancelaria_id)
 select x.i, m.id, 'hovor', x.v, 1 from makleri m, (values ('bazos:b2','Nedvíha'),('bazos:b2','Volať neskôr'),('bazos:b2','Získaný do ponuky'),('bazos:c2','Nedvíha')) x(i,v) where m.email='jana@test.sk'""")

URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); ok=[]; errs=[]
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def prihlas(b, mail, vp):
    pg=b.new_page(viewport=vp); pg.on("pageerror", lambda e: errs.append(str(e)))
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",mail); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(800)
    return pg
def mena(pg, sel): return [x.strip().split("\n")[0] for x in pg.locator(sel).all_inner_texts()]
with sync_playwright() as p:
    b=p.chromium.launch()
    pg=prihlas(b,"admin@test.sk",{"width":1300,"height":900})
    # úspešnosť vo Výkone
    pg.goto(URL+"#vykon"); pg.wait_for_timeout(1500); pg.locator('[data-obd="7_dni"]').click(); pg.wait_for_timeout(1500)
    jana=pg.locator(".vm-karta", has_text="Jana").first
    check("výkon: úspešnosť Jany 50 %", "50 %" in jana.locator(".vm-usp").inner_text() and "získal 1 z 2 oslovených" in jana.locator(".vm-usp").inner_text())
    peter=pg.locator(".vm-karta", has_text="Peter").first
    check("výkon: bez hovorov pomlčka", "–" in peter.locator(".vm-usp-h b").inner_text() and "nikoho neoslovil" in peter.locator(".vm-usp").inner_text())
    check("výkon: stĺpec Úspešnosť v tabuľke", pg.locator('.vykon-tbl thead th', has_text="Úspešnosť").count()==1 and "50 %" in pg.locator(".vykon-tbl tr", has_text="Jana").first.inner_text())
    # poradie maklérov
    pg.goto(URL+"#makleri"); pg.wait_for_timeout(1200)
    pg.locator("#mk-poradie").click(); pg.wait_for_timeout(400)
    r=mena(pg, ".mk-por .mk-r-meno b")
    check("poradie: zoznam na ukladanie", len(r)>=3 and pg.locator('.mk-por [data-mk-por="hore"]').first.is_disabled())
    posl=r[-1]
    for _ in range(len(r)-1):
        pg.locator(".mk-por", has_text=posl).locator('[data-mk-por="hore"]').click(); pg.wait_for_timeout(500)
    r2=mena(pg, ".mk-por .mk-r-meno b")
    check("poradie: posledný je po posunoch prvý", r2[0]==posl and r2[1:]==r[:-1])
    check("poradie: uložené v databáze", sql("select string_agg(meno, '|' order by poradie) from makleri where poradie is not null")=="|".join(r2))
    # ťahanie myšou: prvého potiahnem pod posledného
    prvy=pg.locator(".mk-por").first; r3=mena(pg, ".mk-por .mk-r-meno b")
    b1=prvy.bounding_box(); b2=pg.locator(".mk-por").last.bounding_box()
    pg.mouse.move(b1["x"]+200, b1["y"]+b1["height"]/2); pg.mouse.down()
    pg.mouse.move(b1["x"]+200, b1["y"]+b1["height"]/2+20, steps=3); pg.mouse.move(b2["x"]+200, b2["y"]+b2["height"]+10, steps=8); pg.mouse.up(); pg.wait_for_timeout(700)
    r4=mena(pg, ".mk-por .mk-r-meno b")
    check("poradie: potiahnutím myšou sa prvý dostane na koniec", r4==r3[1:]+r3[:1])
    check("poradie: ťahanie sa uložilo", sql("select string_agg(meno, '|' order by poradie) from makleri where poradie is not null")=="|".join(r4))
    # späť: posledného potiahnem nad prvého
    b1=pg.locator(".mk-por").last.bounding_box(); b2=pg.locator(".mk-por").first.bounding_box()
    pg.mouse.move(b1["x"]+200, b1["y"]+b1["height"]/2); pg.mouse.down()
    pg.mouse.move(b1["x"]+200, b1["y"]+b1["height"]/2-20, steps=3); pg.mouse.move(b2["x"]+200, b2["y"]-10, steps=8); pg.mouse.up(); pg.wait_for_timeout(700)
    check("poradie: potiahnutím späť je pôvodné poradie", mena(pg, ".mk-por .mk-r-meno b")==r3 and pg.locator(".mk-por-uchyt").count()==len(r3))
    pg.locator("#mk-poradie").click(); pg.wait_for_timeout(400)
    check("poradie: bežný zoznam maklérov ho drží", mena(pg, "#mk-riadky .mk-riadok .mk-r-meno b")[0].startswith(posl))
    pg.goto(URL+"#vykon"); pg.wait_for_timeout(1500)
    po=pg.locator(".vykon-tbl").first.locator("tbody tr:not(.spolu) td:first-child").all_inner_texts()
    check("poradie: platí aj v tabuľke Výkonu", len(po)>=3 and posl in po[0] and r[0] in po[1])
    check("poradie: platí aj v kartách Výkonu", posl in pg.locator(".vm-karta").first.inner_text() and "Zoradené podľa poradia" in pg.locator(".vykon").inner_text())
    check("poradie: Vyhľadajte makléra na portáli ho drží", sql("select string_agg(x->>'meno', '|') from jsonb_array_elements(portal_makleri()->'makleri') x") in ("", None) or sql("select (portal_makleri()->'makleri'->0->>'meno') like '%'||(select meno from makleri where poradie=(select min(m.poradie) from makleri m join jsonb_array_elements(portal_makleri()->'makleri') x on (x->>'id')::uuid=m.id))||'%'")=="t")
    check("poradie: web kancelárie má poradie pri maklérovi", sql("select pg_get_functiondef('public._verejny_web_kancelarie(weby,jsonb,boolean)'::regprocedure) like '%''poradie'', m.poradie%'")=="t")
    check("poradie: web kancelárie dostane tím v tom istom poradí", sql("select string_agg(m.meno, '|' order by m.poradie nulls last, m.meno) from makleri m where m.aktivny and m.kancelaria_id=1")=="|".join(r2))
    # zrušenie
    pg.goto(URL+"#makleri"); pg.wait_for_timeout(1000); pg.locator("#mk-poradie").click(); pg.wait_for_timeout(300)
    pg.locator('[data-mk-por="zrus"]').click(); pg.wait_for_timeout(700)
    check("poradie: zrušenie vráti poradie podľa mena", sql("select count(*) from makleri where poradie is not null")=="0")
    # mobil
    pg.set_viewport_size({"width":390,"height":800}); pg.wait_for_timeout(300)
    check("poradie v mobile: bez posúvania do strany", pg.evaluate("document.documentElement.scrollWidth")<=390)
    pg.close()
    # hovor, ktorý administrátor zapíše pri inzeráte makléra, sa vo Výkone ráta maklérovi
    sqlas("peter@test.sk", "select prevziat('bazos:c3')")
    v=sqlas("admin@test.sk", "select zapisat_hovor('bazos:c3', 'Získaný do ponuky', null)")
    check("hovor za makléra: zapísaný s menom makléra", sql("select count(*) from aktivity a join makleri m on m.id=a.za_makler_id join makleri w on w.id=a.makler_id where a.inzerat_id='bazos:c3' and a.typ='hovor' and m.email='peter@test.sk' and w.email='admin@test.sk'")=="1")
    pg=prihlas(b,"admin@test.sk",{"width":1300,"height":900})
    pg.goto(URL+"#vykon"); pg.wait_for_timeout(1500); pg.locator('[data-obd="7_dni"]').click(); pg.wait_for_timeout(1500)
    pk=pg.locator(".vm-karta", has_text="Peter").first.inner_text(); ak=pg.locator(".vm-karta", has_text="Martin").first.inner_text()
    check("hovor za makléra: získaný do ponuky má maklér", "100 %" in pk and "získal 1 z 1" in pk)
    check("hovor za makléra: administrátorovi sa neráta", "nikoho neoslovil" in ak)
    pg.close()
    # maklér poradie meniť nesmie
    v=sqlas("jana@test.sk", "select ulozit_poradie_maklerov(array(select id from makleri))")
    check("poradie: maklér ho nezmení", "administr" in (v.stdout+v.stderr).lower() and sql("select count(*) from makleri where poradie is not null")=="0")
    b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
