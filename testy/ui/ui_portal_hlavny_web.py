# Portál Týpkove nehnuteľnosti: tlačidlo na hlavný web Realitného týpka v páse nad hlavičkou,
# v mobilnom menu aj v pätičke; na žiadnej šírke sa neprekrýva a hlavička po skrolovaní ostáva hore.
import os
from playwright.sync_api import sync_playwright
URL=os.environ.get("TYPEK_URL", "http://localhost:8000/index.html"); SH=os.environ.get("TYPEK_SNIMKY", "/tmp/typek-snimky/"); ok=[]; errs=[]
BASE=URL.replace("index.html", ""); PORTAL=BASE + "web/nehnutelnosti/index.html"; HLAVNY=BASE + "web/"
def check(n,c): ok.append(("OK   " if c else "ZLE  ")+n)
def otvor(b, mobil=False):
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
    pg.goto(PORTAL); pg.wait_for_timeout(2000)
    return pg
STAV="""()=>{var b=document.querySelector('.tn-pas-btn'), r=b.getBoundingClientRect(), t=document.querySelector('.tn-pas-t').getBoundingClientRect(),
  e=document.elementFromPoint(r.left+r.width/2, r.top+r.height/2);
  return {vid: r.width>0 && r.right<=innerWidth, klik: !!(e && e.closest('.tn-pas-btn')), prekryv: t.right > r.left + 1, text: b.innerText.replace(/\\s+/g,' ').trim()}}"""
with sync_playwright() as p:
    b=p.chromium.launch()
    pg=otvor(b)
    check("pás: tlačidlo vedie na hlavný web", pg.get_attribute(".tn-pas-btn", "href") == "../")
    for w in (360, 390, 430, 768, 1000, 1181, 1240, 1366, 1920):
        pg.set_viewport_size({"width":w,"height":800}); pg.evaluate("scrollTo(0,0)"); pg.wait_for_timeout(250)
        s=pg.evaluate(STAV)
        check(f"{w} px: tlačidlo „{s['text']}“ je celé vidieť, dá sa kliknúť a nič ho neprekrýva", s["vid"] and s["klik"] and not s["prekryv"])
    pg.set_viewport_size({"width":1300,"height":900}); pg.evaluate("scrollTo(0,0)"); pg.wait_for_timeout(250)
    check("počítač: plný text Hlavný web Realitného týpka", "Hlavný web Realitného týpka" in pg.inner_text(".tn-pas-btn"))
    pg.screenshot(path=SH+"portal_hlavny_web.png", clip={"x":0,"y":0,"width":1300,"height":150})
    pg.evaluate("scrollTo(0,700)"); pg.wait_for_timeout(300)
    check("po skrolovaní ostáva hlavička hore (pás odíde)", round(pg.evaluate("document.querySelector('.tn-hlava').getBoundingClientRect().top")) == 0)
    check("pätička: odkaz Hlavný web Realitného týpka", pg.locator(".tn-pata nav a[href='../']").count() == 1)
    pg.evaluate("scrollTo(0,0)"); pg.click(".tn-pas-btn"); pg.wait_for_load_state(); pg.wait_for_timeout(500)
    check("klik otvorí hlavný web Realitného týpka", pg.url.rstrip("/") + "/" == HLAVNY or pg.url == HLAVNY + "index.html")
    m=otvor(b, mobil=True)
    check("mobil: v páse je krátke Hlavný web", m.inner_text(".tn-pas-btn").replace("\n"," ").strip().startswith("Hlavný web"))
    m.click(".tn-menu summary"); m.wait_for_timeout(400)
    check("mobil: v menu je Hlavný web Realitného týpka", m.locator(".tn-menu-p a[href='../']").is_visible())
    m.screenshot(path=SH+"portal_hlavny_web_mobil.png")
    b.close()
print("\n".join(ok)); print(errs or "bez chýb JS")
