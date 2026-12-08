import os, subprocess
from playwright.sync_api import sync_playwright
# Školiaci program (migrácia 193): lekcie sa odomykajú po úspešnom teste, test s časom, výsledok, pokusy a prehľad pre admina.
# Otázky sú vymyslené – skutočné testy sú len v produkčnej databáze.
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
JANA="22222222-2222-2222-2222-222222222222"
def pdf(strany):
    obj=[]; kids=" ".join("%d 0 R" % (3+2*i) for i in range(strany))
    obj.append("<< /Type /Catalog /Pages 2 0 R >>"); obj.append("<< /Type /Pages /Kids [%s] /Count %d >>" % (kids, strany))
    for i in range(strany):
        txt=("BT /F1 28 Tf 70 760 Td (Lekcia) Tj 0 -40 Td /F1 18 Tf (Strana %d) Tj ET" % (i+1)).encode("latin1")
        obj.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents %d 0 R /Resources << /Font << /F1 %d 0 R >> >> >>" % (4+2*i, 3+2*strany))
        obj.append(b"<< /Length %d >>\nstream\n" % len(txt) + txt + b"\nendstream")
    obj.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    out=b"%PDF-1.4\n"; pos=[]
    for n,o in enumerate(obj):
        pos.append(len(out)); o=o if isinstance(o,bytes) else o.encode("latin1"); out+=b"%d 0 obj\n" % (n+1) + o + b"\nendobj\n"
    x=len(out); out+=b"xref\n0 %d\n0000000000 65535 f \n" % (len(obj)+1) + b"".join(b"%010d 00000 n \n" % p for p in pos)
    out+=b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(obj)+1, x)
    return out
PDF=pdf(2)
RUB=sql("select id from dokumenty_rubriky where kancelaria_id = 1 and nazov = 'Školiaci program'")
sql("update dokumenty_rubriky set zamknuta = false where id = %s" % RUB)
for i,n in enumerate(["Úvod do štúdia","Lekcia 1 – Vstup do realitného biznisu","Lekcia 2 – Nábor nehnuteľností"]):
    c="1/skol-ui-000%d.pdf" % i
    sql("insert into dokumenty (kancelaria_id, rubrika_id, nazov, cesta, velkost, strany, poradie) values (1, %s, '%s', '%s', %d, 2, %d)" % (RUB, n, c, len(PDF), i+1))
    sql("insert into storage.objects (bucket_id, name) values ('dokumenty', '%s') on conflict do nothing" % c)
D=dict(l.split("|") for l in sql("select poradie || '|' || id from dokumenty where rubrika_id = %s" % RUB).splitlines())
sql("""insert into skolenie_testy (kancelaria_id, rubrika_id, dokument_id, nazov, popis, otazky, min_body, minuty) values
 (1, %s, %s, 'Test č. 1', 'Otázky k lekcii 1', '[{"t":"Ktoré mestá sú v našich okresoch?","m":[{"t":"Spišská Nová Ves","ok":true},{"t":"Poprad","ok":false},{"t":"Levoča","ok":true}]},{"t":"Čo platí o províziách?","m":[{"t":"provízia je čistý zárobok","ok":false},{"t":"od provízie sa odrátajú náklady","ok":true},{"t":"provízia je vždy 10 %%","ok":false}]}]', 5, 15),
 (1, %s, %s, 'Test č. 2', null, '[{"t":"Čo je nábor?","m":[{"t":"získanie zákazky","ok":true},{"t":"predaj bytu","ok":false}]}]', 2, 15)""" % (RUB, D["2"], RUB, D["3"]))
T1=sql("select id from skolenie_testy where nazov = 'Test č. 1'"); T2=sql("select id from skolenie_testy where nazov = 'Test č. 2'")
def uloz(route, req):
    if req.method=="GET" and "skol-ui-" in req.url: return route.fulfill(status=200, content_type="application/pdf", body=PDF)
    return route.fulfill(status=200, content_type="application/json", body="{}")
def prihlas(b, vp, email, mobil=False):
    ctx=b.new_context(viewport=vp, is_mobile=mobil, has_touch=mobil, device_scale_factor=2 if mobil else 1)
    pg=ctx.new_page(); pg.on("pageerror", lambda e: errs.append(str(e)))
    pg.route("**/storage/v1/object/dokumenty**", uloz)
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",email); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1200); return pg
def skolenie(pg):
    pg.goto(URL+"#dokumenty"); pg.wait_for_selector(".dok-rubriky", timeout=15000)
    pg.locator(".dok-rub", has_text="Školiaci program").locator(".dok-rub-otvor").click()
    pg.wait_for_selector(".skol-zoznam", timeout=10000); pg.wait_for_timeout(500)
