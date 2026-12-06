import os
import subprocess
from playwright.sync_api import sync_playwright
# Odznak Preverený maklér / Preverená kancelária na portáli Týpkove nehnuteľnosti (migrácia 178).
# Portál volá ostrú databázu – test jeho dopyty presmeruje na lokálnu bránu (Supabase → localhost).
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
BASE=URL.replace("index.html", ""); PORTAL=BASE + "web/nehnutelnosti/index.html"
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
JANA="22222222-2222-2222-2222-222222222222"; PETER="33333333-3333-3333-3333-333333333333"

sql("""insert into nehnutelnosti (makler_id, nazov, stav, transakcia, kategoria, typ, cena, obec, okres, izby, plocha_uzitkova, historia_cien)
       values ('%s', 'Byt Jany', 'aktivne', 'predaj', 'byty', '3-izbový byt', 150000, 'Smižany', 'Spišská Nová Ves', 3, 70, '[]'),
              ('%s', 'Byt Petra', 'aktivne', 'predaj', 'byty', '2-izbový byt', 90000, 'Smižany', 'Spišská Nová Ves', 2, 50, '[]')""" % (JANA, PETER))
BYT_J=sql("select id from nehnutelnosti where nazov='Byt Jany'"); BYT_P=sql("select id from nehnutelnosti where nazov='Byt Petra'")
sql("insert into preverenia (druh, nazov, kancelaria_id, adresa, stav) values ('kancelaria', 'Alpha Reality', 1, 'Letná 1, Spišská Nová Ves', 'schvalene')")
KID=sql("select id from preverenia where kancelaria_id=1")
sql("""insert into preverenia (druh, nazov, nadradena_id, makler_id, stav, udaje, kontroly) values ('makler', 'Jana Nováková', %s, '%s', 'schvalene',
       '{"rsc": true, "prax_od": 2012, "google_hodnotenie": 4.9, "google_pocet": 87, "sluzby": ["Výkup nehnuteľností", "3D virtuálne prehliadky"], "sluzby_ine": "Fotenie a točenie dronom"}', '{"skolenia": {"s": "ok"}, "prax": {"s": "ok"}, "recenzie": {"s": "ok"}, "zalohy": {"s": "ok"}, "totoznost": {"s": "ok"}}')""" % (KID, JANA))
sql("insert into preverenia (druh, nazov, nadradena_id, makler_id, stav) values ('makler', 'Peter Kováč', %s, '%s', 'preverovanie')" % (KID, PETER))
sql("insert into preverenia_platby (preverenie_id, suma, obdobie_od, obdobie_do) select id, 49, current_date, current_date + 364 from preverenia where makler_id='%s'" % JANA)
sql("insert into preverenia_platby (preverenie_id, suma, obdobie_od, obdobie_do) values (%s, 149, current_date, current_date + 364)" % KID)
check("príprava: Jana a kancelária majú platný odznak", sql("select count(*) from preverenia where stav='aktivne'") == "2")

def otvor(b, adresa, mobil=False):
    pg=b.new_page(viewport={"width":390,"height":844}, is_mobile=True, has_touch=True) if mobil else b.new_page(viewport={"width":1300,"height":900})
    pg.on("pageerror", lambda e: errs.append(str(e)))
    CORS={"access-control-allow-origin": "*", "access-control-allow-headers": "*", "access-control-allow-methods": "GET, POST, OPTIONS"}
    def presmeruj(route):
        if route.request.method == "OPTIONS": return route.fulfill(status=204, headers=CORS)
        u=route.request.url.replace("https://uwxziqapghlyktwpipjd.supabase.co", BASE.rstrip("/"))
        r=route.fetch(url=u)
        route.fulfill(status=r.status, headers=dict(r.headers, **CORS), body=r.body())
    pg.route("https://uwxziqapghlyktwpipjd.supabase.co/**", presmeruj)
    pg.route(lambda u: not u.startswith(BASE) and not u.startswith("https://uwxziqapghlyktwpipjd.supabase.co") and not u.startswith("data:"), lambda r: r.abort())
    pg.goto(adresa); pg.wait_for_timeout(2500)
    return pg

