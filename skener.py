#!/usr/bin/env python3
"""
Realitný skener Alpha Reality
Sleduje Bazoš, Nehnuteľnosti.sk, Reality.sk a TopReality.sk v okresoch kancelárií a zákazníkov (z databázy,
vždy aspoň okresy z config.json), rozlišuje súkromných predajcov od RK, hľadá podhodnotené ponuky
a posiela upozornenia do mobilu (maklérom kancelárií s daným okresom) a e-mail (len okresy z config.json).

Spustenie:  python skener.py            (bežná kontrola – prvé strany výsledkov)
            python skener.py --rychly  (rýchla kontrola – len 1. strana, každých 10 min)
            python skener.py --plny     (prejde všetky strany)
            python skener.py --bez-emailu
"""
import json
import math
import os
import random
import re
import smtplib
import statistics
import sys
import time
import unicodedata
from datetime import datetime, timedelta, timezone
from email.mime.multipart import MIMEMultipart
from email.mime.text import MIMEText
from html import escape, unescape
from pathlib import Path
from urllib.parse import quote_plus, urlparse
from zoneinfo import ZoneInfo

import requests
from bs4 import BeautifulSoup

from obce import CASTI, OBCE, OKRESY_SR, PSC_MESTA

ROOT = Path(__file__).resolve().parent
CONFIG = json.loads((ROOT / "config.json").read_text(encoding="utf-8"))
DATA_FILE = ROOT / "docs" / "data.json"
OUT_DIR = ROOT / "vystup"

UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/130.0 Safari/537.36")
SESSION = requests.Session()
SESSION.headers.update({"User-Agent": UA, "Accept-Language": "sk-SK,sk;q=0.9"})

NOW = datetime.now(timezone.utc)
NOW_ISO = NOW.isoformat(timespec="seconds")
TYPY = set(CONFIG["typy"])
OKRESY_EMAIL = list(CONFIG["okresy"])   # e-mail so súhrnom chodí len za tieto okresy (Alpha Reality)
OKRESY = list(CONFIG["okresy"])         # sledované okresy – na začiatku behu sa doplnia z databázy (kancelárie a zákazníci)
PAUZA = float(CONFIG.get("pauza_medzi_poziadavkami_s", 1.0))
# Bazoš obmedzí prístup (429), keď dostane veľa požiadaviek za sebou (3. 11. 2026 pri prvom načítaní dvoch okresov)
PAUZA_HOSTA = {"reality.bazos.sk": max(PAUZA, 1.8)}

LOG = []


def log(*a):
    msg = " ".join(str(x) for x in a)
    LOG.append(msg)
    print(msg, flush=True)


# ---------------------------------------------------------------- pomocné

def bez_diakritiky(s):
    s = unicodedata.normalize("NFKD", s or "")
    return "".join(c for c in s if not unicodedata.combining(c)).lower()


def _vzor(nazov):
    return re.compile(r"\b" + re.escape(bez_diakritiky(nazov)).replace(r"\-", r"[\s-]*") + r"\b")


def _kmen(nazov):
    slova = re.split(r"[\s-]+", bez_diakritiky(nazov))
    casti = []
    for w in slova:
        k = w[:-1] if len(w) >= 5 else w
        casti.append(re.escape(k) + r"\w{0,4}")
    return re.compile(r"\b" + r"[\s-]+".join(casti) + r"\b")


_VZORY = {}


def vzory_okresu(okres):
    """(názov, presný vzor, vzor pre skloňované tvary – „v Odoríne“, „v Spišských Vlachoch“) pre obce a miestne názvy
    okresu, porovnanie bez diakritiky, najdlhšie názvy najskôr. Obec sa hľadá len v okrese inzerátu – rovnaké názvy obcí
    sú v rôznych okresoch."""
    if okres not in _VZORY:
        nazvy = list(OBCE.get(okres, [])) + list(CASTI.get(okres, {}))
        _VZORY[okres] = sorted(((n, _vzor(n), _kmen(n)) for n in nazvy), key=lambda x: -len(x[0]))
    return _VZORY[okres]


def _oficialna(nazov, okres):
    return CASTI.get(okres, {}).get(nazov, nazov)


def normalizuj_obec(nazov, okres):
    """Vráti oficiálny názov obce, ak patrí do okresu."""
    if not nazov or okres not in OBCE:
        return None
    b = bez_diakritiky(nazov).strip()
    mesto = bez_diakritiky(OKRESY_SR[okres]["mesto"])
    if okres != "Košice-okolie" and mesto in ("bratislava", "kosice"):
        b = re.sub(r"^" + mesto + r"\s*-\s*", "", b)   # „Bratislava-Ružinov“ → mestská časť Ružinov
    for n, _, _ in vzory_okresu(okres):
        if bez_diakritiky(n) == b:
            return _oficialna(n, okres)
    return None


# sídliská a štvrte Spišskej Novej Vsi – v inzerátoch často namiesto názvu mesta
SIDLISKA_SNV = re.compile(r"\b(sidl\w*\.?\s*)(mier\w*|zapad\w*|tarc\w*|vychod\w*|fabrik\w*|telep\w*|kozi vrch\w*)|"
                          r"\bza hornadom\b|\bzelene udolie\b|\bzelenom udoli\b|\bnovoveska huta\b|\bfercekov\w*|\bsidlisko mier\b")
# skratky a tvary okresných miest, ktoré vzor obce nezachytí
MESTO_INAK = {"Spišská Nová Ves": [re.compile(r"\bsnv\b"), re.compile(r"\bspisskej novej vsi\b")],
              "Levoča": [re.compile(r"\blevoci\b|\blevoce\b")]}


def najdi_obec_v_texte(text, okres):
    if okres not in OBCE:
        return None
    b = bez_diakritiky(text)
    vzory = vzory_okresu(okres)
    mesto = OKRESY_SR[okres]["mesto"]
    # "Obec: X" má prednosť
    m = re.search(r"obec:\s*([^\n,]+)", b)
    if m:
        for n, pat, _ in vzory:
            if pat.search(m.group(1)):
                return _oficialna(n, okres)
    for i in (1, 2):
        for n, pat, kmen in vzory:
            # okresné mesto sa často spomína len ako okres/orientačný bod – zvoľ ho až keď nič iné
            if n == mesto:
                continue
            if (pat if i == 1 else kmen).search(b):
                return _oficialna(n, okres)
    if okres == "Spišská Nová Ves" and SIDLISKA_SNV.search(b):
        return "Spišská Nová Ves"
    if mesto not in OBCE[okres]:
        return None   # Košice-okolie – mesto nie je v okrese
    # mesto berieme len vtedy, keď nie je spomenuté ako okres alebo orientačný bod („10 km od SNV“)
    for pat in [_vzor(mesto)] + MESTO_INAK.get(okres, []):
        for m in pat.finditer(b):
            pred = b[max(0, m.start() - 28):m.start()]
            if not re.search(r"okres\w*|\bod\b|\bpri\b|blizk|nedalek|smer|\bkm\b|minut", pred):
                return mesto
    return None


_CACHE = os.environ.get("SKENER_CACHE")  # len pre vývoj: ukladá stiahnuté stránky


def get(url, **kw):
    if _CACHE:
        import hashlib
        f = Path(_CACHE) / (hashlib.md5(url.encode()).hexdigest() + ".html")
        if f.exists():
            return f.read_text(encoding="utf-8")
        h = _get(url, **kw)
        if h:
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_text(h, encoding="utf-8")
        return h
    return _get(url, **kw)


# portály, ktoré nás dočasne obmedzili (403/429) – do uvedeného času ich skener vynechá, aby nedostal ban
PAUZA_PORTALU = {}
PAUZA_PO_OBMEDZENI = timedelta(hours=2)
PAUZA_PO_VYPADKU = timedelta(minutes=30)   # portál neprijíma spojenie (výpadok alebo blokuje servery)
_VYPADKY = {}


def _get(url, **kw):
    host = urlparse(url).netloc
    if host in PAUZA_PORTALU and datetime.now(timezone.utc) < PAUZA_PORTALU[host]:
        return None
    obmedzene = 0
    for pokus in range(3):
        try:
            r = SESSION.get(url, timeout=(10, 30), **kw)
            _VYPADKY.pop(host, None)
            p = PAUZA_HOSTA.get(host, PAUZA)
            time.sleep(p + random.uniform(0, p))  # nepravidelná pauza ako u človeka
            if r.status_code == 200:
                return r.text
            log(f"  ! {r.status_code} {url}")
            if r.status_code in (403, 429, 503):
                obmedzene += 1
                if obmedzene >= 2:
                    PAUZA_PORTALU[host] = datetime.now(timezone.utc) + PAUZA_PO_OBMEDZENI
                    log(f"  ! {host} obmedzil prístup – skener ho {int(PAUZA_PO_OBMEDZENI.total_seconds() // 3600)} h vynechá")
                    return None
                time.sleep(15 * (pokus + 1))
        except requests.RequestException as e:
            log(f"  ! chyba spojenia {url}: {str(e)[:160]}")
            if isinstance(e, (requests.ConnectionError, requests.ConnectTimeout)):
                _VYPADKY[host] = _VYPADKY.get(host, 0) + 1
                if _VYPADKY[host] >= 2:
                    PAUZA_PORTALU[host] = datetime.now(timezone.utc) + PAUZA_PO_VYPADKU
                    log(f"  ! {host} neprijíma spojenie – skener ho {int(PAUZA_PO_VYPADKU.total_seconds() // 60)} min vynechá")
                    return None
            time.sleep(5 * (pokus + 1))
    return None


def cislo(s):
    if s is None:
        return None
    s = unescape(str(s)).replace("\xa0", " ")
    m = re.search(r"\d[\d \.]*(?:,\d+)?", s)
    if not m:
        return None
    t = m.group(0).replace(" ", "")
    if "," in t:
        t = t.replace(".", "").replace(",", ".")
    elif re.fullmatch(r"\d{1,3}(\.\d{3})+", t):
        t = t.replace(".", "")
    try:
        return float(t)
    except ValueError:
        return None


def cena_z_textu(s):
    if not s:
        return None
    b = bez_diakritiky(s)
    if any(x in b for x in ("dohodou", "v texte", "info v rk", "na vyziadanie", "ponuknite")):
        return None
    s = re.sub(r"(?<=\d),(?=\d{3}\b)", "", s)  # 137,950 € = 137 950 €
    v = cislo(s)
    if v is None or v < 500:
        return None
    return int(round(v))


# ---------------------------------------------------------------- typ, izby, plocha

def typ_z_textu(text):
    b = bez_diakritiky(text)
    if re.search(r"\bgaraz|\bgarazov|garazove statie|parkovacie miesto", b):
        return "garaz"
    if re.search(r"\bchat[aky]?\b|chalup|\bzrub|drevenic|rekreacn\w* (dom|objekt|chat)|zahradn\w* chat", b):
        return "chata"
    if re.search(r"\bbyt\b|\bbyty\b|garson|izbov\w* byt|\d\s*-?\s*izb|apartman|mezonet|\bloft\b", b):
        return "byt"
    if re.search(r"\bpozem|zahrad|orna poda|\blúk|\bluka|\blesn\w* pozem|stavebn\w* pozem|\bparcel", b):
        return "pozemok"
    if re.search(r"rodinn\w* dom|\bdom\b|\bdomu\b|\bvila\b|bungalov|dvojdom|radov\w* dom|novostavb\w* rd|\brd\b", b):
        return "dom"
    return None


def izby_z_textu(text):
    b = bez_diakritiky(text)
    if "garson" in b:
        return 1
    m = re.search(r"\b([1-6])\s*[-–]?\s*(?:izb|i\b|izbovy|izbak)", b)
    if m:
        return int(m.group(1))
    m = re.search(r"\b([1-6])\s*\+\s*(?:1|kk)\b", b)
    if m:
        return int(m.group(1))
    return None


IZBY_NEHN = {
    "STUDIO_APARTMENT": 1, "ONE_ROOM_APARTMENT": 1, "TWO_ROOM_APARTMENT": 2,
    "THREE_ROOM_APARTMENT": 3, "FOUR_ROOM_APARTMENT": 4, "FIVE_PLUS_ROOM_APARTMENT": 5,
}

ROZSAH = {"byt": (12, 300), "dom": (35, 400), "pozemok": (40, 2_000_000),
          "chata": (10, 250), "garaz": (8, 150)}

DOPYT = re.compile(r"^\W*(hladam|hladame|kupim|kupime|mam zaujem|mame zaujem|dopyt|dostali sme dopyt|vymenim)\b|\bkupa\b|\bna kupu\b|"
                   r"dostali sme dopyt|hladame pre (nasho |nasich )?klient")


MIMO = re.compile(r"\b(v |pri )?(poprad\w*|kezmar\w*|kosic\w*|presov\w*|gelnic\w*|roznav\w*|svit\w*|"
                  r"spisska bela|spisskej belej|stara lubovn\w*|\w*lubovn\w*|sabinov\w*|spisska stara ves|bardejov\w*|margecan\w*|prakov\w*|svedlar\w*|dobsin\w*|"
                  r"hranovnic\w*|vernar\w*|spissk\w* stiavnik\w*|kluknav\w*|richnav\w*|jaklov\w*|helcmanov\w*|smolnik\w*|mnisek\w*)\b")


# ostatné okresy: „byt v Poprade“ v názve, hoci Bazoš inzerát zaradil inam (predajca zadal svoje PSČ)
_MESTA_INDE = [(m, re.compile(r"\b(?:v|vo)\s+" + _kmen(m).pattern[2:])) for m in sorted({d["mesto"] for d in OKRESY_SR.values()}) if m != "Martin"]


def mimo_okresu(nazov, okres):
    b = bez_diakritiky(nazov)
    if okres in ("Spišská Nová Ves", "Levoča"):
        return bool(MIMO.search(b))
    vlastne = set(OBCE.get(okres, []))
    return any(m not in vlastne and vz.search(b) for m, vz in _MESTA_INDE)


PRENAJOM = re.compile(r"\bprenaj\w*|\bnajom\b|\bpodnajom")


def je_dopyt(nazov):
    """Inzeráty typu „Hľadám byt“ / „Kúpim pozemok“ nie sú ponuky na predaj. Rovnako prenájom zaradený medzi predaj."""
    b = bez_diakritiky(nazov or "")
    if PRENAJOM.search(b) and not re.search(r"\bpred\w*|investic|vynos|vhodn|najomn|najomc|na dalsi", b):
        return True
    return bool(DOPYT.search(b))


PODA = re.compile(r"orn\w* pod|polnohosp|\bluk|pasien|\btrval\w* trav|\bles\b|lesn|ovocn\w* sad|\bsad\b|"
                  r"\bpoda\b|\bpody\b|\bpodu\b|\bttp\b|investicn\w* pozemok|agro")


def podtyp_pozemku(text, plocha=None, sub=None):
    if sub:
        if sub in ("ARABLE_LAND", "MEADOW_AND_PASTURE", "FOREST_LAND", "ORCHARD", "OTHER_AGRICULTURAL_LAND"):
            return "poda"
        if sub in ("GARDEN", "RECREATIONAL_LAND"):
            return "zahrada"
        return "stavebny"
    b = bez_diakritiky(text or "")
    if PODA.search(b) or (plocha and plocha > 10000 and "stavebn" not in b):
        return "poda"
    if re.search(r"zahrad|rekreacn|chatov", b) and not re.search(r"stavebn|rodinn\w* dom|\brd\b|vystavb", b):
        return "zahrada"
    return "stavebny"


