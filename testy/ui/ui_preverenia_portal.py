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
sql("insert into preverenia (druh, nazov, kancelaria_id, stav) values ('kancelaria', 'Alpha Reality', 1, 'schvalene')")
KID=sql("select id from preverenia where kancelaria_id=1")
sql("insert into preverenia (druh, nazov, nadradena_id, makler_id, stav) values ('makler', 'Jana Nováková', %s, '%s', 'schvalene')" % (KID, JANA))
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
    check("Jana má odznak Preverený maklér", jana.locator(".pv-odznak").count() == 1 and "Preverený maklér" in jana.locator(".pv-odznak").inner_text())
    check("odznak má dátum platnosti v popise", "platí do" in (jana.locator(".pv-odznak").get_attribute("title") or ""))
    check("Peter (ešte sa preveruje) odznak nemá", peter.locator(".pv-odznak").count() == 0)
    jana.screenshot(path=SH+"preverenia_portal_makler.png")
    pg.close()

    pg=otvor(b, PORTAL + "?kancelaria=alpha")
    pg.wait_for_selector(".kn-hlava:not(.kn-kostra)", timeout=15000); pg.wait_for_timeout(500)
    check("stránka kancelárie: odznak Preverená kancelária", pg.locator(".kn-cipy .pv-odznak").count() == 1)
    check("stránka kancelárie: odznak aj pri Jane v zozname maklérov", pg.locator(".kn-sek .mk:has-text('Jana Nováková') .pv-odznak").count() == 1)
    pg.locator(".kn-hlava").screenshot(path=SH+"preverenia_portal_kancelaria.png")
    pg.close()

    pg=otvor(b, PORTAL + "?id=" + BYT_J)
    pg.wait_for_selector(".makler-hl", timeout=15000); pg.wait_for_timeout(1500)
    check("detail ponuky Jany: odznak pri maklérovi", pg.locator(".makler-hl .pv-odznak").count() == 1)
    check("detail ponuky: odznak pri kancelárii", pg.locator(".kanc-logo .pv-odznak").count() == 1)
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
    b.close()

for x in ok: print(x)
print("bez chýb JS" if not errs else "chyby JS: " + "; ".join(errs))