with sync_playwright() as p:
    b=p.chromium.launch()
    # 1) odznaky vypnuté (predvolene) – nikde nič
    pg=otvor(b, PORTAL + "#makleri")
    pg.wait_for_selector(".mk", timeout=15000)
    check("vypnuté: makléri na portáli (%d)" % pg.locator(".mk").count(), pg.locator(".mk").count() >= 2)
    check("vypnuté: žiadny odznak pri makléroch", pg.locator(".mk .pv-odznak").count() == 0)
    pg.close()

    # 2) zapnuté – Jana áno, Peter (preveruje sa) nie, kancelária áno
    sql("insert into nastavenia (kluc, hodnota) values ('preverenia_portal', 'true') on conflict (kluc) do update set hodnota = 'true'")
    pg=otvor(b, PORTAL + "#makleri")
    pg.wait_for_selector(".mk", timeout=15000); pg.wait_for_timeout(500)
    jana=pg.locator(".mk:has-text('Jana Nováková')"); peter=pg.locator(".mk:has-text('Peter Kováč')")
    check("Jana má odznak Overený maklér", jana.locator(".pv-odznak").count() == 1 and "Overený maklér" in jana.locator(".pv-odznak").inner_text())
    roll=jana.locator(".pv-roll")
    check("panel je zbalený", jana.locator(".pv-odznak").get_attribute("aria-expanded") == "false" and not roll.locator(".pv-panel").is_visible())
    jana.locator(".pv-odznak").click(); pg.wait_for_timeout(700)
    check("klik rozbalí panel (bez novej stránky)", jana.locator(".pv-odznak").get_attribute("aria-expanded") == "true" and roll.locator(".pv-panel").is_visible() and "#makleri" in pg.url)
    check("v paneli je pečať", roll.locator("svg.pv-pecat").count() == 1)
    check("odporúčanie", "Tohto makléra Vám odporúčame na predaj alebo kúpu" in roll.inner_text())
    vyh=roll.locator(".pv-vyhody li").all_inner_texts()
    check("výhody: RSc., prax, Google, zálohy (%s)" % " / ".join(x.replace("\n", " ") for x in vyh), len(vyh) == 4 and vyh[0].startswith("Titul RSc.") and "v realitách" in vyh[1] and "4,9" in vyh[2])
    check("overili sme + platnosť", "Overili sme:" in roll.inner_text() and "platí do" in roll.inner_text())
    sl=roll.locator(".pv-sluzby li").all_inner_texts()
    check("čo zabezpečí: výkup, 3D, dron (%s)" % " / ".join(sl), sl == ["Výkup nehnuteľností", "3D virtuálne prehliadky", "Fotenie a točenie dronom"])
    check("kancelária: adresa preverenej kancelárie", "Kancelária: Letná 1, Spišská Nová Ves" in roll.locator(".pv-kanc").inner_text())
    check("Peter (ešte sa preveruje) odznak nemá", peter.locator(".pv-odznak").count() == 0)
    sirka_pecate=roll.locator("svg.pv-pecat").bounding_box()["width"]
    check("väčšia pečať v paneli (%d px)" % sirka_pecate, sirka_pecate >= 128)
    jana.screenshot(path=SH+"preverenia_portal_makler.png")
    jana.locator(".pv-odznak").click(); pg.wait_for_timeout(700)
    check("druhý klik zbalí", jana.locator(".pv-odznak").get_attribute("aria-expanded") == "false" and not roll.locator(".pv-panel").is_visible())
    pg.close()

    # stránka overenia
    pg=otvor(b, PORTAL + "?stranka=overenie")
    pg.wait_for_selector(".ov-hlava", timeout=15000); pg.wait_for_timeout(1500)
    check("overenie: nadpis", "nedostane hocikto" in pg.locator(".ov-hlava h1").inner_text())
    check("overenie: veľká pečať v hlavičke (%d px)" % pg.locator(".ov-pecat svg").bounding_box()["width"], pg.locator(".ov-pecat svg").bounding_box()["width"] >= 160)
    check("overenie: 6 krokov a 5 oblastí", pg.locator(".ov-kroky li").count() == 6 and pg.locator(".ov-oblast").count() == 5)
    check("overenie: pečať sa nedá kúpiť, bez zmienky o platbe", "Žiadne skratky" in pg.locator(".ov-pravidla").inner_text() and "plat" not in pg.locator(".ov-hlava").inner_text().lower() and "zaplat" not in pg.locator("#detail").inner_text().lower())
    check("overenie: sľub spokojnosti a 3 dôvody", "naozaj spokojní" in pg.locator(".ov-slub").inner_text() and pg.locator(".ov-preco-k").count() == 3)
    check("overenie: zoznam – kancelária a Jana, bez Petra", pg.locator("#ov-mriezka .ov-kn").count() == 1 and pg.locator("#ov-mriezka .mk:has-text('Jana Nováková')").count() == 1 and pg.locator("#ov-mriezka .mk:has-text('Peter Kováč')").count() == 0)
    check("overenie: titulok stránky", "Overený maklér" in pg.title())
    pg.screenshot(path=SH+"preverenia_overenie.png", full_page=True)
    pg.locator("#ov-mriezka .mk:has-text('Jana Nováková') .pv-odznak").click(); pg.wait_for_timeout(700)
    check("overenie: pečať v zozname sa rozbalí", pg.locator("#ov-mriezka .mk:has-text('Jana Nováková') .pv-panel").is_visible())
    pg.close()
    # z panela na stránku overenia (bez novej stránky)
    pg=otvor(b, PORTAL + "#makleri")
    pg.wait_for_selector(".mk", timeout=15000); pg.wait_for_timeout(500)
    j=pg.locator("#mk-mriezka .mk:has-text('Jana Nováková')"); j.locator(".pv-odznak").click(); pg.wait_for_timeout(700)
    j.locator(".pv-ako").click(); pg.wait_for_selector(".ov-hlava", timeout=10000)
    check("odkaz Ako overujeme otvorí stránku overenia", "stranka=overenie" in pg.url)
    pg.go_back(); pg.wait_for_timeout(1200)
    check("späť na portál", pg.locator(".ov-hlava").count() == 0 and "stranka=overenie" not in pg.url)
    pg.locator(".mk-overenie").click(); pg.wait_for_selector(".ov-hlava", timeout=10000)
    check("odkaz v sekcii Makléri vedie na overenie", "stranka=overenie" in pg.url)
    pg.close()
    m=otvor(b, PORTAL + "?stranka=overenie", True); m.wait_for_selector(".ov-hlava", timeout=15000); m.wait_for_timeout(1500)
    sirka=m.evaluate("document.documentElement.scrollWidth")
    check("mobil: stránka overenia bez vodorovného posúvania (%d)" % sirka, sirka <= 392)
    m.screenshot(path=SH+"preverenia_overenie_mobil.png", full_page=True)
    m.close()

    pg=otvor(b, PORTAL + "?kancelaria=alpha")
    pg.wait_for_selector(".kn-hlava:not(.kn-kostra)", timeout=15000); pg.wait_for_timeout(500)
    check("stránka kancelárie: odznak Overená kancelária", pg.locator(".kn-cipy .pv-odznak").count() == 1 and "Overená kancelária" in pg.locator(".kn-cipy .pv-odznak").inner_text())
    pg.locator(".kn-cipy .pv-odznak").click(); pg.wait_for_timeout(700)
    check("stránka kancelárie: rozbalená pečať pod hlavičkou", pg.locator(".pv-kn .pv-panel").is_visible() and "Túto kanceláriu Vám odporúčame" in pg.locator(".pv-kn").inner_text())
    check("stránka kancelárie: odznak aj pri Jane v zozname maklérov", pg.locator(".kn-sek .mk:has-text('Jana Nováková') .pv-odznak").count() == 1)
    pg.screenshot(path=SH+"preverenia_portal_kancelaria.png", clip={"x": 0, "y": 0, "width": 1300, "height": 900})
    pg.close()

    pg=otvor(b, PORTAL + "?id=" + BYT_J)
    pg.wait_for_selector(".makler-hl", timeout=15000); pg.wait_for_timeout(1500)
    check("detail ponuky Jany: odznak pri maklérovi", pg.locator(".makler-hl .pv-odznak").count() == 1)
    check("detail ponuky: odznak pri kancelárii", pg.locator(".kanc-logo .pv-odznak").count() == 1)
    pg.locator(".makler-hl .pv-odznak").click(); pg.wait_for_timeout(700)
    check("detail ponuky: rozbalí sa panel makléra, nie kancelárie", pg.locator(".makler .pv-panel:visible").count() == 1 and "Tohto makléra" in pg.locator(".makler .pv-panel:visible").inner_text())
    pg.locator(".makler").screenshot(path=SH+"preverenia_portal_detail.png")
    pg.close()
    pg=otvor(b, PORTAL + "?id=" + BYT_P)
    pg.wait_for_selector(".makler-hl", timeout=15000); pg.wait_for_timeout(1500)
    check("detail ponuky Petra: bez odznaku makléra", pg.locator(".makler-hl .pv-odznak").count() == 0)
    check("detail ponuky Petra: kancelária odznak má", pg.locator(".kanc-logo .pv-odznak").count() == 1)
    # mobil
    m=otvor(b, PORTAL + "?id=" + BYT_J, True); m.wait_for_selector(".makler-hl", timeout=15000); m.wait_for_timeout(1500)
    sirka=m.evaluate("document.documentElement.scrollWidth")
    check("mobil: detail s odznakom bez vodorovného posúvania (%d)" % sirka, sirka <= 392 and m.locator(".makler-hl .pv-odznak").count() == 1)
    m.locator(".makler-hl .pv-odznak").click(); m.wait_for_timeout(800)
    sirka=m.evaluate("document.documentElement.scrollWidth")
    check("mobil: rozbalený panel bez vodorovného posúvania (%d)" % sirka, sirka <= 392 and m.locator(".makler .pv-panel:visible").count() == 1)
    m.locator(".makler").screenshot(path=SH+"preverenia_portal_mobil.png")
    b.close()

for x in ok: print(x)
print("bez chýb JS" if not errs else "chyby JS: " + "; ".join(errs))