PODTYP_NAZOV = {"stavebny": "stavebné pozemky", "poda": "poľnohosp. pôda", "zahrada": "záhrady"}

_M2 = r"(\d{1,3}(?:[ \.]\d{3})+|\d+(?:[,\.]\d+)?)\s*(m2|m²|m\^2|m 2|metrov|ha\b|hektár|arov|ar\b)"


def plocha_z_textu(text, typ):
    if not text or not typ:
        return None
    b = bez_diakritiky(text)
    lo, hi = ROZSAH[typ]
    kandidati = []
    for m in re.finditer(_M2, b):
        v = cislo(m.group(1))
        if v is None:
            continue
        jedn = m.group(2)
        if jedn.startswith("ha") or jedn.startswith("hekt"):
            v *= 10000
        elif jedn.startswith("ar"):
            v *= 100
        okolie = b[max(0, m.start() - 45):m.start()]
        za = b[m.end():m.end() + 25]
        if typ in ("dom", "chata") and re.search(r"^\W{0,3}(\w+\W+){0,2}(pozem|zahrad|parcel|dvor)", za):
            okolie += " pozem"
        kandidati.append((v, okolie))
    kandidati = [(v, o) for v, o in kandidati if lo <= v <= hi]
    if not kandidati:
        return None
    if typ in ("dom", "chata"):
        for v, o in kandidati:
            if re.search(r"uzitk|obytn|podlahov|zastavan\w* plocha domu|rozloh\w* domu", o):
                return v
        for v, o in kandidati:
            if not re.search(r"pozem|zahrad|parcel|dvor", o):
                return v
        return None
    if typ == "pozemok":
        for v, o in kandidati:
            if re.search(r"pozem|vymer|rozloh|parcel|plocha", o):
                return v
        return max(v for v, _ in kandidati)
    return kandidati[0][0]


# ---------------------------------------------------------------- súkromný vs RK

SUKROMNY_SIGNALY = re.compile(
    r"bez rk|bez realit|nie rk|nie som rk|nevolat\w*.{0,20}(rk|realit)|realitky nevol|"
    r"rk nevol|realitn\w* kancelarie nevol|sukromn\w* (osob|predaj|inzer)|priamo od majitel|"
    r"od majitela|predam svoj|predavam svoj|predam nas|predavame nas|majitel predava|bez provizi"
)
RK_SIGNALY = re.compile(
    r"realitn\w* kancel|\brk\b|makler|maklerk|provizi|real estate|\breality\b|s\.r\.o|"
    r"exkluzivne (ponuk|na predaj|v ponuke)|"
    r"v zastupeni|sprostredkovan|nasa spolocnost|nasa kancelar|pre nasich klientov|hladame pre klienta|"
    r"\bdopyt\b|kupime|mame v ponuke|nasa ponuka|vasa realitn|"
    r"\b3d prehliadk|virtualn\w* prehliadk|obhliadk\w* (je )?mozn\w* (po )?dohod\w* s maklerom"
)
# slabé znaky: „ponúkame na predaj“ píšu aj manželia či rodina („predáme“), samy o sebe RK nedokazujú
RK_SLABE = re.compile(r"ponukame|pnukame|mame pre vas")
MENO_RK = re.compile(r"realit|reality|real\b|s\.\s?r\.\s?o|a\.s\.|estate|invest|home|\brk\b|maklér|makler|group|property|consulting|servis|partner|\.sk\b")


def klasifikuj_text(text):
    b = bez_diakritiky(text)
    if SUKROMNY_SIGNALY.search(b):
        return "sukromny", "v texte uvádza, že nie je RK"
    m = RK_SIGNALY.search(b)
    if m:
        return "rk", f"v texte: „{m.group(0)}“"
    m = RK_SLABE.search(b)
    if m:
        return "slabe", f"v texte „{m.group(0)}“ – možno RK"
    return None, None


# ---------------------------------------------------------------- BAZOŠ

BAZOS_KAT = {"byt": "byt", "dom": "dom", "pozemok": "pozemok", "chata": "chata", "garaz": "garaz"}
# okresy, ktoré stráži radar Bazoša v databáze (radar_tik: PSČ 05201, okruh 25 km) – pri rýchlej kontrole sa na Bazoši
# prechádzajú len kategórie, kde radar videl nový inzerát; ostatné okresy sa prechádzajú vždy
RADAR_OKRESY = {"Spišská Nová Ves", "Levoča"}
# názov okresu v zozname Bazoša → okresy (Bratislava a Košice sú na Bazoši jeden okres)
BAZOS_NA_OKRES = {}
for _o, _d in OKRESY_SR.items():
    BAZOS_NA_OKRES.setdefault(_d["bazos"], []).append(_o)


def bazos_hladania():
    """vyhľadávania na Bazoši (PSČ, okruh v km) → sledované okresy, ktoré pokrývajú"""
    h = {}
    for o in OKRESY:
        d = OKRESY_SR.get(o)
        if d:
            h.setdefault((d["psc"], d["okruh"]), set()).add(o)
    return h


def bazos_okres(r):
    """okres inzerátu podľa Bazoša; Bratislava a Košice podľa mestskej časti v texte, inak podľa PSČ"""
    moznosti = BAZOS_NA_OKRES.get(r.get("okres_bazos")) or []
    if len(moznosti) <= 1:
        return moznosti[0] if moznosti else None
    b = bez_diakritiky(r["nazov"] + "\n" + (r.get("popis") or ""))
    for o in moznosti:
        mesto = OKRESY_SR[o]["mesto"]
        if any(n != mesto and pat.search(b) for n, pat, _ in vzory_okresu(o)):
            return o
    psc = re.sub(r"\D", "", r.get("psc") or "")
    if psc in PSC_MESTA:
        return PSC_MESTA[psc]
    tri = {v for k, v in PSC_MESTA.items() if k[:3] == psc[:3]}
    return tri.pop() if len(tri) == 1 else moznosti[0]


def bazos_strana(kat, psc, okruh, offset):
    """Jedna strana výsledkov Bazoša. psc=None = celé Slovensko (najnovšie inzeráty v kategórii)."""
    cesta = f"/predam/{kat}/" + (f"{offset}/" if offset else "")
    if psc:
        url = (f"https://reality.bazos.sk{cesta}?hledat=&rubriky=reality&hlokalita={psc}"
               f"&humkreis={okruh}&cenaod=&cenado=&order=")
    else:
        url = f"https://reality.bazos.sk{cesta}"
    h = get(url)
    if not h:
        return [], 0
    s = BeautifulSoup(h, "html.parser")
    celkom = 0
    m = re.search(r"Zobrazen\w+ \d+-\d+ inzerátov z ([\d ]+)", h)
    if m:
        celkom = int(m.group(1).replace(" ", ""))
    vysledky = []
    for blok in s.select("div.inzeraty"):
        a = blok.select_one("h2.nadpis a")
        if not a:
            continue
        mid = re.search(r"/inzerat/(\d+)/", a["href"])
        if not mid or any(v["pid"] == mid.group(1) for v in vysledky):
            continue
        lok = blok.select_one(".inzeratylok")
        lok_txt = lok.get_text("\n", strip=True).split("\n") if lok else []
        okres_bazos = lok_txt[0] if lok_txt else ""
        psc_inz = lok_txt[1] if len(lok_txt) > 1 else ""
        popis = blok.select_one(".popis")
        cena = blok.select_one(".inzeratycena")
        img = blok.select_one("img.obrazek")
        datum = re.search(r"\[(\d{1,2})\.(\d{1,2})\. (\d{4})\]", str(blok))
        uzivatel = re.search(r"odeslatakci\('rating','(\d+)','\d+','([^']*)'", str(blok))
        top = bool(blok.select_one(".ztop"))
        vysledky.append({
            "pid": mid.group(1),
            "url": "https://reality.bazos.sk" + a["href"],
            "nazov": a.get_text(strip=True),
            "popis": popis.get_text("\n", strip=True) if popis else "",
            "cena_txt": cena.get_text(strip=True) if cena else "",
            "okres_bazos": okres_bazos,
            "psc": psc_inz,
            "foto": img["src"] if img else None,
            "datum": f"{datum.group(3)}-{int(datum.group(2)):02d}-{int(datum.group(1)):02d}" if datum else None,
            "uzivatel_id": uzivatel.group(1) if uzivatel else None,
            "uzivatel": requests.utils.unquote(uzivatel.group(2)).replace("+", " ") if uzivatel else None,
            "top": top,
        })
    return vysledky, celkom


def bazos_detail(url):
    h = get(url)
    if not h:
        return None
    s = BeautifulSoup(h, "html.parser")
    p = s.select_one("div.popisdetail")
    return p.get_text("\n", strip=True) if p else None


BAZOS_MAX_STRAN_KRATKA = 10  # poistka pri bežnej/rýchlej kontrole
BAZOS_STRAN_PRVE = 8         # nový okres mimo nočnej kontroly: najnovších 8 strán v kategórii, zvyšok dočíta nočná plná kontrola
BAZOS_DETAILOV_PRVE = 120    # nový okres: celé popisy najviac 120 inzerátov za beh (ostatné majú popis zo zoznamu)


# ---- Bazoš pre celé Slovensko naraz (config "bazos_celoslovensky": true) ----
# Namiesto hľadania okres po okrese (PSČ + okruh) prečíta najnovšie inzeráty celého Slovenska v každej kategórii
# a sledované okresy si vyberie sám. Počet dopytov tak nerastie s počtom okresov (dôležité, keď skener beží
# z jednej IP adresy na vlastnom serveri). Platí len pre bežnú a rýchlu kontrolu – nočná plná kontrola a prvé
# načítanie nového okresu idú po okresoch ako doteraz.
# Na Bazoši sú najprv topované inzeráty (celé SR ~1 000), za nimi netopované od najnovších. Skener si pamätá
# hranicu, kde netopované začínajú, a najvyššie číslo netopovaného inzerátu, ktoré už videl (meta "bazos_sk").
BAZOS_SK_MAX_STRAN = 10       # netopovaných strán za jednu kontrolu (40 inzerátov na stranu ≈ pol dňa celého SR v kategórii)
BAZOS_SK_PAMAT_H = 3          # keď posledná celoslovenská kontrola kategórie bola dávnejšie, ide sa po okresoch


def bazos_krok(riadky):
    """Posun na ďalšiu stranu: Bazoš od jesene 2026 ukazuje 40 inzerátov na stranu (predtým 20); posun musí byť
    násobok 20 (iný vráti 404) a nikdy väčší ako strana – inak by sa inzeráty preskočili."""
    return 40 if len(riadky) > 20 else 20


def _bazos_top_strana(riadky):
    return bool(riadky) and sum(1 for r in riadky if r.get("top")) >= 0.9 * len(riadky)


