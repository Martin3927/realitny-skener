import os, json, subprocess, re
from playwright.sync_api import sync_playwright
# Kto a ako dlho čítal dokumenty (migrácia 176): čítačka meria aktívny čas a najďalej stranu, admin vidí prehľad pri dokumente
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def sql(q): return subprocess.run(["psql","-h","127.0.0.1","-p","54322","-U","postgres","-d","typek","-tAc",q],capture_output=True,text=True).stdout.strip()
JANA="22222222-2222-2222-2222-222222222222"; PETER="33333333-3333-3333-3333-333333333333"

def pdf(strany):
    obj=[]; kids=" ".join("%d 0 R" % (3+2*i) for i in range(strany))
    obj.append("<< /Type /Catalog /Pages 2 0 R >>"); obj.append("<< /Type /Pages /Kids [%s] /Count %d >>" % (kids, strany))
    for i in range(strany):
        txt=("BT /F1 28 Tf 70 760 Td (Navod) Tj 0 -40 Td /F1 18 Tf (Strana %d) Tj ET" % (i+1)).encode("latin1")
        obj.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents %d 0 R /Resources << /Font << /F1 %d 0 R >> >> >>" % (4+2*i, 3+2*strany))
        obj.append(b"<< /Length %d >>\nstream\n" % len(txt) + txt + b"\nendstream")
    obj.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    out=b"%PDF-1.4\n"; pos=[]
    for n,o in enumerate(obj):
        pos.append(len(out)); o=o if isinstance(o,bytes) else o.encode("latin1"); out+=b"%d 0 obj\n" % (n+1) + o + b"\nendobj\n"
    x=len(out); out+=b"xref\n0 %d\n0000000000 65535 f \n" % (len(obj)+1) + b"".join(b"%010d 00000 n \n" % p for p in pos)
    out+=b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(obj)+1, x)
    return out
PDF=pdf(3); CESTA="1/citanie-test-0001.pdf"
sql("insert into dokumenty (kancelaria_id, rubrika_id, nazov, popis, cesta, velkost, strany) select 1, id, 'Návod na skener', '', '%s', %d, 3 from dokumenty_rubriky where kancelaria_id = 1 and nazov like 'Manuál%%' limit 1" % (CESTA, len(PDF)))
sql("insert into storage.objects (bucket_id, name) values ('dokumenty', '%s') on conflict do nothing" % CESTA)
DOK=sql("select id from dokumenty where cesta = '%s'" % CESTA)
def uloz(route, req):
    if req.method=="GET" and CESTA in req.url: return route.fulfill(status=200, content_type="application/pdf", body=PDF)
    return route.fulfill(status=200, content_type="application/json", body="{}")
def prihlas(b, vp, email, mobil=False):
    ctx=b.new_context(viewport=vp, is_mobile=mobil, has_touch=mobil, device_scale_factor=2 if mobil else 1)
    pg=ctx.new_page(); pg.on("pageerror", lambda e: errs.append(str(e)))
    pg.add_init_script("window.TYPEK_DOK_NECINNOST = 4000; window.TYPEK_DOK_PING = 3;")
    pg.route("**/storage/v1/object/dokumenty**", uloz)
    pg.goto(URL); pg.wait_for_selector("#l-email"); pg.fill("#l-email",email); pg.fill("#l-heslo","Test12345"); pg.click("#f-login button[type=submit]")
    pg.wait_for_selector("#obsah", timeout=20000); pg.wait_for_timeout(1200); return pg
def otvor_rubriku(pg):
    pg.goto(URL+"#dokumenty"); pg.wait_for_selector("[data-dok-rub]", timeout=15000)
    pg.locator("[data-dok-rub]").filter(has_text="Manuál").first.click(); pg.wait_for_selector('[data-dok-citaj="%s"]' % DOK, timeout=10000); pg.wait_for_timeout(600)
def citaj(pg, aktivne_s, mobil=False):
    pg.click('[data-dok-citaj="%s"]' % DOK); pg.wait_for_selector(".dok-strana.hotova canvas", timeout=20000)
    for i in range(aktivne_s):
        if mobil: pg.mouse.wheel(0, 30)
        else: pg.mouse.move(200 + i * 7, 300 + (i % 3) * 20)
        pg.wait_for_timeout(1000)
