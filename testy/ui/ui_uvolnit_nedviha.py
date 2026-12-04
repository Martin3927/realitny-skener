import os
import subprocess
from playwright.sync_api import sync_playwright
# Uvoľnenie vymaže Nedvíha (migrácia 174): karta je po uvoľnení čistá, pripomienka zmizne, kolega musí sám zavolať
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
sql("delete from pripomienky; delete from aktivity; delete from prevzatia; insert into telefony (inzerat_id, kancelaria_id, telefon, zadal) values ('bazos:d1',1,'0905 111 222','22222222-2222-2222-2222-222222222222') on conflict (inzerat_id, kancelaria_id) do update set telefon=excluded.telefon")
def prihlas(b, mail, vp):
    pg=b.new_page(viewport=vp); pg.add_init_script("Object.defineProperty(Notification, 'permission', {get: () => 'default'});"); pg.on("pageerror", lambda e: errs.append(str(e)))
    pg.add_init_script("window._t=[];document.addEventListener('DOMContentLoaded',function(){var t=document.getElementById('toast');if(t)new MutationObserver(function(){window._t.push(t.textContent)}).observe(t,{childList:true,characterData:true,subtree:true});});")
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",mail); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1000); return pg
def karta(pg, iid):
    pg.goto(URL+"#inzeraty"); pg.wait_for_selector(".card", timeout=20000); pg.wait_for_timeout(500)
    return pg.locator('.card[data-id="%s"]' % iid)
with sync_playwright() as p:
    b=p.chromium.launch()
    # Jana: prevezme, Nedvíha, SMS, potom Uvoľniť
    pg=prihlas(b,"jana@test.sk",{"width":1300,"height":900})
    k=karta(pg,"bazos:d1")
    k.locator('[data-act="prevziat"]').click(); pg.wait_for_timeout(1200)
    k.locator('[data-act="nedviha"]').click(); pg.wait_for_timeout(1500)
    check("po Nedvíha: stav Volané: Nedvíha", "Volané: Nedvíha" in k.inner_text())
    check("po Nedvíha: tlačidlo Poslať SMS", k.locator(".sms-btn").count()==1)
    k.locator('[data-act="sms"]').click(); pg.wait_for_timeout(1200)
    check("SMS poslaná zapísaná", sql("select count(*) from prevzatia where inzerat_id='bazos:d1' and sms is not null")=="1")
    u=k.locator('[data-act="uvolnit"]')
    check("Uvoľniť má popis o Nedvíha", "Nedvíha sa vymaže" in (u.get_attribute("title") or ""))
    pg.evaluate("window._t=[]"); u.click(); pg.wait_for_timeout(1800)
    t=" ".join(pg.evaluate("window._t"))
    check("toast: %s" % t[:90], "Nedvíha sa vymazala" in t)
    txt=k.inner_text()
    check("karta: Voľný – nikto nevolal", "Voľný – nikto nevolal" in txt and "Nedvíha ·" not in txt)
    check("karta: bez ✓ SMS a bez tlačidla Poslať SMS", "✓ SMS" not in txt and k.locator(".sms-btn").count()==0)
    check("karta: výzva Najprv zavolaj", "Najprv zavolaj" in txt)
    check("pripomienka Znova zavolať zrušená", sql("select count(*) from pripomienky where druh='volat' and zrusena is null and hotovo is null")=="0")
    check("karta hneď bez Znova zavolať (bez obnovenia stránky)", "Znova zavolať" not in txt)
    pg.click("#zvon-btn"); pg.wait_for_timeout(700)
    check("zvonček bez Znova zavolať", pg.locator('.prip:has-text("Znova zavolať")').count()==0)
    k.screenshot(path=SH+"uvolnit_nedviha_karta.png")
    pg.close()
    # Peter v mobile: čistá karta, SMS sa nedá, kým sám nezavolá
    pg=prihlas(b,"peter@test.sk",{"width":390,"height":844})
    k=karta(pg,"bazos:d1")
    check("mobil: Voľný – nikto nevolal", "Voľný – nikto nevolal" in k.inner_text())
    check("mobil: bez Poslať SMS, s výzvou zavolať", k.locator(".sms-btn").count()==0 and "Najprv zavolaj" in k.inner_text())
    check("mobil: bez posúvania do strany", pg.evaluate("document.documentElement.scrollWidth")<=390)
    k.screenshot(path=SH+"uvolnit_nedviha_mobil.png")
    pg.close()
    # Admin: Presunúť na → voľný vymaže Nedvíha
    sql("insert into prevzatia (inzerat_id, kancelaria_id, makler_id, prevzate, upravene) values ('bazos:c3',1,'22222222-2222-2222-2222-222222222222',now(),now()) on conflict (inzerat_id, kancelaria_id) do update set makler_id=excluded.makler_id, prevzate=now()")
    sql("update prevzatia set posledny_vysledok='Nedvíha', posledny_hovor=now(), pocet_hovorov=1 where inzerat_id='bazos:c3'")
    pg=prihlas(b,"admin@test.sk",{"width":1300,"height":900})
    k=karta(pg,"bazos:c3")
    pg.evaluate("window._t=[]"); k.locator('select[data-act="presun"]').select_option("__volny"); pg.wait_for_timeout(1800)
    t=" ".join(pg.evaluate("window._t"))
    check("admin presun na voľný: toast %s" % t[:70], "Nedvíha sa vymazala" in t)
    check("admin presun: karta čistá", "Voľný – nikto nevolal" in k.inner_text())
    check("admin presun v databáze", sql("select count(*) from prevzatia where inzerat_id='bazos:c3' and makler_id is null and posledny_vysledok is null")=="1")
    pg.close(); b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