def bazos_sk_hranica(kat, odhad=None):
    """Offset (násobok 20), kde na celoslovenskom zozname kategórie končia topované inzeráty."""
    cache = {}

    def top(o):
        if o not in cache:
            cache[o] = bazos_strana(kat, None, None, o)[0]
        return _bazos_top_strana(cache[o])

    if odhad is not None:
        o = max(0, int(odhad) // 20 * 20)
        if top(o):                       # hranica sa posunula dopredu
            for _ in range(15):
                o += 40
                if not top(o):
                    break
            return o, cache
        for _ in range(15):              # hranica sa posunula dozadu (ubudli topované)
            if o == 0 or top(max(0, o - 40)):
                return o, cache
            o = max(0, o - 40)
        return o, cache
    # prvýkrát: rýchlo dopredu, potom pol na pol
    lo, hi = 0, 320
    if not top(0):
        return 0, cache
    while top(hi) and hi < 20000:
        lo, hi = hi, hi * 2
    while hi - lo > 40:
        mid = (lo + hi) // 2 // 20 * 20
        if top(mid):
            lo = mid
        else:
            hi = mid
    return hi, cache


def skenuj_bazos_sk(stav_sk, typy, zname=frozenset()):
    """Najnovšie inzeráty celého Slovenska v kategóriách typy. stav_sk: meta["bazos_sk"] (hranica, max. číslo, čas).
    Vráti (inzeráty, kategórie, ktoré sa nedali prečítať celoslovensky – tie treba prejsť po okresoch)."""
    vysledky, po_okresoch = {}, []
    for typ in typy:
        kat = BAZOS_KAT.get(typ)
        if not kat:
            continue
        st = stav_sk.get(kat) or {}
        cas = st.get("cas")
        cerstvy = cas and NOW - datetime.fromisoformat(cas) < timedelta(hours=BAZOS_SK_PAMAT_H)
        try:
            hranica, cache = bazos_sk_hranica(kat, st.get("h"))
        except Exception as e:  # noqa
            log(f"! Bazoš SR {kat}: {e}")
            po_okresoch.append(typ)
            continue
        max_pred = int(st.get("m") or 0)
        # 1. strana – čerstvo topované inzeráty (aj súkromníci, ktorí si inzerát hneď topujú)
        prva = cache.get(0) if 0 in cache else bazos_strana(kat, None, None, 0)[0]
        for r in prva:
            r["typ"] = typ
            vysledky.setdefault(r["pid"], r)
        # netopované od hranice (o stranu skôr – hraničná strana býva zmiešaná)
        offset, strana, max_teraz, celkom_videne = max(0, hranica - 40), 0, max_pred, 0
        while strana < BAZOS_SK_MAX_STRAN:
            riadky = cache.get(offset) if offset in cache else bazos_strana(kat, None, None, offset)[0]
            strana += 1
            if not riadky:
                break
            netop = [r for r in riadky if not r.get("top")]
            for r in riadky:
                r["typ"] = typ
                vysledky.setdefault(r["pid"], r)
            for r in netop:
                max_teraz = max(max_teraz, int(r["pid"]))
            celkom_videne += len(netop)
            # celá strana netopovaných už známa (číslo nie vyššie ako minule, alebo inzerát už máme) → ďalej sú len staršie
            if cerstvy and len(netop) >= 5 and all(int(r["pid"]) <= max_pred or r["pid"] in zname for r in netop) and offset >= hranica:
                break
            offset += bazos_krok(riadky)
        else:
            if cerstvy:
                log(f"  ! Bazoš SR {kat}: {BAZOS_SK_MAX_STRAN} strán nestačilo – kategóriu prejdem aj po okresoch")
                po_okresoch.append(typ)
        if not cerstvy:
            # bez čerstvej pamäti nevieme, či sme nič nevynechali – tentoraz ešte po okresoch, odteraz celoslovensky
            po_okresoch.append(typ)
        stav_sk[kat] = {"h": hranica, "m": max_teraz, "cas": NOW_ISO}
        log(f"  Bazoš SR {kat}: hranica {hranica}, strán {strana}, netopovaných {celkom_videne}")
    for r in vysledky.values():
        r["okres"] = bazos_okres(r) or r["okres_bazos"]
    return list(vysledky.values()), po_okresoch


def skenuj_bazos(plny, max_stran, zname=frozenset(), typy_radar=None, plne=frozenset(), stav_sk=None):
    """Pri plnej kontrole prejde všetky strany. Pri kratšej kontrole listuje, kým nenarazí na netopovaný
    inzerát, ktorý už pozná – Bazoš dáva topované inzeráty na prvé strany, nové súkromné bývajú až za nimi.
    typy_radar: pri rýchlej kontrole len tieto kategórie v okresoch radaru (None = všetky);
    plne: okresy, ktoré sa načítavajú prvýkrát – prejdú sa celé."""
    vysledky = {}
    # celé Slovensko naraz (bežná a rýchla kontrola); kategórie, ktoré sa tak nedali prečítať, idú po okresoch
    typy_okresy = TYPY
    rezim_sk = CONFIG.get("bazos_celoslovensky")   # True = celé SR; "kontrola" = celé SR aj po okresoch a porovnať
    sk = []
    if rezim_sk and not plny and stav_sk is not None:
        sk, typy_okresy = skenuj_bazos_sk(stav_sk, TYPY, zname)
        for r in sk:
            vysledky.setdefault(r["pid"], r)
        log(f"Bazoš celé SR: {len(sk)} inzerátov, z toho v sledovaných okresoch {sum(1 for r in sk if r['okres'] in OKRESY)}"
            + (f"; po okresoch ešte: {', '.join(typy_okresy)}" if typy_okresy else ""))
        if rezim_sk == "kontrola":
            typy_okresy = TYPY
    for (psc, okruh), okresy in bazos_hladania().items():
        plne_h = plny or bool(okresy & plne)
        if not plne_h and not typy_okresy:
            continue
        typy = typy_radar if (typy_radar is not None and okresy <= RADAR_OKRESY and not plne_h) else TYPY
        if not plne_h:
            typy = [t for t in typy if t in typy_okresy]
        for typ in typy:
            if typ not in BAZOS_KAT:
                continue
            kat = BAZOS_KAT[typ]
            offset, strana = 0, 0
            while True:
                riadky, celkom = bazos_strana(kat, psc, okruh, offset)
                strana += 1
                for r in riadky:
                    r["typ"] = typ
                    r["okres"] = bazos_okres(r) or r["okres_bazos"]
                    vysledky.setdefault(r["pid"], r)
                krok = bazos_krok(riadky)
                if not riadky or offset + krok >= celkom or strana >= 40:
                    break
                if plne_h and not plny and strana >= BAZOS_STRAN_PRVE:
                    break
                if not plne_h:
                    netop = [r for r in riadky if not r.get("top")]
                    dosiahol_zname = any(r["pid"] in zname for r in netop)
                    if (dosiahol_zname and strana >= max_stran) or strana >= BAZOS_MAX_STRAN_KRATKA or (not zname and strana >= max_stran):
                        break
                offset += krok
    # režim „kontrola“: čo našlo hľadanie po okresoch a celoslovenské čítanie nie (v rovnakom rozsahu čísel inzerátov)
    if rezim_sk == "kontrola" and sk and stav_sk is not None:
        ids_sk = {r["pid"] for r in sk}
        od, do = {}, {}
        for r in sk:
            if not r.get("top"):
                od[r["typ"]] = min(od.get(r["typ"], 10**12), int(r["pid"]))
                do[r["typ"]] = max(do.get(r["typ"], 0), int(r["pid"]))
        # porovnáva sa len rozsah čísel, ktorý celoslovenské čítanie videlo – inzerát pridaný počas behu (číslo vyššie)
        # nájde celoslovenské čítanie až pri ďalšej kontrole, to nie je vynechanie

        def v_rozsahu(r):
            return r.get("typ") in od and od[r["typ"]] <= int(r["pid"]) <= do[r["typ"]]
        vynechane = [r for r in vysledky.values() if r["pid"] not in ids_sk and not r.get("top") and r.get("okres") in OKRESY and v_rozsahu(r)]
        k = stav_sk.setdefault("_kontrola", {"behov": 0, "porovnanych": 0, "vynechane": 0, "priklady": []})
        k["behov"] += 1
        k["porovnanych"] += sum(1 for r in vysledky.values() if not r.get("top") and r.get("okres") in OKRESY and v_rozsahu(r))
        k["vynechane"] += len(vynechane)
        k["priklady"] = (k["priklady"] + [f"{NOW_ISO[:16]} {r['typ']} {r['pid']}" for r in vynechane])[-20:]
        log(f"Bazoš kontrola: celoslovensky vynechané {len(vynechane)} (spolu {k['vynechane']} z {k['porovnanych']} za {k['behov']} behov)")
    log(f"Bazoš: {len(vysledky)} inzerátov v okolí")
    return list(vysledky.values())


# ---------------------------------------------------------------- NEHNUTEĽNOSTI.SK / REALITY.SK

NEHN_TYP = {"APARTMENTS": "byt", "HOUSES": "dom", "LANDS": "pozemok", "COTTAGES_AND_CABINS": "chata"}


def flight_data(h):
    chunks = re.findall(r'self\.__next_f\.push\(\[1,"(.*?)"\]\)</script>', h, re.S)
    out = []
    for c in chunks:
        try:
            out.append(json.loads('"' + c + '"'))
        except json.JSONDecodeError:
            pass
    return "".join(out)


def _znova_strana(portal, strana, prvy, nacitaj):
    """Pri plnej kontrole: strana vrátila menej inzerátov ako plná strana (portál niekedy v noci pošle prázdnu alebo
    neúplnú stránku, hoci odpovie „v poriadku“). Po chvíli ju skúsime ešte raz – inak by sa zvyšok zoznamu nenačítal."""
    time.sleep(random.uniform(20, 40))
    druhy = nacitaj()
    if len(druhy) > len(prvy):
        log(f"  ! {portal} strana {strana}: najprv {len(prvy)} inzerátov, na druhý pokus {len(druhy)}")
        return druhy
    return prvy


def nehn_strana(okres_slug, strana):
    url = f"https://www.nehnutelnosti.sk/vysledky/{okres_slug}/predaj?order=NEWEST&page={strana}"
    h = get(url)
    if not h:
        return []
    data = flight_data(h)
    dec = json.JSONDecoder()
    vysledky, videne = [], set()
    for m in re.finditer(r'\{"advertisement":\{', data):
        try:
            obj, _ = dec.raw_decode(data, m.start())
        except json.JSONDecodeError:
            continue
        ad = obj.get("advertisement", {})
        if not ad.get("id") or ad["id"] in videne:
            continue
        videne.add(ad["id"])
        vysledky.append(ad)
    return vysledky


def skenuj_nehnutelnosti(plny, max_stran, plne=frozenset()):
    vysledky = []
    for okres in OKRESY:
        slug, cely = OKRESY_SR[okres]["slug"], plny or ("nehnutelnosti", okres) in plne
        strana = 1
        while True:
            ads = nehn_strana(slug, strana)
            if cely and len(ads) < 30:
                ads = _znova_strana("Nehnuteľnosti.sk", strana, ads, lambda: nehn_strana(slug, strana))
            for ad in ads:
                ad["_okres"] = okres
            vysledky += ads
            if len(ads) < 30 or (not cely and strana >= max_stran) or strana >= 40:
                break
            strana += 1
    log(f"Nehnuteľnosti.sk: {len(vysledky)} inzerátov")
    return vysledky


def skenuj_reality(plny, max_stran, plne=frozenset()):
    vysledky = []
    for okres in OKRESY:
        cely = plny or ("reality", okres) in plne
        strana = 1
        while True:
            url = f"https://www.reality.sk/{OKRESY_SR[okres]['slug']}/predaj/" + (f"?page={strana}" if strana > 1 else "")

            def nacitaj(url=url):
                h = get(url)
                return BeautifulSoup(h, "html.parser").select("div.offer[data-offer-id]") if h else []
            bloky = nacitaj()
            if cely and len(bloky) < 24:
                bloky = _znova_strana("Reality.sk", strana, bloky, nacitaj)
            if not bloky:
                break
            for b in bloky:
                a = b.select_one("a[href]")
                t = b.select_one("h2.offer-title")
                params = b.select_one("p.offer-params")
                cena = b.select_one("p.offer-price")
                loc = b.select_one("a.offer-location")
                rk = b.select_one(".logos__rk-logo img")
                img = b.select_one("img[data-lazy-src]")
                cena_txt = ""
                if cena:
                    cena_txt = cena.find(string=True, recursive=False) or cena.get_text(" ", strip=True)
                vysledky.append({
                    "pid": b["data-offer-id"],
                    "url": "https://www.reality.sk" + a["href"] if a else None,
                    "nazov": t.get_text(" ", strip=True) if t else "",
                    "params": params.get_text(" ", strip=True) if params else "",
                    "cena_txt": cena_txt.strip(),
                    "obec_txt": loc.get_text(" ", strip=True).replace("Reality ", "") if loc else "",
                    "rk": (rk.get("title") or "RK").split("|")[0].strip() if rk else None,
                    "foto": img["data-lazy-src"] if img else None,
                    "okres": okres,
                })
            if len(bloky) < 24 or (not cely and strana >= max(1, max_stran - 1)) or strana >= 40:
                break
            strana += 1
    log(f"Reality.sk: {len(vysledky)} inzerátov")
    return vysledky


# ---------------------------------------------------------------- TOPREALITY.SK

def skenuj_topreality(plny, max_stran, plne=frozenset()):
    vysledky = []
    for okres in OKRESY:
        # region = oficiálny kód okresu (810 Spišská Nová Ves, 704 Levoča…)
        reg = OKRESY_SR[okres]["kod"]
        obec_param = f"d{reg}-Okres {okres}"
        cely = plny or ("topreality", okres) in plne
        q = (f"?form=1&obec={quote_plus(obec_param)}&region%5B0%5D={reg}&sort=id_desc"
             f"&n_search=search&searchType=string")
        strana = 1
        while True:
            cesta = "/vyhladavanie-nehnutelnosti.html" if strana == 1 else f"/vyhladavanie-nehnutelnosti-{strana}.html"
            stav = {}

            def nacitaj(url="https://www.topreality.sk" + cesta + q, stav=stav):
                h = get(url)
                stav["h"] = h or ""
                return BeautifulSoup(h, "html.parser").select("div.row.estate[data-idinz]") if h else []
            bloky = nacitaj()
            if cely and len(bloky) < 15:
                bloky = _znova_strana("TopReality.sk", strana, bloky, nacitaj)
            h = stav["h"]
            if not bloky:
                break
            for e in bloky:
                a = e.select_one("h2.card-title a")
                loc = e.select_one(".location")
                pr = e.select_one("strong.price")
                plochy = {}
                for sp in e.select(".areas span.tooltip-area"):
                    trieda = " ".join(sp.get("class", []))
                    v = cislo(sp.select_one(".value").get_text(" ", strip=True)) if sp.select_one(".value") else None
                    for k in ("area-floor", "area-building", "area-plot"):
                        if k in trieda:
                            plochy[k] = v
                linky = [x.get_text(" ", strip=True) for x in e.select(".links li a")]
                rk = e.select_one('a[href*="realitne-kancelarie"]')
                profi = e.select_one(".tooltip-overena") is not None
                img = e.select_one("img[data-src]")
                datum = e.select_one("li.date")
                vysledky.append({
                    "pid": e["data-idinz"],
                    "url": a["href"] if a else None,
                    "nazov": a.get_text(" ", strip=True) if a else "",
                    "lokalita": loc.get_text(" ", strip=True) if loc else "",
                    "cena_txt": pr.get_text(" ", strip=True) if pr else "",
                    "plochy": plochy,
                    "kategoria": linky[0] if linky else "",
                    "rk": rk.get_text(" ", strip=True) if rk else ("PROFI klient" if profi else None),
                    "foto": ("https://www.topreality.sk" + img["data-src"]) if img and img["data-src"].startswith("/") else (img["data-src"] if img else None),
                    "datum": datum.get_text(strip=True) if datum else None,
                    "okres": okres,
                })
            celkom = re.search(r"<strong>(\d+)</strong> inzerátov", h)
            celkom = int(celkom.group(1)) if celkom else 0
            if not bloky or strana * 15 >= celkom or (not cely and strana >= max_stran) or strana >= 60:
                break
            strana += 1
    log(f"TopReality.sk: {len(vysledky)} inzerátov")
    return vysledky


# ---------------------------------------------------------------- normalizácia

CENA_MAX = 50_000_000  # vyššia cena je preklep alebo „zástupná“ cena


def zaznam(**kw):
    z = {
        "id": None, "portal": None, "portaly": [], "url": None, "nazov": "", "typ": None, "izby": None,
        "cena": None, "plocha": None, "cena_m2": None, "obec": None, "okres": None,
        "predajca": None, "predajca_typ": None, "predajca_dovod": None, "foto": None, "popis": "",
        "publikovane": None, "podtyp": None, "lat": None, "lon": None, "ulica": None,
    }
    z.update(kw)
    # nezmyselné čísla od predávajúcich (napr. cena „111 111 111 111 €“) – databáza by odmietla celú dávku
    if z["cena"] is not None and not 0 < z["cena"] <= CENA_MAX:
        z["cena"] = None
    if z["izby"] is not None and not 0 < z["izby"] <= 30:
        z["izby"] = None
    if z["plocha"]:
        lo, hi = ROZSAH[z["typ"]]
        if not lo <= z["plocha"] <= hi:
            z["plocha"] = None
    if z["typ"] == "pozemok" and not z["podtyp"]:
        z["podtyp"] = podtyp_pozemku(z["nazov"] + " " + (z["popis"] or ""), z["plocha"])
    if z["typ"] == "byt" and not z["izby"]:
        z["izby"] = izby_z_textu(z["nazov"] + " " + (z["popis"] or ""))
    if z["cena"] and z["plocha"]:
        z["cena_m2"] = round(z["cena"] / z["plocha"], 1)
    return z


def norm_bazos(r, pocty_uzivatelov):
    if r["okres"] not in OKRESY or je_dopyt(r["nazov"]):
        return None
    text = r["nazov"] + "\n" + r.get("popis_plny", r["popis"])
    typ = r["typ"]
    # Bazoš kategória je spoľahlivá, len chaty/domy sa niekedy prelínajú
    t2 = typ_z_textu(r["nazov"])
    if typ in ("dom", "chata") and t2 in ("dom", "chata"):
        typ = t2
    if typ not in TYPY:
        return None
    if typ_z_textu(text) is None:
        return None  # nesúvisí s nehnuteľnosťou (napr. stavebný materiál)
    obec = najdi_obec_v_texte(text, r["okres"])
    if not obec and mimo_okresu(r["nazov"], r["okres"]):
        return None  # Bazoš ho zaradil do okresu, ale nehnuteľnosť je inde

    meno = r.get("uzivatel") or ""
    druh, dovod = klasifikuj_text(text)
    pocet = pocty_uzivatelov.get(r.get("uzivatel_id"), 0)
    if MENO_RK.search(bez_diakritiky(meno)):
        ptyp, dovod = "rk", f"meno predajcu: {meno}"
    elif druh == "sukromny":
        ptyp = "sukromny"
    elif druh == "rk":
        ptyp = "rk"
    elif druh == "slabe" and pocet >= 2:
        ptyp, dovod = "rk", f"{dovod.replace(' – možno RK', '')} a predajca má {pocet} realitné inzeráty"
    elif druh == "slabe":
        ptyp = "asi_sukromny"
    elif pocet >= 4:
        ptyp, dovod = "rk", f"predajca má {pocet} realitných inzerátov"
    else:
        ptyp, dovod = "asi_sukromny", "Bazoš – bez znakov realitky"
    return zaznam(
        id=f"bazos:{r['pid']}", portal="bazos", portaly=["bazos"], url=r["url"], nazov=r["nazov"], typ=typ,
        cena=cena_z_textu(r["cena_txt"]), plocha=plocha_z_textu(text, typ), obec=obec, okres=r["okres"],
        predajca=meno or None, predajca_typ=ptyp, predajca_dovod=dovod, foto=r["foto"],
        popis=r.get("popis_plny", r["popis"])[:1500], publikovane=r["datum"],
    )


def gps_z_lokality(loc, okres):
    """Presná poloha inzerátu, ak ju portál posiela (realitná mapa). Hľadá dvojicu súradníc v údajoch o lokalite."""
    def najdi(o, h=0):
        if h > 3 or not isinstance(o, dict):
            return None
        for a, b in (("latitude", "longitude"), ("lat", "lon"), ("lat", "lng")):
            x, y = o.get(a), o.get(b)
            if isinstance(x, (int, float)) and isinstance(y, (int, float)):
                return float(x), float(y)
        for v in o.values():
            r = najdi(v, h + 1) if isinstance(v, dict) else None
            if r:
                return r
        return None
    r = najdi(loc or {})
    # len body v okrese inzerátu (s rezervou) – portál občas pošle polohu úplne inde
    b = OKRESY_SR.get(okres, {}).get("box") or (47.7, 49.65, 16.8, 22.6)
    if r and b[0] < r[0] < b[1] and b[2] < r[1] < b[3]:
        return round(r[0], 6), round(r[1], 6)
    return None, None


def ulica_z_lokality(loc, obec):
    """Ulica z údajov portálu – buď samostatné pole, alebo prvá časť názvu lokality („Hnilecká cesta, Spišská Nová Ves, okres …“)."""
    u = loc.get("street") or loc.get("streetName")
    if not isinstance(u, str) or not u.strip():
        prva = str(loc.get("name") or "").split(",")[0].strip()
        u = prva if prva and prva != "-" and prva != (obec or "") and not prva.startswith("okres") else None
    return u.strip() if isinstance(u, str) and u.strip() else None


NEHN_KATEGORIA = {"byty": "byt", "domy": "dom", "pozemky": "pozemok", "chaty a chalupy": "chata"}


def _nehn_text(v):
    """Next.js posiela chýbajúce hodnoty ako „$undefined“"""
    return v if isinstance(v, str) and v and v != "$undefined" else None


def norm_nehn_novy(ad):
    """Formát Nehnuteľnosti.sk od 1. 11. 2026: category/subcategory ako text, address.location, agency.nameOfAdvertiser."""
    kat = (_nehn_text(ad.get("category")) or "").lower()
    sub = _nehn_text(ad.get("subcategory")) or ""
    subb = bez_diakritiky(sub)
    typ = NEHN_KATEGORIA.get(kat)
    if kat == "objekty" and "garaz" in subb:
        typ = "garaz"
    if typ not in TYPY or (ad.get("transaction") and ad.get("transaction") != "Predaj") or je_dopyt(ad.get("title")):
        return None
    lok = [x.strip() for x in (_nehn_text((ad.get("address") or {}).get("location")) or "").split(",") if x.strip()]
    okres = next((x[6:].strip() for x in reversed(lok) if x.lower().startswith("okres ")), None)
    okres = re.sub(r"\s*-\s*", "-", okres) if okres else ad["_okres"]   # „Košice - okolie“
    if okres not in OKRESY:
        return None
    casti = [x for x in lok if not x.lower().startswith("okres ")]
    obec = next((o for o in (normalizuj_obec(x, okres) for x in reversed(casti)) if o), None)
    ulica = casti[0] if len(casti) > 1 and normalizuj_obec(casti[0], okres) is None else None
    agentura = ad.get("agency") if isinstance(ad.get("agency"), dict) else {}
    meno_rk = _nehn_text(agentura.get("nameOfAdvertiser"))
    profi = bool((ad.get("seller") or {}).get("isAgencyProfi")) if isinstance(ad.get("seller"), dict) else False
    if meno_rk or profi:
        ptyp, meno, dovod = "rk", meno_rk, "portál: realitná kancelária"
    else:
        druh, dovod = klasifikuj_text(ad.get("title", ""))
        ptyp = "asi_sukromny" if druh in ("rk", "slabe") else "sukromny"
        meno, dovod = None, "portál: súkromná osoba" + (f" (ale {dovod})" if druh in ("rk", "slabe") else "")
    izby = None
    if typ == "byt":
        m = re.search(r"([1-6])\s*izbov", subb)
        izby = int(m.group(1)) if m else (1 if "garson" in subb else None)
    cena = cena_z_textu(_nehn_text((ad.get("price") or {}).get("price")))
    plocha = ad.get("area") if isinstance(ad.get("area"), (int, float)) else None
    podtyp = None
    if typ == "pozemok":
        if re.search(r"orna|luka|pasien|les|sad|vinic|polnohosp|chmel", subb):
            podtyp = "poda"
        elif re.search(r"zahrad|rekreacn", subb):
            podtyp = "zahrada"
        else:
            podtyp = podtyp_pozemku(ad.get("title", ""), plocha)
    foto = _nehn_text((ad.get("photos") or {}).get("previewPhotoUrl")) if isinstance(ad.get("photos"), dict) else None
    return zaznam(
        id=f"un:{ad['id']}", portal="nehnutelnosti", portaly=["nehnutelnosti"],
        url=f"https://www.nehnutelnosti.sk/detail/{ad['id']}/{_nehn_text(ad.get('slug')) or ''}", nazov=ad.get("title", ""), typ=typ,
        izby=izby, cena=cena, plocha=plocha, obec=obec, okres=okres,
        predajca=meno, predajca_typ=ptyp, predajca_dovod=dovod, foto=foto, podtyp=podtyp, ulica=ulica,
        popis=(_nehn_text(ad.get("description")) or "")[:1500],
    )


def norm_nehn(ad):
    if "parameters" not in ad and isinstance(ad.get("category"), str):
        return norm_nehn_novy(ad)
    par = ad.get("parameters", {})
    cat = par.get("category", {})
    main, sub = cat.get("mainValue"), cat.get("subValue", "")
    typ = NEHN_TYP.get(main)
    if main == "OBJECTS" and "GARAGE" in (sub or ""):
        typ = "garaz"
    if typ not in TYPY or je_dopyt(ad.get("title")):
        return None
    loc = ad.get("location", {})
    okres = (loc.get("district") or "").replace("okres ", "") or ad["_okres"]
    if okres not in OKRESY:
        return None
    obec = normalizuj_obec(loc.get("city"), okres)
    adv = ad.get("advertiser") or {}
    if adv.get("type") == "PRIVATE_PERSON":
        druh, dovod = klasifikuj_text(ad.get("title", ""))
        ptyp = "asi_sukromny" if druh in ("rk", "slabe") else "sukromny"
        dovod = "portál: súkromná osoba" + (f" (ale {dovod})" if druh in ("rk", "slabe") else "")
        meno = adv.get("name")
    else:
        ptyp = "rk"
        meno = (adv.get("parent") or {}).get("name") or adv.get("name")
        dovod = "portál: realitná kancelária" if adv.get("type") in ("AGENT", "AGENCY") else f"portál: {adv.get('type')}"
    price = ad.get("price") or {}
    cena = price.get("priceNum") or cena_z_textu(price.get("price"))
    if cena and cena < 500:
        cena = None
    sef = ad.get("sefName") or ""
    fotky = ad.get("photos") or []
    return zaznam(
        id=f"un:{ad['id']}", portal="nehnutelnosti", portaly=["nehnutelnosti"],
        url=f"https://www.nehnutelnosti.sk/detail/{ad['id']}/{sef}", nazov=ad.get("title", ""), typ=typ,
        izby=IZBY_NEHN.get(sub), cena=int(cena) if cena else None, plocha=par.get("area"), obec=obec, okres=okres,
        predajca=meno, predajca_typ=ptyp, predajca_dovod=dovod, foto=fotky[0]["url"] if fotky else None,
        publikovane=(ad.get("createdAt") or "")[:10] or None,
        podtyp=podtyp_pozemku(ad.get("title", ""), par.get("area"), sub) if typ == "pozemok" else None,
        lat=gps_z_lokality(loc, okres)[0], lon=gps_z_lokality(loc, okres)[1],
        ulica=ulica_z_lokality(loc, obec),
    )


def norm_reality(r):
    text = r["nazov"] + " " + r["params"]
    typ = typ_z_textu(r["params"]) or typ_z_textu(r["nazov"])
    if typ not in TYPY or je_dopyt(r["nazov"]):
        return None
    obec = normalizuj_obec(r["obec_txt"], r["okres"])
    plocha = None
    m = re.search(r"\|\s*([\d \.,]+)\s*m", unescape(r["params"]))
    if m:
        plocha = cislo(m.group(1))
    if r["rk"]:
        ptyp, dovod = "rk", "portál: logo RK"
    else:
        # chýbajúce logo RK nie je dôkaz súkromníka – na Reality.sk inzerujú bez loga aj realitky a developeri
        druh, d = klasifikuj_text(r["nazov"])
        ptyp, dovod = "asi_sukromny", "portál: bez loga RK" + (f" (ale {d})" if druh in ("rk", "slabe") else "")
    return zaznam(
        id=f"un:{r['pid']}", portal="reality", portaly=["reality"], url=r["url"], nazov=r["nazov"], typ=typ,
        cena=cena_z_textu(r["cena_txt"]), plocha=plocha, obec=obec, okres=r["okres"],
        predajca=r["rk"], predajca_typ=ptyp,
        predajca_dovod=dovod, foto=r["foto"],
        izby=izby_z_textu(r["params"]) if typ == "byt" else None,
    )


def norm_topreality(r):
    typ = typ_z_textu(r["kategoria"]) or typ_z_textu(r["nazov"])
    if typ not in TYPY or je_dopyt(r["nazov"]):
        return None
    lok = r["lokalita"]
    m = re.search(r"([^,()]+?)\s*\(([^)]+)\)\s*$", lok)
    obec_txt = m.group(1) if m else lok.split(",")[-1]
    obec = normalizuj_obec(obec_txt.strip(), r["okres"]) or najdi_obec_v_texte(r["nazov"], r["okres"])
    pl = r["plochy"]
    if typ == "pozemok":
        plocha = pl.get("area-plot") or pl.get("area-floor")
    else:
        plocha = pl.get("area-floor") or pl.get("area-building")
    if r["rk"]:
        ptyp, meno, dovod = "rk", r["rk"], "portál: profil RK"
    else:
        druh, dovod = klasifikuj_text(r["nazov"])
        ptyp = "asi_sukromny" if druh in ("rk", "slabe") else "sukromny"
        meno, dovod = None, ("portál: bez RK" + (f" (ale {dovod})" if druh in ("rk", "slabe") else ""))
    d = r.get("datum")
    pub = None
    if d and re.fullmatch(r"\d{1,2}\.\d{1,2}\.\d{4}", d):
        dd, mm, yy = d.split(".")
        pub = f"{yy}-{int(mm):02d}-{int(dd):02d}"
    return zaznam(
        id=f"topreality:{r['pid']}", portal="topreality", portaly=["topreality"], url=r["url"], nazov=r["nazov"],
        typ=typ, cena=cena_z_textu(r["cena_txt"]), plocha=plocha, obec=obec, okres=r["okres"],
        predajca=meno, predajca_typ=ptyp, predajca_dovod=dovod, foto=r["foto"], publikovane=pub,
        izby=izby_z_textu(r["kategoria"] + " " + r["nazov"]) if typ == "byt" else None,
        podtyp=podtyp_pozemku(r["kategoria"] + " " + r["nazov"], plocha) if typ == "pozemok" else None,
    )


# ---------------------------------------------------------------- stav, porovnanie

# ---- úložisko: databáza Supabase (ostrá prevádzka) alebo lokálny súbor docs/data.json (test)
DB_URL = (os.environ.get("SUPABASE_URL") or "").rstrip("/")
DB_KEY = os.environ.get("SUPABASE_KEY") or ""
SKENER_KLUC = os.environ.get("SKENER_KLUC") or ""
POUZI_DB = bool(DB_URL and DB_KEY and SKENER_KLUC)
STLPCE = ["id", "portal", "portaly", "url", "nazov", "typ", "podtyp", "izby", "cena", "plocha", "cena_m2", "obec",
          "okres", "predajca", "predajca_typ", "predajca_dovod", "foto", "popis", "publikovane", "prvy_krat",
          "naposledy", "aktivny", "duplikat_z", "dalsie_odkazy", "historia_cien", "lat", "lon", "ulica", "obnovene", "suvisiace"]
_POVODNE = {}  # odtlačky riadkov z databázy – posielame len zmenené


def _docasna_chyba(r):
    """chvíľkové zaváhanie databázy (vypršaný čas, preťaženie) – oplatí sa skúsiť znova"""
    return r.status_code in (502, 503, 504, 520, 522, 524) or (r.status_code == 500 and '"57014"' in r.text)


def _rpc(fn, **args):
    for pokus in range(3):
        try:
            r = requests.post(f"{DB_URL}/rest/v1/rpc/{fn}", json=args, timeout=120,
                              headers={"apikey": DB_KEY, "Authorization": f"Bearer {DB_KEY}", "Content-Type": "application/json"})
        except (requests.ConnectionError, requests.Timeout) as e:
            if pokus == 2:
                raise RuntimeError(f"databáza {fn}: nedostupná ({str(e)[:200]})")
        else:
            if r.status_code < 300:
                return r.json() if r.text else None
            if pokus == 2 or not _docasna_chyba(r):
                raise RuntimeError(f"databáza {fn}: {r.status_code} {r.text[:300]}")
        log(f"  ! databáza {fn}: chvíľková chyba, skúšam znova o {5 + pokus * 10} s")
        time.sleep(5 + pokus * 10)


def _riadok(z):
    r = {k: z.get(k) for k in STLPCE}
    for k in ("prvy_krat", "naposledy"):
        if r[k]:
            r[k] = datetime.fromisoformat(str(r[k]).replace("Z", "+00:00")).astimezone(timezone.utc).isoformat(timespec="seconds")
    r["portaly"] = r["portaly"] or []
    r["dalsie_odkazy"] = r["dalsie_odkazy"] or []
    r["historia_cien"] = r["historia_cien"] or []
    if r["cena"] is not None and not 0 < r["cena"] <= CENA_MAX:
        r["cena"], r["cena_m2"] = None, None
    if r["izby"] is not None and not 0 < r["izby"] <= 30:
        r["izby"] = None
    if r["plocha"] is not None:
        r["plocha"] = float(r["plocha"])
    if r["cena_m2"] is not None:
        r["cena_m2"] = float(r["cena_m2"])
    return r


def _odtlacok(z):
    o = z.get("odhad")
    if o:
        o = {"median": float(o["median"]), "rozdiel_pct": float(o["rozdiel_pct"]), "skupina": o["skupina"],
             "n": int(o["n"]), "jednotka": o["jednotka"]}
    return json.dumps([_riadok(z), o, bool(z.get("podhodnotene"))], sort_keys=True, ensure_ascii=False, default=str)


def _nacitaj_inzeraty_db():
    """Všetky inzeráty s odhadom po stranách. Strana nadväzuje na posledný načítaný inzerát (skener_nacitat_po) –
    databáza tak nemusí pri každej ďalšej strane znova prejsť všetky predchádzajúce (30. 11. 2026: z ~18 s na ~1 s
    na jeden beh). Ak databáza novú funkciu ešte nemá, načíta sa po starom."""
    inzeraty, po = {}, None
    try:
        while True:
            davka = _rpc("skener_nacitat_po", p_kluc=SKENER_KLUC, p_po=po, p_pocet=1000)
            for r in davka:
                inzeraty[r["id"]] = r
            if len(davka) < 1000:
                return inzeraty
            po = davka[-1]["id"]
    except RuntimeError as e:
        if "skener_nacitat_po" not in str(e) or not ("PGRST202" in str(e) or "404" in str(e)):
            raise
        log("  ! databáza ešte nemá skener_nacitat_po – načítavam po starom")
    inzeraty, od = {}, 0
    while True:
        davka = _rpc("skener_nacitat", p_kluc=SKENER_KLUC, p_od=od, p_pocet=500)
        for r in davka:
            inzeraty[r["id"]] = r
        if len(davka) < 500:
            return inzeraty
        od += 500


def nacitaj_stav():
    if POUZI_DB:
        inzeraty = _nacitaj_inzeraty_db()
        meta = _rpc("skener_meta", p_kluc=SKENER_KLUC, p_meta=None) or {}
        for z in inzeraty.values():
            z["odhad"] = z.pop("_odhad", None)
            _POVODNE[z["id"]] = _odtlacok(z)
        log(f"Databáza: načítaných {len(inzeraty)} inzerátov")
        return {"meta": meta, "inzeraty": inzeraty}
    if DATA_FILE.exists():
        return json.loads(DATA_FILE.read_text(encoding="utf-8"))
    return {"meta": {}, "inzeraty": {}}


def uloz_stav(stav):
    if POUZI_DB:
        zmenene = [z for z in stav["inzeraty"].values() if _POVODNE.get(z["id"]) != _odtlacok(z)]
        for i in range(0, len(zmenene), 250):
            davka = zmenene[i:i + 250]
            odhady = [dict(z["odhad"], inzerat_id=z["id"], podhodnotene=bool(z.get("podhodnotene")))
                      for z in davka if z.get("odhad")]
            _rpc("skener_ulozit", p_kluc=SKENER_KLUC, p_inzeraty=[_riadok(z) for z in davka], p_odhady=odhady)
        _rpc("skener_meta", p_kluc=SKENER_KLUC, p_meta=stav["meta"])
        log(f"Databáza: uložených {len(zmenene)} zmenených inzerátov")
        return
    DATA_FILE.parent.mkdir(parents=True, exist_ok=True)
    DATA_FILE.write_text(json.dumps(stav, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")


def obnov_naposledy(e):
    """Čas „naposledy videný“ obnovíme najviac raz za 12 h – stačí na zistenie zmiznutých (3 dni)
    a databáza tak nedostáva pri každej kontrole stovky zbytočných zmien."""
    try:
        if NOW - datetime.fromisoformat(str(e.get("naposledy"))) < timedelta(hours=12):
            return e["naposledy"]
    except (TypeError, ValueError):
        pass
    return NOW_ISO


def kluc_duplicity(z):
    if z.get("cena"):
        return (z["typ"], z["okres"], int(z["cena"]))
    t = " ".join(slova_nazvu(z.get("nazov")))
    return (z["typ"], z["okres"], "t:" + t) if len(t) >= 12 else None


def slova_nazvu(nazov):
    return [w for w in re.findall(r"[a-z0-9]+", bez_diakritiky(nazov or "")) if len(w) >= 3 and w not in ("predaj", "predam", "na", "predaju")]


def je_silne_rk(z):
    """RK podľa portálu, mena predajcu alebo jasného textu – nie len podľa počtu inzerátov či slova „ponúkame“."""
    d = z.get("predajca_dovod") or ""
    return z.get("predajca_typ") == "rk" and " inzeruje RK (" not in d and "inzerát" not in d


def je_duplikat_bez_ceny(a, b):
    """Ten istý inzerát, keď na jednom portáli chýba cena („dohodou“): rovnaká plocha, obec a takmer rovnaký názov.
    Prísnejšie než pri rovnakej cene – plochy ako 68 m² alebo 600 m² má veľa rôznych nehnuteľností."""
    if not a.get("plocha") or not b.get("plocha") or a.get("typ") != b.get("typ"):
        return False
    if (a.get("predajca_typ") == "rk") != (b.get("predajca_typ") == "rk"):
        return False   # súkromník sa nesmie schovať pod realitku len podľa plochy
    pa, pb = float(a["plocha"]), float(b["plocha"])
    rozdiel = abs(pa - pb) / max(pa, pb)
    if a.get("obec") and b.get("obec") and a["obec"] != b["obec"]:
        return False
    if a.get("izby") and b.get("izby") and a["izby"] != b["izby"]:
        return False
    sa, sb = set(slova_nazvu(a.get("nazov"))), set(slova_nazvu(b.get("nazov")))
    podobnost = len(sa & sb) / len(sa | sb) if sa and sb else 0
    if a["typ"] in ("byt", "dom", "garaz"):
        return rozdiel <= 0.01 and podobnost >= 0.7
    # pozemky a chaty: nezaokrúhlená plocha (4 473 m²) je silný znak, okrúhla (600 m²) nie
    okruhla = pa % 50 == 0 or pb % 50 == 0
    return rozdiel <= 0.005 and (podobnost >= 0.5 or (podobnost >= 0.25 and not okruhla))


def je_duplikat(a, b):
    """Ten istý inzerát na inom portáli (alebo dvakrát od toho istého predajcu)."""
    if a.get("obec") and b.get("obec") and a["obec"] != b["obec"]:
        return False
    if a.get("izby") and b.get("izby") and a["izby"] != b["izby"]:
        return False
    sa, sb = set(slova_nazvu(a.get("nazov"))), set(slova_nazvu(b.get("nazov")))
    podobnost = len(sa & sb) / len(sa | sb) if sa and sb else 0
    if a.get("plocha") and b.get("plocha"):
        if a["plocha"] == b["plocha"]:
            return True
        rozdiel = abs(float(a["plocha"]) - float(b["plocha"])) / max(float(a["plocha"]), float(b["plocha"]))
        # rovnaká cena a takmer rovnaká plocha, ale celkom iný názov = dva rôzne byty v tom istom dome
        if rozdiel <= 0.03 and podobnost > 0.25:
            return True
        # portály uvádzajú plochu trochu inak (21 vs 21,7 m²) – pri takmer rovnakom názve je to ten istý inzerát
        return rozdiel <= 0.06 and len(sa & sb) >= 3 and podobnost >= 0.6
    if not sa or not sb:
        return False
    # všeobecné názvy („3-izbový byt“) nestačia – treba aspoň 3 spoločné významové slová
    return len(sa & sb) >= 3 and podobnost >= 0.5


def izby_skupina(z):
    i = z.get("izby")
    if not i:
        return "?"
    return str(min(i, 4)) + ("+" if i >= 4 else "")


def velkost_pozemku(m2):
    if m2 < 1500:
        return "do 1 500 m²"
    if m2 < 5000:
        return "1 500–5 000 m²"
    return "nad 5 000 m²"


SUSEDNE_KM = 35   # „okolie“ pri porovnaní cien: okresy, ktorých stred je do 35 km (Spišská Nová Ves – Levoča 11 km)
_SUSEDNE = {}


def susedne_okresy(okres):
    if okres not in _SUSEDNE:
        a = OKRESY_SR.get(okres)
        if not a:
            _SUSEDNE[okres] = {okres}
        else:
            p = math.pi / 180
            def km(b):
                x = (math.sin((b[0] - a["stred"][0]) * p / 2) ** 2
                     + math.cos(a["stred"][0] * p) * math.cos(b[0] * p) * math.sin((b[1] - a["stred"][1]) * p / 2) ** 2)
                return 12742 * math.asin(math.sqrt(x))
            _SUSEDNE[okres] = {o for o, d in OKRESY_SR.items() if km(d["stred"]) <= SUSEDNE_KM} | {okres}
    return _SUSEDNE[okres]


def vyhodnot_ceny(inzeraty):
    """Pre každý aktívny inzerát porovná cenu za m² s mediánom podobných ponúk."""
    prah = CONFIG["podhodnotene_o_percent"]
    min_n = CONFIG["min_porovnatelnych"]
    aktivne = [z for z in inzeraty.values() if z.get("aktivny") and not z.get("duplikat_z")]

    def hodnota(z):
        if z["typ"] == "garaz":
            return z.get("cena")
        return z.get("cena_m2")

    def platne(z):
        v = hodnota(z)
        if not v or not z.get("cena") or z["cena"] < 2000:
            return False
        if z["typ"] != "garaz" and not z.get("plocha"):
            return False
        if z["typ"] == "garaz" and re.search(r"parkovac|statie|stojisk", bez_diakritiky(z["nazov"])):
            return False
        if re.search(r"podiel|spoluvlastn|\b1/2\b|\b1/3\b|\b1/4\b", bez_diakritiky(z["nazov"] + " " + (z.get("popis") or ""))):
            return False  # predaj podielu – cena za m² nie je porovnateľná
        lo, hi = ROZSAH[z["typ"]]
        return z["typ"] == "garaz" or lo <= z["plocha"] <= hi

    def druh(z):
        """Čo sa s čím porovnáva: byty podľa počtu izieb, pozemky podľa podtypu a veľkosti, ostatné podľa typu."""
        t = z["typ"]
        if t == "byt":
            return ("byt", izby_skupina(z))
        if t == "pozemok":
            return ("pozemok", z.get("podtyp") or "stavebny", velkost_pozemku(z["plocha"]))
        return (t,)

    # porovnateľné ponuky zoskupené vopred (raz za beh) – predtým sa pre každý inzerát prechádzal celý zoznam,
    # takže dvojnásobok inzerátov znamenal štvornásobný čas
    zaklad = [z for z in aktivne if platne(z)]
    v_obci, v_okrese, typ_v_okrese = {}, {}, {}
    for x in zaklad:
        par = (x["id"], hodnota(x))
        v_obci.setdefault((druh(x), x["obec"]), []).append(par)
        v_okrese.setdefault((druh(x), x["okres"]), []).append(par)
        typ_v_okrese.setdefault((x["typ"], x["okres"]), []).append(par)

    v_okoli = {}   # (druh, okres) → ponuky z okresu a susedných okresov; skladá sa až pri prvom použití

    def okolie(d, okres):
        if (d, okres) not in v_okoli:
            v_okoli[(d, okres)] = [par for o in susedne_okresy(okres) for par in v_okrese.get((d, o), [])]
        return v_okoli[(d, okres)]

    def skupiny(z):
        t, d = z["typ"], druh(z)
        if t == "byt":
            return [(f"byt {d[1]}-izb, {z['obec']}", v_obci.get((d, z["obec"]), [])),
                    (f"byt {d[1]}-izb, okres {z['okres']}", v_okrese.get((d, z["okres"]), [])),
                    (f"byty, okres {z['okres']}", typ_v_okrese.get(("byt", z["okres"]), []))]
        if t == "pozemok":
            nazov = f"{PODTYP_NAZOV[d[1]]} {d[2]}"
        else:
            nazov = {"dom": "domy", "chata": "chaty", "garaz": "garáže"}[t]
        return [(f"{nazov}, {z['obec']}", v_obci.get((d, z["obec"]), [])),
                (f"{nazov}, okres {z['okres']}", v_okrese.get((d, z["okres"]), [])),
                (f"{nazov}, okolie", okolie(d, z["okres"]))]

    prahy = CONFIG.get("podhodnotene_o_percent_podla_typu", {})
    for z in inzeraty.values():
        z["odhad"] = None
        z["podhodnotene"] = False
        if not z.get("aktivny") or not platne(z):
            continue
        for nazov, podobne in skupiny(z):
            if nazov.endswith(", None"):
                continue  # obec nie je známa – porovnaj s okresom
            hodnoty = [h for i, h in podobne if i != z["id"]]
            if len(hodnoty) >= min_n:
                med = statistics.median(hodnoty)
                rozdiel = round((hodnota(z) - med) / med * 100, 1)
                z["odhad"] = {"median": round(med, 1), "rozdiel_pct": rozdiel, "skupina": nazov,
                              "n": len(hodnoty), "jednotka": "€" if z["typ"] == "garaz" else "€/m²"}
                p = prahy.get(z["typ"], prah)
                z["podhodnotene"] = rozdiel <= -p and not re.search(r"rezervovan|predane|predany|predana", bez_diakritiky(z["nazov"]))
                break


# ---------------------------------------------------------------- email

def email_html(nove_sukr, podhodn, znizenia, dashboard_url):
    def riadok(z, extra=""):
        cena = f"{z['cena']:,} €".replace(",", " ") if z.get("cena") else "cena neuvedená"
        pl = f" · {z['plocha']:g} m²" if z.get("plocha") else ""
        m2 = f" · {z['cena_m2']:,.0f} €/m²".replace(",", " ") if z.get("cena_m2") and z["typ"] != "garaz" else ""
        odh = ""
        if z.get("odhad"):
            r = z["odhad"]["rozdiel_pct"]
            farba = "#1a9d51" if r < 0 else "#6b6e74"
            odh = (f"<br><span style='color:{farba};font-weight:600'>{r:+.0f} % oproti mediánu</span> "
                   f"<span style='color:#888'>({escape(z['odhad']['skupina'])}, {z['odhad']['n']} ponúk)</span>")
        predajca = {"sukromny": "Súkromný predajca", "asi_sukromny": "Pravdepodobne súkromný",
                    "rk": "RK"}[z["predajca_typ"]]
        if z.get("predajca"):
            predajca += f" – {escape(z['predajca'])}"
        portaly = ", ".join({"bazos": "Bazoš", "nehnutelnosti": "Nehnuteľnosti.sk", "reality": "Reality.sk",
                             "topreality": "TopReality.sk"}[p] for p in z["portaly"])
        return (f"<tr><td style='padding:12px 0;border-bottom:1px solid #eee'>"
                f"<a href='{escape(z['url'])}' style='color:#1f2a37;font-weight:700;font-size:15px;text-decoration:none'>{escape(z['nazov'])}</a><br>"
                f"<span style='color:#4e4e4e'>{escape(z['obec'] or 'okres ' + z['okres'])} · <b>{cena}</b>{pl}{m2}</span><br>"
                f"<span style='color:#888;font-size:13px'>{predajca} · {portaly}</span>{extra}{odh}</td></tr>")

    def sekcia(nadpis, polozky, fn=riadok):
        if not polozky:
            return ""
        return (f"<h2 style='font-size:17px;color:#a8862f;margin:24px 0 4px'>{nadpis} ({len(polozky)})</h2>"
                f"<table width='100%' cellspacing='0' cellpadding='0'>{''.join(fn(z) for z in polozky)}</table>")

    def riadok_zniz(z):
        h = z["historia_cien"]
        stara = h[-2][1]
        return riadok(z, f"<br><span style='color:#1a9d51;font-weight:600'>Znížená cena: z {stara:,} €</span>".replace(",", " "))

    link = (f"<p style='margin:24px 0'><a href='{escape(dashboard_url)}' style='background:#dab967;color:#1f2a37;"
            f"padding:10px 18px;border-radius:6px;text-decoration:none;font-weight:700'>Otvoriť prehľad všetkých inzerátov</a></p>"
            if dashboard_url else "")
    return (f"<div style='font-family:Arial,sans-serif;max-width:640px;margin:0 auto;color:#1f2a37'>"
            f"<div style='border-bottom:3px solid #dab967;padding-bottom:8px'><b style='font-size:20px'>Realitný skener</b>"
            f" <span style='color:#888'>Alpha Reality · {datetime.now().strftime('%d.%m.%Y %H:%M')}</span></div>"
            f"{sekcia('Nové súkromné inzeráty', nove_sukr)}"
            f"{sekcia('Podhodnotené ponuky', podhodn)}"
            f"{sekcia('Súkromní predajcovia znížili cenu', znizenia, riadok_zniz)}"
            f"{link}<p style='color:#aaa;font-size:12px'>Okresy {', '.join(OKRESY_EMAIL)}. Odhad ceny je orientačný – porovnáva cenu za m² s mediánom podobných aktuálnych ponúk.</p></div>")


def posli_email(predmet, html):
    host = os.environ.get("SMTP_HOST")
    user = os.environ.get("SMTP_USER")
    heslo = os.environ.get("SMTP_PASS")
    prijemcovia = [x.strip() for x in (os.environ.get("EMAIL_TO") or ",".join(CONFIG["email"]["prijemcovia"])).split(",") if x.strip()]
    OUT_DIR.mkdir(exist_ok=True)
    (OUT_DIR / "posledny_email.html").write_text(html, encoding="utf-8")
    if not (host and user and heslo):
        log("Email: SMTP nie je nastavené – náhľad uložený do vystup/posledny_email.html")
        return False
    port = int(os.environ.get("SMTP_PORT", "465"))
    od = os.environ.get("EMAIL_FROM") or user
    msg = MIMEMultipart("alternative")
    msg["Subject"] = predmet
    msg["From"] = f"Realitný skener <{od}>"
    msg["To"] = ", ".join(prijemcovia)
    msg.attach(MIMEText(html, "html", "utf-8"))
    try:
        if port == 465:
            with smtplib.SMTP_SSL(host, port, timeout=30) as s:
                s.login(user, heslo)
                s.sendmail(od, prijemcovia, msg.as_string())
        else:
            with smtplib.SMTP(host, port, timeout=30) as s:
                s.starttls()
                s.login(user, heslo)
                s.sendmail(od, prijemcovia, msg.as_string())
        log(f"Email odoslaný: {', '.join(prijemcovia)}")
        return True
    except Exception as e:  # noqa
        log(f"Email sa nepodarilo odoslať: {e}")
        return False


# ---------------------------------------------------------------- ARCHÍV (popis + fotky, ostanú aj po zmazaní inzerátu)

_ODTLACKY = {}   # inzerát → odtlačky fotiek (dHash) z tohto behu – na rozpoznanie už predávaného bytu (odtlacky.py, migrácia 146)


def _dhash(im):
    """64-bitový rozdielový odtlačok fotky (9×8 v odtieňoch sivej), v rozsahu bigint so znamienkom."""
    from PIL import Image
    g = im.convert("L").resize((9, 8), Image.LANCZOS)
    px = list(g.getdata())
    h = 0
    for r_ in range(8):
        for c in range(8):
            h = (h << 1) | (1 if px[r_ * 9 + c] > px[r_ * 9 + c + 1] else 0)
    return h - (1 << 64) if h >= (1 << 63) else h


def _fotka_b64(url, odtlacky=None):
    """Stiahne fotku, zmenší na max. 1000 px a vráti JPEG v base64 (alebo None). Do zoznamu odtlacky pridá jej odtlačok."""
    import base64, io
    try:
        r = SESSION.get(url, timeout=30)
        if r.status_code != 200 or len(r.content) < 2000:
            return None
        from PIL import Image
        im = Image.open(io.BytesIO(r.content)).convert("RGB")
        if odtlacky is not None and len(odtlacky) < 6:
            try:
                odtlacky.append(str(_dhash(im)))
            except Exception:  # noqa – odtlačok nie je nutný
                pass
        im.thumbnail((900, 900))
        buf = io.BytesIO()
        im.save(buf, "JPEG", quality=72, optimize=True)
        return base64.b64encode(buf.getvalue()).decode()
    except Exception:  # noqa
        return None


_TEL_MOBIL = re.compile(r"(?<![\d])(?:(?:\+|00)\s*421[\s/.-]*|0)\s*(9\d{2})[\s/.-]*(\d{3})[\s/.-]*(\d{3})(?![\d])")
_TEL_PEVNA = re.compile(r"(?<![\d])(?:(?:\+|00)\s*421[\s/.-]*|0)([2-5]\d)[\s/.-]*(\d{3})[\s.-]?(\d{2})[\s.-]?(\d{2})(?![\d])")


def najdi_telefon(text):
    """Telefónne čísla, ktoré predajca napísal do textu inzerátu (napr. „volajte 0905 123 456“)."""
    if not text:
        return None
    cisla = []
    for m in _TEL_MOBIL.finditer(text):
        c = f"0{m.group(1)} {m.group(2)} {m.group(3)}"
        if c not in cisla:
            cisla.append(c)
    for m in _TEL_PEVNA.finditer(text):
        c = f"0{m.group(1)}/{m.group(2)} {m.group(3)}{m.group(4)}"
        if c not in cisla:
            cisla.append(c)
    return ", ".join(cisla[:2]) or None


def archiv_bazos(url):
    h = get(url)
    if not h:
        return None
    s = BeautifulSoup(h, "html.parser")
    popis = s.select_one("div.popisdetail")
    pid = re.search(r"/inzerat/(\d+)/", url).group(1)
    cisla = sorted({int(n) for n in re.findall(r"https://www\.bazos\.sk/img/(\d+)/\d+/" + pid + r"\.jpg", h)})
    fotky = [f"https://www.bazos.sk/img/{n}/{pid[-3:]}/{pid}.jpg" for n in cisla]
    par = {}
    lv = s.select_one(".listadvlevo")
    if lv:
        t = lv.get_text("\n", strip=True).split("\n")
        for i, x in enumerate(t):
            if x.endswith(":") and i + 1 < len(t) and "zobraz" not in t[i + 1]:
                par[x.rstrip(":")] = t[i + 1]
    return {"popis": popis.get_text("\n", strip=True) if popis else None, "parametre": par, "fotky_portal": fotky}


def archiv_nehnutelnosti(inzerat_id):
    ad_id = inzerat_id.split(":", 1)[1]
    h = get(f"https://www.nehnutelnosti.sk/detail/{ad_id}/x")
    if not h:
        return None
    d = flight_data(h)
    dec = json.JSONDecoder()
    obj = None
    for m in re.finditer(r'\{"id":"' + re.escape(ad_id) + '"', d):
        try:
            o, _ = dec.raw_decode(d, m.start())
            if "parameters" in o and "media" in o:
                obj = o
                break
        except json.JSONDecodeError:
            continue
    if not obj:
        return None
    popis = obj.get("description") or ""
    ref = re.fullmatch(r"\$([0-9a-f]+)", popis)
    if ref:
        m = re.search(r"(?:^|\n)" + ref.group(1) + r":T([0-9a-f]+),", d)
        popis = d[m.end():].encode("utf-8")[:int(m.group(1), 16)].decode("utf-8", "ignore") if m else ""
    par = dict(obj.get("parameters") or {})
    par.pop("price", None)
    par["lokalita"] = (obj.get("location") or {}).get("name")
    adv = obj.get("advertiser") or {}
    par["predajca"] = adv.get("name")
    fotky = [f.get("mediumUrl") or f.get("largeUrl") for f in ((obj.get("media") or {}).get("photos") or [])]
    return {"popis": popis or None, "parametre": par, "fotky_portal": [f for f in fotky if f]}


def archiv_topreality(url, pid):
    h = get(url)
    if not h:
        return None
    s = BeautifulSoup(h, "html.parser")
    popis = s.select_one(".description")
    par = {"vlastnosti": [re.sub(r"\s+", " ", li.get_text(" ", strip=True)).replace(" m 2", " m²")
                          for li in s.select(".properties li")][:25]}
    cisla = sorted({int(n) for n in re.findall(r"/topfoto/t/\d+/" + pid + r"-(\d+)-\d+\.jpg", h)})
    fotky = [f"https://www.topreality.sk/topfoto/t/{pid[:3]}/{pid}-{n}-18.jpg" for n in cisla]
    return {"popis": popis.get_text("\n", strip=True) if popis else None, "parametre": par, "fotky_portal": fotky}


MAX_FOTIEK = 10   # toľko fotiek uloží archív (viac funkcia archiv neprijme)


def archivuj(plny, rychly=False, obnova=False):
    """Uloží celý popis, parametre, telefón z textu a fotky inzerátov, ktoré ešte nie sú v archíve
    (najprv súkromné a rozpracované). obnova=True: znova pozrie už uložené súkromné inzeráty
    (zmenený text, dopísaný telefón) – databáza nové údaje zlúči a staré znenie si nechá."""
    if not POUZI_DB:
        return
    if obnova:
        zoznam = _rpc("skener_na_obnovu", p_kluc=SKENER_KLUC, p_pocet=150) or []
    else:
        zoznam = _rpc("skener_na_archiv", p_kluc=SKENER_KLUC, p_pocet=150 if plny else 15 if rychly else 40) or []
    if not zoznam:
        return
    start, hotovo, fotiek = time.time(), 0, 0
    for z in zoznam:
        if time.time() - start > (10 if obnova else 20 if plny else 3 if rychly else 7) * 60:
            break
        try:
            if z["id"].startswith("bazos:"):
                a = archiv_bazos(z["url"])
            elif z["id"].startswith("un:"):
                a = archiv_nehnutelnosti(z["id"])
            elif z["id"].startswith("topreality:"):
                a = archiv_topreality(z["url"], z["id"].split(":", 1)[1])
            else:
                a = None
            if not a:
                continue
            telo = {"inzerat_id": z["id"], **a, "fotky": []}
            # telefón napísaný v texte inzerátu – pri všetkých (pomáha spoznať aj realitky, ktoré sa tvária ako súkromníci)
            tel = najdi_telefon((a.get("popis") or "") + "\n" + json.dumps(a.get("parametre") or {}, ensure_ascii=False))
            if tel:
                telo["telefon"] = tel
            if z.get("fotky"):
                odt = []
                for u in a["fotky_portal"][:MAX_FOTIEK]:
                    f = _fotka_b64(u, odt)
                    if f:
                        telo["fotky"].append(f)
                    time.sleep(0.3)
                if odt:
                    _ODTLACKY[z["id"]] = odt
            r = requests.post(f"{DB_URL}/functions/v1/archiv", json=telo, timeout=120,
                              headers={"apikey": DB_KEY, "Authorization": f"Bearer {DB_KEY}", "x-kluc": SKENER_KLUC})
            if r.status_code == 200:
                hotovo += 1
                fotiek += r.json().get("fotky", 0)
            else:
                log(f"  ! archív {z['id']}: {r.status_code} {r.text[:150]}")
        except Exception as e:  # noqa
            log(f"  ! archív {z['id']}: {e}")
    log(f"Archív{' – nočná obnova' if obnova else ''}: uložených {hotovo} inzerátov, {fotiek} fotiek")
    # odtlačky fotiek nových archívov → hneď sa prepočíta, či nejde o byt, ktorý sa už predával
    if _ODTLACKY:
        try:
            _rpc("skener_ulozit_odtlacky", p_kluc=SKENER_KLUC, p=[{"id": k, "h": v} for k, v in _ODTLACKY.items()])
            n = _rpc("skener_prepocitaj_predtym", p_kluc=SKENER_KLUC)
            log(f"Odtlačky fotiek: {len(_ODTLACKY)} inzerátov, už predávaný byt pri {n}")
        except Exception as ex:  # noqa – staršia databáza bez funkcie: nevadí
            log(f"! odtlačky fotiek: {str(ex)[:200]}")
        _ODTLACKY.clear()


# ---------------------------------------------------------------- upozornenia do mobilu (Web Push)

PUSH_KONTAKT = "https://app.realitnytypek.sk"


def _b64u(b):
    import base64
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def vapid_kluce():
    """Kľúče pre upozornenia. Ak ešte neexistujú, vytvorí ich (raz) a uloží do databázy."""
    if not POUZI_DB:
        return None
    k = _rpc("skener_vapid", p_kluc=SKENER_KLUC) or {}
    if k.get("public") and k.get("private"):
        return k
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    pk = ec.generate_private_key(ec.SECP256R1())
    priv = _b64u(pk.private_numbers().private_value.to_bytes(32, "big"))
    pub = _b64u(pk.public_key().public_bytes(serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint))
    log("Upozornenia: vytváram kľúče VAPID")
    return _rpc("skener_ulozit_vapid", p_kluc=SKENER_KLUC, p_public=pub, p_private=priv)


def text_push(i):
    typ = {"byt": "byt", "dom": "dom", "pozemok": "pozemok", "chata": "chata", "garaz": "garáž"}.get(i.get("typ"), "nehnuteľnosť")
    if i.get("typ") == "byt" and i.get("izby"):
        typ = f"{i['izby']}-izbový byt"
    kde = i.get("obec") or (f"okres {i['okres']}" if i.get("okres") else "")
    cena = f"{int(i['cena']):,} €".replace(",", " ") if i.get("cena") else "cena neuvedená"
    return {"title": f"🔎 Nový súkromný inzerát – {typ}" + (f", {kde}" if kde else ""),
            "body": f"{i.get('nazov') or ''}\n{cena} · {PORTAL_NAZOV.get(i.get('portal'), '')}".strip(),
            "url": f"./#inzeraty/{i['id']}", "tag": i["id"]}


def text_push_obnoveny(i):
    """🔁 Znova zverejnený súkromný inzerát – 3-izbový byt, Spišská Nová Ves / 149 000 € (pôvodne 159 000 €, −6 %) · Bazoš"""
    t = text_push(i)
    t["title"] = t["title"].replace("🔎 Nový súkromný inzerát", "🔁 Znova zverejnený súkromný inzerát")
    hist = [h for h in (i.get("historia_cien") or []) if h and len(h) > 1 and h[1]]
    cena = i.get("cena")
    eur = lambda x: f"{int(x):,} €".replace(",", " ")  # noqa: E731
    if cena:
        c = eur(cena)
        prva = hist[0][1] if hist else None
        if prva and prva > cena:
            c += f" (pôvodne {eur(prva)}, −{round((prva - cena) * 100 / prva)} %)"
        elif prva and prva < cena:
            c += f" (pôvodne {eur(prva)})"
    else:
        c = "cena neuvedená"
    t["body"] = f"{i.get('nazov') or ''}\n{c} · {PORTAL_NAZOV.get(i.get('portal'), '')}".strip()
    t["tag"] = "obnova:" + i["id"]
    return t


def posli_push_obnovene(ids):
    if not POUZI_DB or not ids:
        return
    k = vapid_kluce()
    if not k or not k.get("private"):
        return
    ciele = _rpc("skener_push_ciele_obnovene", p_kluc=SKENER_KLUC, p_ids=ids) or []
    ok, zrusit, poslane = [], [], 0
    for c in ciele:
        o, z = _posli_odberom(c.get("odbery") or [], text_push_obnoveny(c["inzerat"]), k["private"])
        ok += o; zrusit += z; poslane += len(o)
    if ciele:
        _rpc("skener_push_vysledok", p_kluc=SKENER_KLUC, p_ok=sorted(set(ok)), p_zrusit=sorted(set(zrusit)))
        log(f"Upozornenia na znova zverejnené: odoslané {poslane}")


PORTAL_NAZOV = {"bazos": "Bazoš", "nehnutelnosti": "Nehnuteľnosti.sk", "reality": "Reality.sk", "topreality": "TopReality.sk"}


def posli_push(ids):
    if not POUZI_DB:
        return
    k = vapid_kluce()
    if not ids or not k or not k.get("private"):
        return
    ciele = _rpc("skener_push_ciele", p_kluc=SKENER_KLUC, p_ids=ids) or []
    if not ciele:
        return
    ok, zrusit, poslane = [], [], 0
    for c in ciele:
        o, z = _posli_odberom(c.get("odbery") or [], text_push(c["inzerat"]), k["private"])
        ok += o; zrusit += z; poslane += len(o)
    _rpc("skener_push_vysledok", p_kluc=SKENER_KLUC, p_ok=sorted(set(ok)), p_zrusit=sorted(set(zrusit)))
    log(f"Upozornenia do mobilu: odoslané {poslane}" + (f", zrušené odbery {len(set(zrusit))}" if zrusit else ""))


def _posli_odberom(odbery, sprava, privatny, ttl=6 * 3600):
    """pošle jednu správu na zoznam telefónov; vráti (úspešné id, zrušené id)"""
    from pywebpush import WebPushException, webpush
    data = json.dumps(sprava, ensure_ascii=False)
    ok, zrusit = [], []
    for o in odbery:
        try:
            webpush({"endpoint": o["endpoint"], "keys": {"p256dh": o["p256dh"], "auth": o["auth"]}}, data,
                    vapid_private_key=privatny, vapid_claims={"sub": PUSH_KONTAKT}, ttl=ttl, timeout=15)
            ok.append(o["id"])
        except WebPushException as e:
            kod = getattr(e.response, "status_code", None)
            if kod in (404, 410):
                zrusit.append(o["id"])   # telefón odber zrušil
            else:
                log(f"  ! upozornenie neodoslané ({kod}): {str(e)[:120]}")
        except Exception as e:  # noqa
            log(f"  ! upozornenie neodoslané: {str(e)[:120]}")
    return ok, zrusit


# ---------------------------------------------------------------- strážca: upozornenie adminovi, keď skener zlyháva

def _miestny_cas(iso):
    try:
        return datetime.fromisoformat(str(iso).replace("Z", "+00:00")).astimezone(ZoneInfo("Europe/Bratislava")).strftime("%-d.%-m. %H:%M")
    except Exception:  # noqa
        return ""


def chyba_z_logu(subor):
    """posledná zmysluplná chyba z výpisu zlyhanej kontroly"""
    try:
        riadky = [r.strip() for r in Path(subor).read_text(encoding="utf-8", errors="replace").splitlines() if r.strip()]
    except OSError:
        riadky = []
    for r in reversed(riadky):
        if re.match(r"^[A-Za-z_.]*(Error|Exception)\b", r) or r.startswith(("! ", "Traceback")):
            return r[:400]
    return "Kontrola sa nedokončila (trvala príliš dlho alebo ju GitHub zastavil)." if riadky else "Kontrola sa nespustila."


def strazca_zlyhanie(subor):
    chyba = chyba_z_logu(subor)
    log(f"Strážca: zlyhaná kontrola – {chyba}")
    r = _rpc("skener_zlyhanie", p_kluc=SKENER_KLUC, p_chyba=chyba) or {}
    log(f"Strážca: zlyhaní po sebe {r.get('zlyhania')}")
    if not r.get("upozornit"):
        return
    k = vapid_kluce()
    if not r.get("odbery") or not k or not k.get("private"):
        log("Strážca: admin nemá zapnuté upozornenia do mobilu – porucha je len v aplikácii.")
        return
    od = _miestny_cas(r.get("od"))
    ok, zrusit = _posli_odberom(r["odbery"], {
        "title": "⚠️ Skener nefunguje",
        "body": f"Posledné {r['zlyhania']} kontroly zlyhali" + (f" (od {od})" if od else "") + ". Nové inzeráty sa teraz neukladajú.\n" + (r.get("chyba") or "")[:180],
        "url": "./#inzeraty", "tag": "skener-porucha"}, k["private"], ttl=3 * 3600)
    _rpc("skener_push_vysledok", p_kluc=SKENER_KLUC, p_ok=ok, p_zrusit=zrusit)
    log(f"Strážca: upozornenie adminovi odoslané {len(ok)}×")


def strazca_uspech():
    r = _rpc("skener_uspech", p_kluc=SKENER_KLUC) or {}
    if not r.get("obnovene") or not r.get("odbery"):
        return
    k = vapid_kluce()
    if not k or not k.get("private"):
        return
    od = _miestny_cas(r.get("od"))
    ok, zrusit = _posli_odberom(r["odbery"], {
        "title": "✅ Skener opäť funguje",
        "body": "Kontrola portálov prebehla v poriadku" + (f" (porucha od {od})" if od else "") + ".",
        "url": "./#inzeraty", "tag": "skener-porucha"}, k["private"], ttl=3 * 3600)
    _rpc("skener_push_vysledok", p_kluc=SKENER_KLUC, p_ok=ok, p_zrusit=zrusit)
    log(f"Strážca: správa „skener opäť funguje“ odoslaná {len(ok)}×")


# ---------------------------------------------------------------- hlavný beh

def main():
    args = set(sys.argv[1:])
    if "--zlyhanie" in args:   # krok „Strážca“ po zlyhanej kontrole: python skener.py --zlyhanie beh.log
        if POUZI_DB:
            strazca_zlyhanie(sys.argv[sys.argv.index("--zlyhanie") + 1] if len(sys.argv) > sys.argv.index("--zlyhanie") + 1 else "beh.log")
        return
    stav = nacitaj_stav()
    inzeraty = stav["inzeraty"]
    meta = stav["meta"]
    prvy_beh = not inzeraty
    posledny_plny = meta.get("posledny_plny")
    # záložný beh z plánovača GitHubu: ak Supabase spúšťa skener načas, netreba nič robiť
    if "--zaloha" in args and meta.get("posledna_kontrola"):
        pred = NOW - datetime.fromisoformat(meta["posledna_kontrola"])
        if pred < timedelta(minutes=25):
            log(f"Záložný beh: posledná kontrola pred {int(pred.total_seconds() // 60)} min – netreba.")
            return
    # nočná plná kontrola, ktorú GitHub spustil neskoro (stáva sa aj o 7 h): cez deň by 30 – 40 min blokovala bežné
    # kontroly – preskočí sa (dobehne ďalšiu noc, prípadne ráno)
    if "--nocny" in args and 6 <= NOW.astimezone(ZoneInfo("Europe/Bratislava")).hour:
        log("Nočná plná kontrola prišla neskoro – cez deň ju preskakujem.")
        return
    if POUZI_DB:
        try:
            _rpc("skener_beh_zacal", p_kluc=SKENER_KLUC)   # strážca počas dlhého behu nehlási výpadok
        except Exception as e:  # noqa – nevadí, len upozornenie
            log(f"! začiatok behu: {e}")
    # rýchla kontrola (každých 10 min): prvá strana výsledkov; Bazoš len kategórie, kde radar videl nový inzerát
    rychly = "--rychly" in args and not prvy_beh
    radar = {}
    if POUZI_DB:
        try:
            radar = _rpc("skener_radar", p_kluc=SKENER_KLUC) or {}
        except Exception as e:  # noqa – radar je doplnok, skener beží aj bez neho
            log(f"! radar: {e}")
    if rychly and radar.get("zdravy"):
        bazos_typy = [t for t in (radar.get("kategorie") or []) if t in TYPY]
        log(f"Radar Bazoša beží – Bazoš: {', '.join(bazos_typy) or 'nič nové'}")
    else:
        bazos_typy = None  # všetky kategórie
    if POUZI_DB:
        try:
            vapid_kluce()   # aby si makléri mohli zapnúť upozornenia hneď
        except Exception as e:  # noqa
            log(f"! kľúče upozornení: {e}")
    if radar.get("chyba") or (radar.get("pauza_do") and datetime.fromisoformat(radar["pauza_do"]) > NOW):
        log(f"! radar: {radar.get('chyba') or 'pauza'}")
    # plná kontrola v noci (plánovač GitHubu 2:17) – ak tá vypadne, dobehne ráno (prvý beh po 6:00); cez deň a večer
    # by dlhý beh (30 – 40 min) blokoval bežné kontroly a strážca by hlásil výpadok
    vek_plny = NOW - datetime.fromisoformat(posledny_plny) if posledny_plny else None
    rano = NOW.astimezone(ZoneInfo("Europe/Bratislava")).hour < 9
    plny = not rychly and ("--plny" in args or prvy_beh or vek_plny is None
                           or (rano and vek_plny > timedelta(hours=12)) or vek_plny > timedelta(hours=44))
    max_stran = 1 if rychly else int(CONFIG.get("stranok_pri_beznej_kontrole", 3))
    for host, do in (meta.get("pauza_portalov") or {}).items():
        try:
            if datetime.fromisoformat(do) > NOW:
                PAUZA_PORTALU[host] = datetime.fromisoformat(do)
                log(f"{host} je ešte v pauze do {do} – vynechávam ho")
        except (TypeError, ValueError):
            pass
    portaly = set(CONFIG["portaly"])
    # sledované okresy: z config.json + okresy kancelárií a zákazníkov zo Správy zákazníkov (názvy sa do výpisu
    # nepíšu – výpis behu na GitHube je verejný)
    if POUZI_DB:
        try:
            z_db = [o for o in (_rpc("skener_okresy", p_kluc=SKENER_KLUC) or []) if o in OKRESY_SR and o not in OKRESY]
            OKRESY.extend(sorted(z_db, key=lambda o: OKRESY_SR[o]["kod"]))
        except Exception as e:  # noqa – bez zoznamu z databázy beží skener aspoň s okresmi z config.json
            log(f"! okresy z databázy: {str(e)[:200]}")
    # portál + okres, z ktorého ešte nemáme žiadny aktívny inzerát (nový okres): prejde sa celý a jeho inzeráty
    # sa uložia bez upozornení – inak by makléri dostali stovky starých inzerátov ako nové
    aktivne_po = {(p, z.get("okres")) for z in inzeraty.values() if z.get("aktivny") for p in (z.get("portaly") or [z.get("portal")])}
    zaklad = set() if prvy_beh else {(p, o) for o in OKRESY for p in portaly if (p, o) not in aktivne_po}
    nove_okresy = {o for p, o in zaklad}
    log(f"Skener štart {NOW_ISO} | {'PLNÝ' if plny else 'rýchly' if rychly else 'bežný'} beh | v databáze {len(inzeraty)} inzerátov"
        f" | sledovaných okresov {len(OKRESY)}" + (f", prvé načítanie {len(nove_okresy)}" if nove_okresy else ""))

    najdene = []
    chyby = []
    zlyhane = set()   # portály, ktoré sa v tomto behu nepodarilo prečítať – ich inzeráty sa nesmú označiť ako zmiznuté
    kriticke = []     # portál vrátil inzeráty, ale ani jeden sa nedal spracovať (zmenený vzhľad stránky) – beh skončí chybou

    def kontrola_spracovania(nazov, portal, surove, spracovanych):
        v_okresoch = sum(1 for r in surove if (r.get("_okres") or r.get("okres")) in OKRESY)
        if v_okresoch >= 20 and spracovanych == 0:
            sprava = f"{nazov}: stiahnutých {v_okresoch} inzerátov, ale ani jeden sa nepodarilo spracovať – portál asi zmenil vzhľad stránky"
            chyby.append(sprava)
            zlyhane.add(portal)
            kriticke.append(sprava)
            log("! " + sprava)

    plne_pocty = dict(meta.get("plne_pocty") or {})   # koľko inzerátov vrátil portál pri poslednej plnej kontrole

    def bezpecne(nazov, fn, portal=None):
        try:
            v = fn()
            if portal and not v:
                if any(portal in h for h in PAUZA_PORTALU):
                    raise RuntimeError("portál je nedostupný (neprijíma spojenie) – skener ho skúsi znova o 30 minút")
                raise RuntimeError("portál nevrátil žiadne inzeráty (zmenil sa vzhľad stránky?)")
            if portal and plny and not (portal == "bazos" and bazos_typy is not None):
                pred = plne_pocty.get(portal)
                if pred and len(v) < 0.85 * pred:
                    # portál vrátil citeľne menej než minule – asi neúplné stránky; zmiznuté sa dnes nevyhodnocujú
                    zlyhane.add(portal)
                    chyby.append(f"{nazov} vrátil len {len(v)} inzerátov (minule {pred}) – zmiznuté inzeráty sa vyhodnotia pri ďalšej kontrole")
                    log(f"! {nazov}: len {len(v)} inzerátov (minule {pred}) – zmiznuté inzeráty z neho dnes nevyhodnocujem")
                    plne_pocty[portal] = round(pred * 0.9)   # ak sa ponuka naozaj zmenšila, o pár nocí sa porovnanie prispôsobí
                else:
                    plne_pocty[portal] = len(v)
            return v
        except Exception as e:  # noqa – jeden pokazený portál nesmie zastaviť ostatné
            chyby.append(f"{nazov}: {e}")
            log(f"! {nazov} zlyhal: {e}")
            if portal:
                zlyhane.add(portal)
            return []

    for portal, nazov, skenuj, norm in (("nehnutelnosti", "Nehnuteľnosti.sk", skenuj_nehnutelnosti, norm_nehn),
                                        ("reality", "Reality.sk", skenuj_reality, norm_reality),
                                        ("topreality", "TopReality.sk", skenuj_topreality, norm_topreality)):
        if portal not in portaly:
            continue
        surove_p = bezpecne(nazov, lambda: skenuj(plny, max_stran, zaklad), portal)
        pred = len(najdene)
        for r in surove_p:
            z = norm(r)
            if z:
                najdene.append(z)
        kontrola_spracovania(nazov, portal, surove_p, len(najdene) - pred)
    if "bazos" in portaly and (bazos_typy != [] or set(OKRESY) - RADAR_OKRESY or any(p == "bazos" for p, _ in zaklad)
                               or CONFIG.get("bazos_celoslovensky")):
        zname_bazos = frozenset(k.split(":", 1)[1] for k in inzeraty if k.startswith("bazos:"))
        surove = bezpecne("Bazoš", lambda: skenuj_bazos(plny, max_stran, zname_bazos, bazos_typy,
                                                       frozenset(o for p, o in zaklad if p == "bazos"),
                                                       meta.setdefault("bazos_sk", {})), "bazos")
        if surove and POUZI_DB:
            try:
                _rpc("skener_radar_vybavene", p_kluc=SKENER_KLUC, p_kategorie=[BAZOS_KAT[t] for t in (bazos_typy or TYPY)], p_od=NOW_ISO)
            except Exception as e:  # noqa
                log(f"! radar: {e}")
        # koľko RÔZNYCH nehnuteľností predajca ponúka – súkromník, ktorý ten istý byt zverejní znova
        # (alebo v dvoch kategóriách), nesmie vyzerať ako realitka s viacerými inzerátmi
        nehn_predajcu = {}
        for r in surove:
            if r.get("uzivatel_id"):
                cena = cena_z_textu(r.get("cena_txt"))
                kluc = ("c", cena) if cena else ("n", " ".join(sorted(slova_nazvu(r.get("nazov")))))
                nehn_predajcu.setdefault(r["uzivatel_id"], set()).add(kluc)
        pocty = {k: len(v) for k, v in nehn_predajcu.items()}
        # koľko inzerátov má predajca, vieme presne len z plnej kontroly – pri kratších kontrolách použijeme zapamätaný počet
        meta.pop("bazos_pocty", None)   # staršie počty rátali aj opakované zverejnenie toho istého bytu
        if plny and surove:
            meta["bazos_pocty_nehn"] = {k: v for k, v in pocty.items() if v >= 2}
        else:
            for k, v in (meta.get("bazos_pocty_nehn") or {}).items():
                pocty[k] = max(pocty.get(k, 0), v)
        # celý popis stiahneme len pri nových inzerátoch zo sledovaných okresov
        detailov = detailov_prve = 0
        prve_bazos = {o for p, o in zaklad if p == "bazos"}
        pred = len(najdene)
        for r in surove:
            if r["okres"] not in OKRESY:
                continue
            existujuci = inzeraty.get(f"bazos:{r['pid']}")
            if existujuci and existujuci.get("popis"):
                r["popis_plny"] = existujuci["popis"]
            elif detailov < 700 and (r["okres"] not in prve_bazos or detailov_prve < BAZOS_DETAILOV_PRVE):
                d = bezpecne("Bazoš detail", lambda: bazos_detail(r["url"]))
                detailov += 1
                detailov_prve += r["okres"] in prve_bazos
                if d:
                    r["popis_plny"] = d
            z = norm_bazos(r, pocty)
            if z:
                najdene.append(z)
        log(f"Bazoš: stiahnutých detailov {detailov}")
        kontrola_spracovania("Bazoš", "bazos", surove, len(najdene) - pred)

    # --- zlúčenie do databázy
    nove, znizenia = [], []
    zakladne = set()   # nové inzeráty z prvého načítania okresu – bez upozornení a e-mailu
    videne_teraz = set()
    for z in najdene:
        zid = z["id"]
        if zid in videne_teraz:
            # rovnaký inzerát na Nehnuteľnosti.sk aj Reality.sk
            e = inzeraty[zid]
            for p in z["portaly"]:
                if p not in e["portaly"]:
                    e["portaly"].append(p)
            continue
        videne_teraz.add(zid)
        e = inzeraty.get(zid)
        if e is None:
            z.update({"prvy_krat": NOW_ISO, "naposledy": NOW_ISO, "historia_cien": [[NOW_ISO[:10], z["cena"]]] if z["cena"] else [],
                      "aktivny": True, "duplikat_z": None})
            inzeraty[zid] = z
            nove.append(z)
            if (z["portal"], z["okres"]) in zaklad:
                zakladne.add(zid)
        else:
            stara_cena = e.get("cena")
            ponechaj = {k: e[k] for k in ("prvy_krat", "historia_cien", "portaly") if k in e}
            # Reality.sk má menej údajov než Nehnuteľnosti.sk – neprepisuj lepšie údaje horšími
            if z["portal"] == "reality" and e.get("portal") == "nehnutelnosti":
                if "reality" not in e["portaly"]:
                    e["portaly"].append("reality")
                e["naposledy"], e["aktivny"] = obnov_naposledy(e), True
                continue
            for k, v in z.items():
                if v not in (None, "", []) or k in ("cena", "cena_m2"):
                    e[k] = v
            e.update(ponechaj)
            for p in z["portaly"]:
                if p not in e["portaly"]:
                    e["portaly"].append(p)
            e["naposledy"], e["aktivny"] = obnov_naposledy(e), True
            if z["cena"] and z["cena"] != stara_cena:
                e.setdefault("historia_cien", []).append([NOW_ISO[:10], z["cena"]])
                if stara_cena and z["cena"] < stara_cena:
                    znizenia.append(e)

    # --- zmiznuté inzeráty (vyhodnocuje sa len po plnom behu)
    if plny:
        hranica = NOW - timedelta(days=int(CONFIG.get("dni_kym_inzerat_zmizne", 3)))
        for e in inzeraty.values():
            if set(e.get("portaly") or [e.get("portal")]) & zlyhane:
                continue
            if datetime.fromisoformat(e["naposledy"]) < hranica:
                e["aktivny"] = False

    # --- duplicity medzi portálmi (rovnaký typ, okres, cena a plocha)
    # inzeráty, s ktorými makléri pracujú (prevzaté, hovor, SMS, email) – tie sa nikdy nezlúčia do iného, inak by karta zmizla
    pracovane = set()
    if POUZI_DB:
        try:
            pracovane = set(_rpc("skener_pracovane", p_kluc=SKENER_KLUC) or [])
        except Exception as ex:  # noqa – staršia databáza bez funkcie: zlúčime ako doteraz
            log(f"! zoznam prevzatých inzerátov: {ex}")
    podla_kluca = {}
    podla_typu = {}   # (typ, okres) → zoznam pôvodných – na porovnanie, keď na jednom portáli chýba cena
    skupiny = {}
    for e in inzeraty.values():
        e["dalsie_odkazy"] = []
        # súkromník a realitka s tým istým bytom sa spájajú (samostatné karty s odkazom na seba boli vypnuté 17. 11. 2026:
        # takmer všetky „súkromné“ strany boli realitky, ktoré portál neoznačil); stĺpec v databáze ostáva prázdny
        e["suvisiace"] = []
        # „RK“ prenesené z duplikátu sa vyhodnocuje pri každej kontrole znova (nesmie sa „prilepiť“)
        if e.get("predajca_typ") == "rk" and " inzeruje RK (" in (e.get("predajca_dovod") or ""):
            e["predajca_typ"], e["predajca_dovod"] = "asi_sukromny", "bez znakov realitky"
    for e in sorted(inzeraty.values(), key=lambda x: x["prvy_krat"]):
        if not e.get("aktivny"):
            continue
        k = kluc_duplicity(e)
        e["duplikat_z"] = None
        zhody = [x for x in podla_kluca.get(k, []) if je_duplikat(x, e)] if k else []
        povodny = zhody[0] if zhody else None
        if not povodny:
            # na jednom portáli chýba cena – spojíme, len ak sa hodí presne jeden inzerát (inak nevieme, ktorý to je)
            kandidati = [x for x in podla_typu.get((e["typ"], e["okres"]), [])
                         if bool(x.get("cena")) != bool(e.get("cena")) and je_duplikat_bez_ceny(x, e)]
            povodny = kandidati[0] if len(kandidati) == 1 else None
        if povodny and e["id"] in pracovane:
            povodny = None   # maklér s ním pracuje – ostane samostatná karta
        if povodny:
            e["duplikat_z"] = povodny["id"]
            for p in e["portaly"]:
                if p not in povodny["portaly"]:
                    povodny["portaly"].append(p)
            if [e["portal"], e["url"]] not in povodny.setdefault("dalsie_odkazy", []):
                povodny["dalsie_odkazy"].append([e["portal"], e["url"]])
            skupiny.setdefault(povodny["id"], []).append(e)
        else:
            if k:
                podla_kluca.setdefault(k, []).append(e)
            podla_typu.setdefault((e["typ"], e["okres"]), []).append(e)
    # typ predajcu za celú skupinu: jasná realitka (portál, meno, text) > jasný súkromník > slabé znaky
    nove_id = {z["id"] for z in nove if z["id"] not in zakladne}
    obnovene = []   # byty, ktoré predajca zverejnil znova (alebo pridal na ďalší portál) aspoň 3 dni po prvom zverejnení
    for pid, cleny in skupiny.items():
        povodny = inzeraty[pid]
        # ten istý predajca dal byt na ten istý portál znova (starý inzerát zvyčajne zmazal) → karta otvára najnovší
        znova = [c for c in cleny if c["portal"] == povodny["portal"] and c.get("predajca") == povodny.get("predajca")
                 and c.get("url") and c["prvy_krat"] > povodny["prvy_krat"]]
        if znova:
            najnovsi = max(znova, key=lambda c: c["prvy_krat"])
            povodny["dalsie_odkazy"] = [o for o in povodny["dalsie_odkazy"] if o[1] != najnovsi["url"]]
            povodny["url"] = najnovsi["url"]
            povodny["publikovane"] = najnovsi.get("publikovane") or povodny.get("publikovane")
        silne_rk = next((c for c in cleny if c is not povodny and je_silne_rk(c)), None)
        if silne_rk and not je_silne_rk(povodny):
            povodny["predajca_typ"], povodny["predajca_dovod"] = "rk", f"na {silne_rk['portal']} inzeruje RK ({silne_rk.get('predajca') or ''})"
            povodny["predajca"] = povodny.get("predajca") or silne_rk.get("predajca")
        elif not silne_rk and not je_silne_rk(povodny) and povodny["predajca_typ"] != "sukromny":
            sukr = next((c for c in cleny if c["predajca_typ"] == "sukromny"), None)
            if sukr:
                povodny["predajca_typ"], povodny["predajca_dovod"] = "sukromny", f"na {sukr['portal']} – {sukr.get('predajca_dovod') or 'súkromná osoba'}"
        # súkromník zverejnil byt znova (alebo ho pridal na ďalší portál) aspoň 3 dni po prvom zverejnení
        if povodny["predajca_typ"] != "rk" and any(c["id"] in nove_id for c in cleny) and povodny["id"] not in nove_id \
                and datetime.fromisoformat(str(povodny["prvy_krat"])) < NOW - timedelta(days=3):
            povodny["obnovene"] = NOW_ISO
            obnovene.append(povodny)

    vyhodnot_ceny(inzeraty)

    # --- email
    ec = CONFIG["email"]
    if zakladne:
        log(f"Prvé načítanie okresu: {len(zakladne)} inzerátov uložených bez upozornení")
    nove_ok = [z for z in nove if not z.get("duplikat_z") and z["id"] not in zakladne]
    nove_email = [z for z in nove_ok if z["okres"] in OKRESY_EMAIL]
    nove_sukr = [z for z in nove_email if ec["posielat_sukromne"] and z["predajca_typ"] in ("sukromny", "asi_sukromny")]
    podhodn = [z for z in nove_email if z.get("podhodnotene") and (ec["posielat_podhodnotene_aj_od_rk"] or z["predajca_typ"] != "rk")
               and z not in nove_sukr]
    zniz = [z for z in znizenia if ec["posielat_znizenie_ceny_sukromnych"] and z["predajca_typ"] != "rk" and not z.get("duplikat_z")
            and z["okres"] in OKRESY_EMAIL]
    log(f"Nové: {len(nove)} (z toho súkromné {len(nove_sukr)}, podhodnotené {len(podhodn)}), zníženia cien súkromných: {len(zniz)}"
        + (f", znova zverejnené: {len(obnovene)}" if obnovene else ""))

    meta.update({
        "posledna_kontrola": NOW_ISO,
        "posledny_plny": NOW_ISO if plny else meta.get("posledny_plny"),
        "okresy": OKRESY_EMAIL,
        "pocet_aktivnych": sum(1 for z in inzeraty.values() if z.get("aktivny") and not z.get("duplikat_z")),
        "chyby": chyby + [f"{h} je nedostupný alebo obmedzil prístup – skener ho skúsi znova o {t.astimezone(ZoneInfo('Europe/Bratislava')).strftime('%H:%M')}"
                          for h, t in PAUZA_PORTALU.items() if t > datetime.now(timezone.utc)]
                 + ([f"Radar Bazoša: {radar['chyba']}"] if radar.get("chyba") else []),
        "pauza_portalov": {h: t.isoformat(timespec="seconds") for h, t in PAUZA_PORTALU.items() if t > datetime.now(timezone.utc)},
        "podhodnotene_o_percent": CONFIG["podhodnotene_o_percent"],
        "plne_pocty": plne_pocty,
    })
    if prvy_beh:
        meta["spusteny"] = NOW_ISO
    uloz_stav(stav)
    if POUZI_DB and not kriticke:
        try:
            strazca_uspech()
        except Exception as e:  # noqa
            log(f"! strážca: {e}")

    try:
        archivuj(plny, rychly)
    except Exception as e:  # noqa – archív nesmie zastaviť upozornenia
        log(f"! archív zlyhal: {e}")

    if not prvy_beh:
        try:
            posli_push([z["id"] for z in nove_ok if z["predajca_typ"] in ("sukromny", "asi_sukromny")])
        except Exception as e:  # noqa – upozornenia nesmú zastaviť skener
            log(f"! upozornenia do mobilu: {e}")
        try:
            posli_push_obnovene([z["id"] for z in obnovene if z["predajca_typ"] in ("sukromny", "asi_sukromny")])
        except Exception as e:  # noqa
            log(f"! upozornenia na znova zverejnené: {e}")

    if plny and not prvy_beh:
        try:
            archivuj(plny, obnova=True)   # v noci znova pozrieť súkromné inzeráty (zmenený text, dopísaný telefón)
        except Exception as e:  # noqa
            log(f"! nočná obnova archívu: {e}")

    if "--bez-emailu" in args:
        posli = False
    elif prvy_beh:
        posli = False
        log("Prvý beh – databáza naplnená, email sa neposiela (inak by prišli stovky starých inzerátov).")
    else:
        posli = bool(nove_sukr or podhodn or zniz)
    html = email_html(nove_sukr, podhodn, zniz, os.environ.get("DASHBOARD_URL", ""))
    if posli:
        casti = []
        if nove_sukr:
            casti.append(f"{len(nove_sukr)}× súkromný")
        if podhodn:
            casti.append(f"{len(podhodn)}× podhodnotené")
        if zniz:
            casti.append(f"{len(zniz)}× zníženie ceny")
        posli_email("Skener: " + ", ".join(casti), html)
    else:
        OUT_DIR.mkdir(exist_ok=True)
        (OUT_DIR / "posledny_email.html").write_text(html, encoding="utf-8")
    if kriticke:
        # inzeráty z ostatných portálov sú uložené; zlyhaný beh spustí strážcu (po 2. zlyhaní upozornenie adminovi)
        raise SystemExit("! " + kriticke[0])
    log("Hotovo.")


if __name__ == "__main__":
    main()