def oznac(pg, q, m, chcem=True):
    i=pg.locator('input[data-q="%d"][data-m="%d"]' % (q, m))
    if i.is_checked()!=chcem: i.locator("xpath=..").click()

with sync_playwright() as p:
    b=p.chromium.launch()
    pj=prihlas(b, {"width":390,"height":844}, "jana@test.sk", mobil=True)
    pj.on("dialog", lambda d: d.accept())
    skolenie(pj)
    t=pj.inner_text(".dok-rub-detail")
    check("postup 0 z 2", "Zložené testy: 0 z 2" in t)
    check("Úvod a Lekcia 1 sa dajú otvoriť", pj.locator('[data-dok-citaj="%s"]' % D["1"]).count()==1 and pj.locator('[data-dok-citaj="%s"]' % D["2"]).count()==1)
    check("Lekcia 2 je zamknutá s dôvodom", pj.locator('[data-dok-citaj="%s"]' % D["3"]).count()==0 and "Odomkne sa po úspešnom teste: Test č. 1" in pj.locator('.dok-pol-zamk[data-id="%s"]' % D["3"]).inner_text())
    check("Test 1 ide hneď za lekciou 1", pj.evaluate("(function(){var a=document.querySelector('[data-dok-citaj=\"%s\"]').closest('.dok-pol'); return a.nextElementSibling && a.nextElementSibling.dataset.test})()" % D["2"])==T1)
    check("Test 1 sa dá spustiť, Test 2 nie", pj.locator('[data-skol-zacni="%s"]' % T1).count()==1 and pj.locator('[data-skol-zacni="%s"]' % T2).count()==0)
    check("admin tlačidlá maklérka nevidí", pj.locator('[data-skol="vysledky"], [data-skol-zarad]').count()==0)
    pj.locator(".dok-rub-detail").screenshot(path=SH+"skolenie_maklerka_zaciatok.png")
    # neúspešný pokus
    pj.click('[data-skol-zacni="%s"]' % T1); pj.wait_for_selector(".skol-testbox", timeout=10000)
    check("test: 2 otázky po 3 možnostiach", pj.locator(".skol-q").count()==2 and pj.locator(".skol-m").count()==6)
    check("beží čas", "14:" in pj.inner_text(".skol-cas") or "15:00" in pj.inner_text(".skol-cas"))
    check("v stránke nie je kľúč", '"ok"' not in pj.content())
    oznac(pj,0,0); oznac(pj,0,1)
    pj.locator(".skol-testbox").screenshot(path=SH+"skolenie_test.png")
    pj.click('[data-skol="odovzdat"]'); pj.wait_for_selector(".skol-vysledok", timeout=10000)
    t=pj.inner_text(".skol-vysledok")
    check("neúspech 3 z 6 (Q1: a ✓ b ✗ c ✗ = 1 bod, Q2 nič = 2 body)", "Tentoraz to nevyšlo" in t)
    check("body podľa servera", sql("select body || '/' || max_body || '|' || uspech from skolenie_pokusy where makler_id = '%s' order by id desc limit 1" % JANA)=="3/6|false")
    check("chybné otázky 1 a 2", "v otázkach 1, 2" in t)
    pj.locator(".skol-vysledok").screenshot(path=SH+"skolenie_neuspech.png")
    # nový pokus, odchod uprostred, pokračovanie s uloženými odpoveďami
    pj.click('[data-skol-znova="%s"]' % T1); pj.wait_for_selector(".skol-testbox", timeout=10000)
    check("nový pokus je prázdny", pj.locator(".skol-m input:checked").count()==0)
    oznac(pj,0,0); oznac(pj,0,2)
    pj.click('[data-skol="spat"]'); pj.wait_for_selector(".skol-zoznam", timeout=10000); pj.wait_for_timeout(800)
    check("v zozname Pokračovať v teste", "Pokračovať v teste" in pj.inner_text('[data-test="%s"]' % T1))
    pj.click('[data-skol-zacni="%s"]' % T1); pj.wait_for_selector(".skol-testbox", timeout=10000)
    check("odpovede ostali", pj.is_checked('input[data-q="0"][data-m="0"]') and pj.is_checked('input[data-q="0"][data-m="2"]'))
    check("ten istý pokus", sql("select count(*) from skolenie_pokusy where makler_id = '%s'" % JANA)=="2")
    oznac(pj,1,1)
    pj.click('[data-skol="odovzdat"]'); pj.wait_for_selector(".skol-vysledok", timeout=10000)
    t=pj.inner_text(".skol-vysledok")
    check("úspech 6 z 6", "Test je zložený" in t and "6" in pj.inner_text(".skol-skore"))
    check("odomkla sa Lekcia 2", "Lekcia 2 – Nábor nehnuteľností" in t)
    pj.locator(".skol-vysledok").screenshot(path=SH+"skolenie_uspech.png")
    pj.click('.skol-vysledok [data-skol="spat"]'); pj.wait_for_selector(".dok-citac", timeout=10000)
    check("Pokračovať otvorí Lekciu 2", "Lekcia 2" in pj.inner_text(".dok-lista"))
    pj.wait_for_selector(".dok-strana.hotova canvas", timeout=20000)
    check("Lekcia 2 sa načítala", pj.locator(".dok-strana.hotova canvas").count()>=1)
    skolenie(pj)
    check("postup 1 z 2", "Zložené testy: 1 z 2" in pj.inner_text(".skol-postup"))
    check("Test 1 zložený, Test 2 odomknutý", "Zložený · najlepšie 6 z 6" in pj.inner_text('[data-test="%s"]' % T1) and pj.locator('[data-skol-zacni="%s"]' % T2).count()==1)
    # vypršaný čas: rozpracovaný pokus spred 55 s sa odovzdá sám
    sql("insert into skolenie_pokusy (test_id, kancelaria_id, makler_id, zaciatok) values (%s, 1, '%s', now() - interval '14 minutes 54 seconds')" % (T2, JANA))
    skolenie(pj)
    pj.click('[data-skol-zacni="%s"]' % T2); pj.wait_for_selector(".skol-testbox", timeout=10000)
    check("zostáva pár sekúnd a čas je červený", pj.locator(".skol-cas-malo").count()==1)
    oznac(pj,0,0)
    pj.wait_for_selector(".skol-vysledok", timeout=15000)
    check("po čase sa odovzdal sám a v limite je to úspech", sql("select uspech || '|' || po_case || '|' || body from skolenie_pokusy where test_id = %s" % T2)=="true|false|2")
    pj.close()
    # ---------------------------------------------------------------- admin
    pa=prihlas(b, {"width":1300,"height":900}, "admin@test.sk")
    pa.on("dialog", lambda d: d.accept())
    skolenie(pa)
    check("admin má všetko odomknuté", pa.locator(".dok-pol-zamk").count()==0)
    pa.click('[data-skol="vysledky"]'); pa.wait_for_selector(".skol-vys table", timeout=10000)
    riad=pa.locator(".skol-vys tbody tr", has_text="Jana")
    check("Jana: test 1 ✓ 6/6 na 2 pokusy, test 2 ✓", "✓ 6/6" in riad.inner_text() and "2×" in riad.inner_text() and "✓ 2/2" in riad.inner_text())
    riad.locator('[data-skol-bunka="%s|%s"]' % (JANA, T1)).click(); pa.wait_for_selector(".skol-det", timeout=5000)
    check("detail: dva pokusy", pa.locator(".skol-pokus").count()==2)
    pa.locator(".skol-pokus-h", has_text="Nezložený").click(); pa.wait_for_selector(".skol-kluc", timeout=5000)
    check("pri pokuse vidno, čo označila a kde chybovala", "neoznačené, hoci je správna" in pa.inner_text(".skol-kluc") and "označené, ale nie je správna" in pa.inner_text(".skol-kluc"))
    pa.locator(".skol-vys").screenshot(path=SH+"skolenie_admin_vysledky.png")
    pa.click('.skol-vys-th[data-skol-kluc="%s"]' % T1); pa.wait_for_timeout(500)
    check("kľúč testu", "Kľúč · Test č. 1" in pa.inner_text(".skol-det") and pa.locator(".skol-kluc li li.spravna").count()==3)
    # zaradenie testu 2 nikam → maklér ho nevidí
    pa.select_option('[data-skol-zarad="%s"]' % T2, ""); pa.wait_for_timeout(1200)
    check("test 2 nezaradený", sql("select coalesce(dokument_id::text, 'null') || '|' || na_konci from skolenie_testy where id = %s" % T2)=="null|false")
    check("admin vidí nezaradený test", "Nezaradený" in pa.inner_text('[data-test="%s"]' % T2))
    pa.select_option('[data-skol-zarad="%s"]' % T2, "koniec"); pa.wait_for_timeout(1200)
    check("test 2 na konci", sql("select na_konci from skolenie_testy where id = %s" % T2)=="t")
    # formulár: postupne sa dá vypnúť a zapnúť
    pa.click('[data-dok="uprav-rub"]'); pa.wait_for_selector('.dok-form [name="postupne"]')
    check("vo formulári je zapnuté Postupne", pa.is_checked('.dok-form [name="postupne"]'))
    pa.click('.dok-form [data-dok="zrus"]')
    b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