def riadok(mid): return sql("select coalesce(sum(sekundy),0) || '|' || coalesce(max(max_strana),0) || '|' || coalesce(bool_or(mobil),false) || '|' || count(*) from dokumenty_citanie where makler_id = '%s'" % mid)

with sync_playwright() as p:
    b=p.chromium.launch()
    # Jana na počítači: 8 s aktívne, na koniec, potom nečinnosť (čas sa po 4 s zastaví), zatvorí
    pg=prihlas(b,{"width":1300,"height":900},"jana@test.sk"); otvor_rubriku(pg)
    check("maklér nevidí prehľad čítania", pg.locator("[data-dok-citali]").count()==0)
    citaj(pg, 8)
    check("pätička hovorí, že admin vidí čas", "administrátor vidí, kedy a ako dlho" in pg.locator(".dok-pata").inner_text())
    pg.evaluate("window.scrollTo(0, document.documentElement.scrollHeight)"); pg.wait_for_timeout(1200)
    pg.wait_for_timeout(9000)   # bez pohybu
    pg.click('[data-dok="spat-rub"]'); pg.wait_for_timeout(1500)
    s,strana,mob,n=riadok(JANA).split("|")
    check("Jana: čas %s s (aktívne ~8 s + do 4 s nečinnosti, nie 20 s)" % s, 8<=int(s)<=15)
    check("Jana: došla po 3. stranu (%s)" % strana, strana=="3")
    check("Jana: počítač, 1 otvorenie (%s, %s)" % (mob, n), mob=="false" and n=="1")
    pg.close()
    # admin: Pozreli 1 z 2, rozbalí – Jana, Ešte neotvorili Peter
    pa=prihlas(b,{"width":1300,"height":900},"admin@test.sk"); otvor_rubriku(pa)
    pa.wait_for_selector('[data-dok-citali="%s"]' % DOK, timeout=10000); pa.wait_for_timeout(800)
    t=pa.locator('[data-dok-citali="%s"]' % DOK).inner_text()
    check("admin: %s" % t.strip(), "Pozreli 1 z 2" in t and "spolu" in t)
    pa.click('[data-dok-citali="%s"]' % DOK); pa.wait_for_selector(".dok-cit-zoz", timeout=10000); pa.wait_for_timeout(600)
    z=pa.locator(".dok-cit-zoz").inner_text()
    check("prehľad: Jana s časom a 3. stranou", "Jana Nováková" in z and "po 3. stranu z 3" in z and re.search(r"\d+ s", z) is not None)
    check("prehľad: Ešte neotvorili: Peter", "Ešte neotvorili" in z and "Peter Kováč" in z)
    pa.locator(".dok-pol").first.screenshot(path=SH+"dokumenty_citanie_admin.png")
    # Peter v mobile: 3 s aktívne
    pm=prihlas(b,{"width":390,"height":844},"peter@test.sk",mobil=True); otvor_rubriku(pm); citaj(pm, 4, mobil=True)
    pm.click('[data-dok="spat-rub"]'); pm.wait_for_timeout(1500)
    s,strana,mob,n=riadok(PETER).split("|")
    check("Peter: mobil, čas %s s" % s, mob=="true" and 2<=int(s)<=9)
    pm.close()
    # admin obnoví: 2 z 2, Peter v mobile, nikto nechýba; mobilné zobrazenie bez posúvania do strany
    otvor_rubriku(pa); pa.wait_for_selector('[data-dok-citali="%s"]' % DOK, timeout=10000)
    pa.click('[data-dok-citali="%s"]' % DOK); pa.wait_for_timeout(1500)
    t=pa.locator('[data-dok-citali="%s"]' % DOK).inner_text(); z=pa.locator(".dok-cit-zoz").inner_text()
    check("admin po Petrovi: %s" % t.strip(), "Pozreli 2 z 2" in t)
    check("prehľad: Peter v mobile, nikto nechýba", "Peter Kováč" in z and "v mobile" in z and "Ešte neotvorili" not in z)
    pa.set_viewport_size({"width":390,"height":844}); pa.wait_for_timeout(800)
    check("mobil: prehľad bez posúvania do strany", pa.evaluate("document.documentElement.scrollWidth")<=390)
    pa.locator(".dok-pol").first.screenshot(path=SH+"dokumenty_citanie_admin_mobil.png")
    pa.close(); b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
