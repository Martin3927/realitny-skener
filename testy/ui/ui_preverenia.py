import os
import subprocess
from playwright.sync_api import sync_playwright
# Preverené kancelárie a makléri (migrácia 178): Správa zákazníkov → Preverenia – nová kancelária, maklér pod ňou,
# samostatný maklér, kontrolný zoznam, schválenie, platba až po schválení, odznaky na portáli, mobil.
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
SPRAVA=URL.replace("index.html", "sprava.html")
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
JANA="22222222-2222-2222-2222-222222222222"

with sync_playwright() as p:
    b=p.chromium.launch()
    a=b.new_page(viewport={"width":1300,"height":900}); a.on("pageerror", lambda e: errs.append(str(e)))
    a.on("dialog", lambda d: d.accept("chýba poistná zmluva") if d.type == "prompt" else d.accept())
    a.goto(URL); a.wait_for_selector("#l-email"); a.fill("#l-email","admin@test.sk"); a.fill("#l-heslo","Test12345"); a.click("#f-login button[type=submit]")
    a.wait_for_selector("#obsah", timeout=20000); a.wait_for_timeout(800)
    a.goto(SPRAVA + "#preverenia"); a.wait_for_selector(".sp-prazdne, .sp-tab", timeout=15000); a.wait_for_timeout(500)
    check("záložka Preverenia je zvolená", a.locator('.sp-zalozky a[href="#preverenia"][aria-current="page"]').count() == 1)
    check("prázdny stav bez preverení", a.locator(".sp-prazdne").count() == 1)
    check("odznaky na portáli sú vypnuté", "vypnuté" in a.locator(".pv-portal h3").inner_text())

    # ---- nová kancelária, prepojená s Alpha Reality v Týpkovi
    a.locator('a[href="#prev-nova"]').first.click(); a.wait_for_selector("#pv-nazov")
    check("nová kancelária: cena podľa návrhu 149 €", a.locator("#pv-cena").input_value() == "149")
    a.fill("#pv-nazov", "Alpha Reality s.r.o."); a.fill("#pv-ico", "12345678"); a.fill("#pv-tel", "0905 111 222")
    a.select_option("#pv-typek", "1")
    a.fill("#pvu-prax_od", "2010"); a.fill("#pvu-google_hodnotenie", "4,9"); a.fill("#pvu-google_pocet", "120"); a.fill("#pvu-goaml", "2026-11-21")
    a.locator('[data-pvk=\"goaml\"] input[value=\"ok\"] + span').click()
    a.locator('[data-pvk=\"zalohy\"] input[value=\"ok\"] + span').click()
    a.locator('[data-pvk=\"zmluvy\"] input[value=\"ok\"] + span').click()
    a.locator('[data-pvk=\"opravnenie\"] input[value=\"ok\"] + span').click()
    a.locator('[data-pvk="goaml"] .pvk-pozn').fill("potvrdenie z goAML")
    sum_t=a.locator("#pv-sum").inner_text()
    check("priebežný súčet povinných bodov (%s)" % sum_t, "4 z 10" in sum_t)
    a.locator('#pv-form button[type="submit"]').click(); a.wait_for_function("location.hash.indexOf('#prev/') === 0", timeout=10000); a.wait_for_timeout(800)
    kid=sql("select id from preverenia where druh='kancelaria'")
    check("kancelária je uložená (id %s)" % kid, kid != "")
    check("kancelária je prepojená s Alpha Reality", sql("select kancelaria_id from preverenia where id=%s" % kid) == "1")
    check("údaje sa uložili", sql("select udaje->>'prax_od' || '|' || (udaje->>'google_hodnotenie') from preverenia where id=%s" % kid) == "2010|4.9")
    check("kontrola goAML so stavom a poznámkou", sql("select kontroly->'goaml'->>'s' || '|' || (kontroly->'goaml'->>'p') from preverenia where id=%s" % kid) == "ok|potvrdenie z goAML")
    check("podľa údajov: recenzie Google spĺňajú", a.locator('[data-pvk="recenzie"] .pvk-navrh.ok').count() == 1)
    check("údaje z Týpka (aktívni makléri)", a.locator(".pv-dl").count() == 1 and "Aktívni makléri" in a.locator(".pv-dl").inner_text())
    check("platba pred schválením sa nedá zapísať", a.locator("#pvp-form").count() == 0 and "až po schválení" in a.locator("#pv-platby").inner_text())
    a.screenshot(path=SH+"preverenia_kancelaria.png", full_page=True)

    # ---- maklér pod kanceláriou, prepojený s Janou; prevzatie bodov kancelárie
    a.locator('a[href="#prev-novy/%s"]' % kid).click(); a.wait_for_selector("#pv-nazov")
    check("maklér pod kanceláriou: predvolená kancelária", a.locator("#pv-nadr").input_value() == kid)
    check("maklér pod kanceláriou: cena 49 €", a.locator("#pv-cena").input_value() == "49")
    check("maklér: pole kancelárie mimo zoznamu je skryté", not a.locator("#pv-ktext-pole").is_visible())
    a.fill("#pv-nazov", "Jana Nováková"); a.select_option("#pv-typek", JANA)
    a.locator('#pvu-sluzby input[value="Výkup nehnuteľností"]').check(); a.locator('#pvu-sluzby input[value="Fotenie a točenie dronom"]').check()
    a.fill("#pvu-sluzby_ine", "Sťahovanie"); a.locator("#pvu-bez_kancelarie").check()
    a.fill("#pvu-prax_od", str(__import__("datetime").date.today().year - 1)); a.fill("#pvu-obchody_12m", "8")
    check("podľa údajov: prax nesplnená (1 rok)", a.locator('[data-pvk="prax"] .pvk-navrh.nie').count() == 1)
    a.locator("#pv-prevziat").click(); a.wait_for_timeout(300)
    check("prevzaté body kancelárie (goAML)", a.locator('[data-pvk="goaml"] input[value="ok"]').is_checked())
    check("prevzatá poznámka", "podľa kancelárie" in a.locator('[data-pvk="goaml"] .pvk-pozn').input_value())
    check("videohovor sa neprevzal", not a.locator('[data-pvk="totoznost"] input[value="ok"]').is_checked())
    a.locator('#pv-form button[type="submit"]').click(); a.wait_for_function("location.hash.indexOf('#prev/') === 0 && location.hash !== '#prev/%s'" % kid, timeout=10000); a.wait_for_timeout(800)
    mid=sql("select id from preverenia where makler_id='%s'" % JANA)
    check("maklér je uložený pod kanceláriou", sql("select nadradena_id from preverenia where id=%s" % (mid or 0)) == kid)
    check("služby a bez kancelárie sa uložili", sql("select (udaje->'sluzby')::text || '|' || (udaje->>'sluzby_ine') || '|' || (udaje->>'bez_kancelarie') from preverenia where id=%s" % mid) == '["Výkup nehnuteľností", "Fotenie a točenie dronom"]|Sťahovanie|true')
    check("náhľad: služby a bez kamennej kancelárie", "Sťahovanie" in a.locator("#pv-nahlad").inner_text() and "Bez kamennej kancelárie" in a.locator("#pv-nahlad").inner_text())

    # ---- preverovanie → doplniť (dôvod) → preverovanie → všetky povinné body → schváliť
    a.locator('[data-pv-stav="preverovanie"]').click(); a.wait_for_timeout(900)
    check("stav: preveruje sa", sql("select stav from preverenia where id=%s" % mid) == "preverovanie")
    a.locator('[data-pv-stav="doplnit"]').click(); a.wait_for_timeout(900)
    check("stav: treba doplniť s dôvodom", sql("select stav || '|' || dovod from preverenia where id=%s" % mid) == "doplnit|chýba poistná zmluva")
    check("dôvod sa ukáže v hlavičke", "chýba poistná zmluva" in a.locator(".pv-dovod").inner_text())
    a.locator('[data-pv-stav="preverovanie"]').click(); a.wait_for_timeout(900)
    for k in ["totoznost", "kancelaria", "prax", "obchody", "aml_skolenie", "recenzie", "inzeraty", "dopyt"]:
        a.locator('[data-pvk="%s"] input[value="ok"] + span' % k).click()
    sum_t=a.locator("#pv-sum").inner_text()
    check("všetky povinné body makléra (%s)" % sum_t, "12 z 12" in sum_t)
    a.locator('[data-pv-stav="schvalene"]').click(); a.wait_for_timeout(1000)
    check("schválené – čaká na platbu", sql("select stav from preverenia where id=%s" % mid) == "schvalene")
    check("kontroly sa uložili spolu so schválením", sql("select count(*) from jsonb_object_keys((select kontroly from preverenia where id=%s))" % mid) == "12")
    check("formulár platby po schválení", a.locator("#pvp-form").count() == 1)
    check("po schválení je platba hore (pred formulárom)", a.evaluate("document.querySelector('#pv-platby').compareDocumentPosition(document.querySelector('#pv-form')) & 4") > 0)
    check("náhľad pre kupujúcich: pečať a výhody", a.locator("#pv-nahlad .pv-pecat").count() == 1 and a.locator("#pv-nahlad .pv-nahlad-v li").count() >= 2)

    # ---- tlačidlo Uhradené vyplní platbu za rok a zapne odznak
    a.locator("[data-pv-platba]").click(); a.wait_for_timeout(600)
    check("Uhradené: kurzor v sume", a.evaluate("document.activeElement && document.activeElement.id") == "pvp-suma")
    check("Uhradené: platí do o rok", a.locator("#pvp-do").input_value() != "")
    check("1 rok: suma 49 €", a.locator("#pvp-suma").input_value() in ("49", "49.00"))
    a.locator('#pvp-form button[type="submit"]').click(); a.wait_for_timeout(1200)
    check("po platbe platí odznak", sql("select stav || '|' || (platne_do > current_date + 360) from preverenia where id=%s" % mid) == "aktivne|true")
    check("v hlavičke: Platí do", "Platí do" in a.locator(".sp-uvod .sp-stav").inner_text())
    check("po zaplatení je platba dole a je tlačidlo Predĺžiť o rok", a.evaluate("document.querySelector('#pv-platby').compareDocumentPosition(document.querySelector('#pv-form')) & 2") > 0 and a.locator("[data-pv-platba]").inner_text() == "Predĺžiť o rok")
    hist=a.locator(".pv-hist li").count()
    check("história má 6 záznamov (%d)" % hist, hist == 6)
    a.screenshot(path=SH+"preverenia_makler.png", full_page=True)

    # ---- samostatný maklér mimo Týpka
    a.goto(SPRAVA + "#prev-novy"); a.wait_for_selector("#pv-nazov"); a.wait_for_timeout(300)
    check("samostatný maklér: cena 79 €", a.locator("#pv-cena").input_value() == "79")
    a.fill("#pv-nazov", "Samo Samostatný"); a.fill("#pv-ktext", "Iná realitka"); a.fill("#pv-email", "samo@example.sk")
    a.fill("#pvu-google_hodnotenie", "7")
    a.locator('#pv-form button[type="submit"]').click(); a.wait_for_timeout(600)
    check("zlé hodnotenie sa neuloží", sql("select count(*) from preverenia where nazov='Samo Samostatný'") == "0")
    a.fill("#pvu-google_hodnotenie", "4.2")
    a.locator('#pv-form button[type="submit"]').click(); a.wait_for_timeout(1200)
    check("samostatný maklér je uložený", sql("select kancelaria_text from preverenia where nazov='Samo Samostatný'") == "Iná realitka")

    # ---- prehľad: kancelária, maklér pod ňou, samostatný; dlaždice; filtre
    a.goto(SPRAVA + "#preverenia"); a.wait_for_selector(".sp-tab"); a.wait_for_timeout(500)
    riadky=a.locator(".sp-riadok.sp-pv:not(.sp-th)").count()
    check("prehľad: 3 preverenia (%d)" % riadky, riadky == 3)
    check("maklér je odsadený pod kanceláriou", a.locator(".sp-riadok.pv-pod:has-text('Jana Nováková')").count() == 1)
    check("skupina samostatných maklérov", a.locator(".pv-skupina").count() == 1)
    check("dlaždica Platné odznaky = 1", a.locator(".sp-dl").first.locator("b").inner_text() == "1")
    a.locator('[data-pvd="kancelaria"]').click(); a.wait_for_timeout(300)
    check("filter Kancelárie", a.locator(".sp-riadok.sp-pv:not(.sp-th)").count() == 1)
    a.locator('[data-pvd="makler"]').click(); a.wait_for_timeout(300)
    check("filter Makléri", a.locator(".sp-riadok.sp-pv:not(.sp-th)").count() == 2)
    a.locator('[data-pvd=""]').click(); a.wait_for_timeout(300)
    a.select_option("#pv-stav", "platne"); a.wait_for_timeout(300)
    check("filter Platné odznaky: len Jana (kancelária ako nadpis)", a.locator(".sp-riadok.pv-pod").count() == 1 and a.locator(".sp-riadok.sp-pv:not(.sp-th)").count() == 2)
    a.select_option("#pv-stav", "bezne"); a.wait_for_timeout(300)
    a.screenshot(path=SH+"preverenia_prehlad.png", full_page=True)

    # ---- odznaky na portáli
    a.locator("#pv-portal").click(); a.wait_for_timeout(1000)
    check("odznaky na portáli zapnuté", sql("select hodnota from nastavenia where kluc='preverenia_portal'") == "true")
    check("text: 1 platné preverenie prepojené s Týpkom", "1 platnom preverení" in a.locator(".pv-portal").inner_text())
    port=sql("set role anon; select portal_preverenia()").splitlines()[-1]
    check("portál vidí odznak Jany (%s)" % port[:80], JANA in port)
    a.locator("#pv-portal").click(); a.wait_for_timeout(1000)
    check("odznaky na portáli vypnuté", sql("select hodnota from nastavenia where kluc='preverenia_portal'") == "false")

    # ---- odobratie a zmazanie
    a.goto(SPRAVA + "#prev/" + mid); a.wait_for_selector('[data-pv-stav="odobrate"]'); a.wait_for_timeout(300)
    a.locator('[data-pv-stav="odobrate"]').click(); a.wait_for_timeout(1000)
    check("odznak odobratý s dôvodom", sql("select stav || '|' || dovod from preverenia where id=%s" % mid) == "odobrate|chýba poistná zmluva")
    a.goto(SPRAVA + "#prev/" + kid); a.wait_for_selector("#pv-zmaz"); a.wait_for_timeout(300)
    a.locator("#pv-zmaz").click(); a.wait_for_timeout(600)
    check("kancelária s maklérom sa nezmaže", sql("select count(*) from preverenia where id=%s" % kid) == "1")

    # ---- mobil
    m=b.new_page(viewport={"width":390,"height":844}, is_mobile=True, has_touch=True); m.on("pageerror", lambda e: errs.append(str(e)))
    m.goto(URL); m.wait_for_selector("#l-email"); m.fill("#l-email","admin@test.sk"); m.fill("#l-heslo","Test12345"); m.click("#f-login button[type=submit]")
    m.wait_for_selector("#obsah", timeout=20000); m.wait_for_timeout(500)
    m.goto(SPRAVA + "#prev/" + kid); m.wait_for_selector("#pv-form"); m.wait_for_timeout(800)
    sirka=m.evaluate("document.documentElement.scrollWidth")
    check("mobil: detail bez vodorovného posúvania (%d)" % sirka, sirka <= 392)
    m.screenshot(path=SH+"preverenia_mobil.png", full_page=True)
    m.goto(SPRAVA + "#preverenia"); m.wait_for_selector(".sp-tab"); m.wait_for_timeout(500)
    sirka=m.evaluate("document.documentElement.scrollWidth")
    check("mobil: prehľad bez vodorovného posúvania (%d)" % sirka, sirka <= 392)

    # ---- bežný maklér sa do Preverení nedostane
    j=b.new_page(viewport={"width":1300,"height":900}); j.on("pageerror", lambda e: errs.append(str(e)))
    j.goto(URL); j.wait_for_selector("#l-email"); j.fill("#l-email","jana@test.sk"); j.fill("#l-heslo","Test12345"); j.click("#f-login button[type=submit]")
    j.wait_for_selector("#obsah", timeout=20000); j.wait_for_timeout(500)
    j.goto(SPRAVA + "#preverenia"); j.wait_for_timeout(2000)
    check("maklér: Sem nemáš prístup", "nemáš prístup" in j.locator("#sp").inner_text())
    b.close()

for x in ok: print(x)
print("bez chýb JS" if not errs else "chyby JS: " + "; ".join(errs))
