#!/usr/bin/env python3
# mediastack-search: Such-Wrapper zwischen den Arrs (Radarr, Sonarr, Lidarr, Whisparr) und Prowlarr.
#
#   Radarr/Sonarr/Lidarr/Whisparr ──► mediastack-search ──► Prowlarr ──► Indexer
#
# - Spricht NUR mit Prowlarr (und lesend mit den Arrs/Seerr). Die Indexer sehen weiter nur Prowlarr.
#   Redirects (NZB-Download) werden nicht selbst verfolgt, sondern an die App zurückgegeben.
# - Indexer-Stufen: Stufe 1 wird immer zuerst gefragt (und bekommt als einzige RSS). Stufe 2/3 nur,
#   wenn die Stufe davor nichts liefert. Wiederholte Suchen und Suchen ohne Grab eskalieren an alle.
# - Deutsche Titel/Umlaute (Radarr/Sonarr/Lidarr): Umlaut-Varianten bei Textsuchen, deutsch benannte
#   Releases bekommen den Titel, den die App kennt (Titel aus der App und deutsch aus TMDB via Seerr).
# - Whisparr: ordnet den Suchtext dem Film/der Szene zu, bewertet Treffer, bessere Suchbegriffe,
#   benennt sicher passende Releases um ("Load.Sharing.4.XXX" -> "Load Sharing 04 (2026) XXX"), lernt.
import base64, hmac, html, json, os, re, signal, threading, time, unicodedata, urllib.error, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from xml.sax.saxutils import escape as xml_escape

PROWLARR = os.environ.get("PROWLARR_URL", "http://prowlarr:9696").rstrip("/")
WHISPARR = os.environ.get("WHISPARR_URL", "http://whisparr:6969").rstrip("/")
DATA = os.environ.get("DATA_DIR", "/data")
PORT = int(os.environ.get("PORT", "8080"))
EXTRA_MAX = 2                 # höchstens so viele Zusatzsuchen je Anfrage
NEG_TTL = 6 * 3600            # erfolglose Suchbegriffe so lange nicht wiederholen
LIB_TTL = 300                 # Whisparr-Bibliothek so lange zwischenspeichern
TIMEOUT = 90
STATE = os.path.join(DATA, "state.json")


def read_file(env):
    p = os.environ.get(env, "")
    try:
        with open(p) as f:
            return f.read().strip()
    except OSError:
        return ""


WHISPARR_KEY = read_file("WHISPARR_KEY_FILE")
ADMIN_USER = os.environ.get("ADMIN_USER", "")
ADMIN_PASS = read_file("ADMIN_PASS_FILE")


def log(*a):
    print(time.strftime("%Y-%m-%d %H:%M:%S"), *a, flush=True)


# ---- Text ------------------------------------------------------------------------------------
YEAR = re.compile(r"^(19[5-9]\d|20[0-4]\d)$")
STOP = {"the", "a", "an", "and", "of"}


def ntok(s):
    """Wörter für Vergleiche: klein, ohne Akzente/Satzzeichen, Zahlen ohne führende Nullen."""
    s = unicodedata.normalize("NFKD", str(s or "")).encode("ascii", "ignore").decode().lower()
    s = s.replace("&", " and ").replace("'", "")
    out = []
    for t in re.split(r"[^a-z0-9]+", s):
        if not t:
            continue
        out.append((t.lstrip("0") or "0") if t.isdigit() else t)
    return out


def core(tokens):
    return [t for t in tokens if t not in STOP]


def joined(tokens):
    return "".join(core(tokens))


def strip_years(tokens):
    while tokens and YEAR.match(tokens[-1]):
        tokens = tokens[:-1]
    return tokens


# ---- Whisparr-Bibliothek ----------------------------------------------------------------------
lib_lock = threading.Lock()
lib = {"t": 0, "by_key": {}, "all": []}


def whisparr_get(path):
    req = urllib.request.Request(WHISPARR + path, headers={"X-Api-Key": WHISPARR_KEY, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode(errors="replace") or "null")


def movie_info(m):
    title = m.get("title") or ""
    rd = str(m.get("releaseDate") or m.get("digitalRelease") or m.get("physicalRelease") or "")[:10]
    studio = m.get("studioTitle") or ""
    if not studio and isinstance(m.get("studio"), dict):
        studio = m["studio"].get("title") or ""
    elif not studio and isinstance(m.get("studio"), str):
        studio = m["studio"]
    alts = []
    for a in m.get("alternateTitles") or []:
        t = a.get("title") if isinstance(a, dict) else a
        if t and t.lower() != title.lower() and t not in alts:
            alts.append(t)
    kind = str(m.get("itemType") or "movie").lower()
    return {"id": m.get("id"), "title": title, "year": m.get("year") or 0, "studio": studio or "",
            "date": rd if re.match(r"\d{4}-\d{2}-\d{2}$", rd) else "", "alts": alts[:3],
            "scene": kind == "scene", "wanted": bool(m.get("monitored")) and not m.get("hasFile")}


def library():
    with lib_lock:
        if time.time() - lib["t"] < LIB_TTL:
            return lib
    try:
        ms = whisparr_get("/api/v3/movie") or []
    except Exception as e:
        log("Whisparr nicht lesbar:", e)
        with lib_lock:
            lib["t"] = time.time() - LIB_TTL + 30          # in 30 s erneut versuchen
            return lib
    by_key, allm = {}, []
    for m in ms:
        mi = movie_info(m)
        if not mi["title"]:
            continue
        allm.append(mi)
        keys = {joined(ntok(mi["title"]))} | {joined(ntok(a)) for a in mi["alts"]}
        if mi["scene"] and mi["studio"] and mi["date"]:
            keys.add(joined(ntok(mi["studio"])) + joined(ntok(mi["date"])))
        for k in keys:
            if k:
                by_key.setdefault(k, []).append(mi)
    with lib_lock:
        lib.update(t=time.time(), by_key=by_key, all=allm)
        return lib


def identify(q):
    """Welcher Whisparr-Eintrag steckt hinter diesem Suchtext?"""
    toks = strip_years(ntok(q))
    if not toks:
        return None
    L = library()
    hits = L["by_key"].get(joined(toks)) or []
    if not hits:                                   # unscharf: fast gleiche Wörter
        qs = set(core(toks))
        best, bs = None, 0.0
        for mi in L["all"]:
            ts = set(core(strip_years(ntok(mi["title"]))))
            if not ts:
                continue
            s = len(qs & ts) / len(qs | ts)
            if s > bs:
                best, bs = mi, s
        hits = [best] if best and bs >= 0.85 else []
    if not hits:
        return None
    hits.sort(key=lambda m: (not m["wanted"],))
    return hits[0]


# ---- Releases bewerten ------------------------------------------------------------------------
def raw_tokens(title):
    """Release-Titel in Rohwörter (für die Umbenennung) mit ihren Vergleichsformen."""
    raws = [t for t in re.split(r"[\s._]+", title) if t]
    flat = []                                       # (vergleichswort, index_rohwort)
    for i, r in enumerate(raws):
        for t in ntok(r):
            flat.append((t, i))
    return raws, flat


def find_seq(flat, seq, max_start=5):
    n = len(seq)
    for s in range(0, min(max_start, len(flat) - n) + 1):
        if [f[0] for f in flat[s:s + n]] == seq:
            return s
    return -1


def release_date(flat):
    """Datum im Release (yy.mm.dd / yyyy.mm.dd) als (yyyy, m, d) oder None."""
    w = [f[0] for f in flat]
    for i in range(len(w) - 2):
        a, b, c = w[i], w[i + 1], w[i + 2]
        if a.isdigit() and b.isdigit() and c.isdigit() and 1 <= int(b) <= 12 and 1 <= int(c) <= 31:
            if len(a) == 4 and YEAR.match(a):
                return (int(a), int(b), int(c)), i
            if len(a) <= 2:
                return (2000 + int(a), int(b), int(c)), i
    return None, -1


def check(mi, title):
    """(sicher passend?, neuer Titel oder None)"""
    raws, flat = raw_tokens(title)
    if not flat:
        return False, None
    if mi["scene"] and mi["studio"] and mi["date"]:
        st = joined(ntok(mi["studio"]))
        y, mo, d = (int(x) for x in mi["date"].split("-"))
        dt, di = release_date(flat)
        if dt != (y, mo, d):
            return False, None
        head = "".join(f[0] for f in flat[:di])
        if not head.endswith(st) and st not in head:
            return False, None
        rest_i = flat[di + 2][1] + 1
        new = "%s.%02d.%02d.%02d.%s" % (re.sub(r"[^A-Za-z0-9]", "", mi["studio"]), y % 100, mo, d, ".".join(raws[rest_i:]))
        return True, new.rstrip(".")
    for cand in [mi["title"]] + mi["alts"]:
        seq = core(strip_years(ntok(cand)))
        if not seq:
            continue
        wl = [(t, i) for t, i in flat if t not in STOP]
        s = find_seq(wl, seq)
        if s < 0:
            continue
        e = s + len(seq)                             # erstes Wort nach dem Titel
        nxt = wl[e][0] if e < len(wl) else ""
        if nxt.isdigit() and not YEAR.match(nxt) and len(nxt) <= 3:
            return False, None                       # "Titel 2" statt "Titel" -> anderer Teil
        years = [int(t) for t, _ in wl[e:e + 3] if YEAR.match(t)]
        if mi["year"] and years and all(abs(yy - int(mi["year"])) > 1 for yy in years):
            return False, None
        last = wl[e - 1][1]
        year_raw = {i for t, i in wl[e:e + 3] if YEAR.match(t)}
        rest = " ".join(r for i, r in enumerate(raws) if i > last and i not in year_raw)
        new = "%s (%s) %s" % (mi["title"], mi["year"], rest) if mi["year"] else "%s %s" % (mi["title"], rest)
        return True, new.strip()
    return False, None


# ---- Suchbegriffe -----------------------------------------------------------------------------
def clean(s):
    """Für Indexer: ohne Satzzeichen (ein '-' gilt bei Newznab sonst als 'ohne dieses Wort')."""
    s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode()
    s = s.replace("&", " and ").replace("'", "")
    return " ".join(re.sub(r"[^A-Za-z0-9]+", " ", s).split())


def qkey(s):
    return " ".join(str(s).lower().split())


def variants(mi, had_year):
    v = []
    t = mi["title"]
    if mi["scene"] and mi["studio"] and mi["date"]:
        y, mo, d = mi["date"].split("-")
        sn = re.sub(r"[^A-Za-z0-9]", "", mi["studio"])
        v.append(("scene_date", "%s %s.%s.%s" % (sn, y[2:], mo, d)))
        v.append(("scene_title", "%s %s" % (sn, clean(t))))
        v.append(("title", clean(t)))
        return v
    base = " ".join(strip_years(clean(t).split()))
    if had_year:
        v.append(("noyear", base))
    nz = re.sub(r"\b0+(\d)", r"\1", base)
    if nz != base:
        v.append(("nozero", nz))
    for a in mi["alts"]:
        v.append(("alt", re.sub(r"\b0+(\d)", r"\1", clean(a))))
    m = re.split(r"\s*[:–-]\s+", t, maxsplit=1)
    if len(m) == 2 and len(clean(m[0])) >= 4:
        v.append(("short", clean(m[0])))
    if mi["studio"]:
        v.append(("studio", "%s %s" % (clean(mi["studio"]), nz)))
    return v


# ---- Zustand: Lernen, Negativ-Cache, Statistik --------------------------------------------------
st_lock = threading.Lock()
S = {"stats": {"searches": 0, "identified": 0, "rescued": 0, "renamed": 0, "extra": 0, "escalated": 0, "since": time.time()},
     "kinds": {}, "won": {}, "neg": {}, "misses": {}, "recent": [], "tiers": {}, "apps": {}}
_dirty = {"t": 0.0}


def load_state():
    try:
        with open(STATE) as f:
            d = json.load(f)
        for k in S:
            if k in d and isinstance(d[k], type(S[k])):
                S[k] = d[k]
    except (OSError, ValueError):
        pass


def save_state(force=False):
    with st_lock:
        if not force and time.time() - _dirty["t"] < 20:
            return
        _dirty["t"] = time.time()
        now = time.time()
        S["neg"] = {k: v for k, v in S["neg"].items() if now - v < NEG_TTL}
        data = json.dumps(S)
    tmp = STATE + ".tmp"
    try:
        with open(tmp, "w") as f:
            f.write(data)
        os.replace(tmp, STATE)
    except OSError as e:
        log("Zustand nicht gespeichert:", e)


def kind_rate(group, kind):
    tr, wi = S["kinds"].get(group, {}).get(kind, [0, 0])
    return (wi + 1) / (tr + 2)                    # mit Vorwissen, damit Neues eine Chance hat


def ordered(mi, vs):
    group = "scene" if mi["scene"] else "movie"
    won = S["won"].get(str(mi["id"]))
    return sorted(vs, key=lambda kv: (kv[0] != won, -kind_rate(group, kv[0])))


def note(kind_group, kind, win):
    with st_lock:
        g = S["kinds"].setdefault(kind_group, {})
        tr, wi = g.get(kind, [0, 0])
        g[kind] = [tr + 1, wi + (1 if win else 0)]


def recent(text):
    with st_lock:
        S["recent"] = ([time.strftime("%d.%m. %H:%M") + "  " + text] + S["recent"])[:60]


# ---- Prowlarr ----------------------------------------------------------------------------------
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None                               # Redirect an Whisparr zurückgeben, nicht selbst folgen


opener = urllib.request.build_opener(NoRedirect)
PASS_REQ = ("User-Agent", "Accept", "X-Api-Key", "Authorization")
PASS_RESP = ("Content-Type", "Content-Disposition", "Location", "Retry-After", "Cache-Control")


def prowlarr(path, headers):
    req = urllib.request.Request(PROWLARR + path, headers={k: v for k, v in headers.items() if k in PASS_REQ})
    try:
        with opener.open(req, timeout=TIMEOUT) as r:
            return r.status, {k: r.headers[k] for k in PASS_RESP if r.headers.get(k)}, r.read()
    except urllib.error.HTTPError as e:
        return e.code, {k: e.headers[k] for k in PASS_RESP if e.headers and e.headers.get(k)}, e.read() or b""


ITEM = re.compile(r"<item\b.*?</item>", re.S)
TITLE = re.compile(r"(<title>)(.*?)(</title>)", re.S)
GUID = re.compile(r"<guid\b[^>]*>(.*?)</guid>", re.S)


def items_of(body):
    out = []
    for m in ITEM.finditer(body):
        blk = m.group(0)
        t = TITLE.search(blk)
        g = GUID.search(blk)
        title = html.unescape(re.sub(r"^<!\[CDATA\[|\]\]>$", "", t.group(2).strip())) if t else ""
        out.append({"blk": blk, "title": title, "guid": (g.group(1).strip() if g else title)})
    return out


def retitle(blk, new):
    return TITLE.sub(lambda m: m.group(1) + xml_escape(new) + m.group(3), blk, count=1)


def with_q(path, q):
    u = urllib.parse.urlsplit(path)
    qs = [(k, v) for k, v in urllib.parse.parse_qsl(u.query, keep_blank_values=True) if k.lower() != "q"]
    qs.append(("q", q))
    return urllib.parse.urlunsplit(("", "", u.path, urllib.parse.urlencode(qs), ""))


def smart_search(path, headers, q):
    st, hd, body = prowlarr(path, headers)
    text = body.decode("utf-8", errors="replace")
    if st != 200 or "<rss" not in text[:600]:
        return st, hd, body
    with st_lock:
        S["stats"]["searches"] += 1
    mi = identify(q)
    orig = items_of(text)
    kept, good, renamed = [], 0, 0
    if not mi:
        # unbekannt: nur bei null Treffern einmal ohne Jahr / ohne führende Nullen
        toks_q = q.split()
        simple = re.sub(r"\b0+(\d)", r"\1", " ".join(strip_years(toks_q)))
        if orig or simple == q or not simple:
            return st, hd, body
        st2, hd2, b2 = prowlarr(with_q(path, simple), headers)
        with st_lock:
            S["stats"]["extra"] += 1
        if st2 == 200 and items_of(b2.decode("utf-8", errors="replace")):
            recent("„%s“ → „%s“ (unbekannter Titel)" % (q, simple))
            return st2, hd2, b2
        return st, hd, body
    with st_lock:
        S["stats"]["identified"] += 1
    for it in orig:
        ok, new = check(mi, it["title"])
        if ok:
            good += 1
            if new and new != it["title"]:
                it["blk"] = retitle(it["blk"], new); renamed += 1
        kept.append(it)
    extra_items, used, won_kind = [], 0, None
    group = "scene" if mi["scene"] else "movie"
    if good == 0:
        had_year = bool(re.search(r"\b(19[5-9]\d|20[0-4]\d)\s*$", q))
        seen_q = {qkey(q)}
        for kind, vq in ordered(mi, variants(mi, had_year)):
            if used >= EXTRA_MAX:
                break
            key = "%s|%s" % (mi["id"], vq.lower())
            if qkey(vq) in seen_q:
                continue
            seen_q.add(qkey(vq))
            with st_lock:
                if time.time() - S["neg"].get(key, 0) < NEG_TTL:
                    continue
            used += 1
            st2, _, b2 = prowlarr(with_q(path, vq), headers)
            found = 0
            if st2 == 200:
                guids = {x["guid"] for x in kept} | {x["guid"] for x in extra_items}
                for it in items_of(b2.decode("utf-8", errors="replace")):
                    ok, new = check(mi, it["title"])
                    if ok and it["guid"] not in guids:
                        if new and new != it["title"]:
                            it["blk"] = retitle(it["blk"], new); renamed += 1
                        extra_items.append(it); guids.add(it["guid"]); found += 1
            note(group, kind, found > 0)
            if found:
                won_kind = kind
                recent("%s: „%s“ → „%s“ (%d passend)" % (mi["title"], q, vq, found))
                break
            with st_lock:
                S["neg"][key] = time.time()
    with st_lock:
        S["stats"]["extra"] += used
        S["stats"]["renamed"] += renamed
        mid = str(mi["id"])
        if good or extra_items:
            S["misses"].pop(mid, None)
            if won_kind:
                S["won"][mid] = won_kind
                S["stats"]["rescued"] += 1
        else:
            S["misses"][mid] = {"title": mi["title"], "year": mi["year"], "t": time.time(), "q": q}
            if len(S["misses"]) > 150:
                for k in sorted(S["misses"], key=lambda k: S["misses"][k]["t"])[:30]:
                    S["misses"].pop(k, None)
    save_state()
    if not renamed and not extra_items:
        return st, hd, body
    # Antwort neu zusammensetzen: Kopf, (umbenannte) Original-Treffer, passende Zusatztreffer, Rest
    first = ITEM.search(text)
    if first:
        head = text[:first.start()]
        tail = text[[m for m in ITEM.finditer(text)][-1].end():]
    else:
        cut = text.rfind("</channel>")
        head, tail = text[:cut], text[cut:]
    total = re.search(r'(<newznab:response\b[^>]*\btotal=")(\d+)(")', head)
    if total and extra_items:
        head = head[:total.start(2)] + str(int(total.group(2)) + len(extra_items)) + head[total.end(2):]
    out = head + "".join(x["blk"] for x in kept + extra_items) + tail
    return st, hd, out.encode("utf-8")


# ---- Arrs, Seerr --------------------------------------------------------------------------------
APPS = ("radarr", "sonarr", "lidarr", "whisparr")
ARR = {a: {"url": os.environ.get(a.upper() + "_URL", "").rstrip("/"), "key": read_file(a.upper() + "_KEY_FILE")} for a in APPS}
ARR["whisparr"].update(url=WHISPARR, key=WHISPARR_KEY)
API_V = {"radarr": "v3", "sonarr": "v3", "lidarr": "v1", "whisparr": "v3"}
SEERR = os.environ.get("SEERR_URL", "").rstrip("/")
SEERR_KEY = read_file("SEERR_KEY_FILE")


def arr_api(app, method, path, body=None, timeout=30):
    a = ARR.get(app) or {}
    if not a.get("url") or not a.get("key"):
        return None
    req = urllib.request.Request("%s/api/%s%s" % (a["url"], API_V[app], path), method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"X-Api-Key": a["key"], "Accept": "application/json", "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        raw = r.read().decode(errors="replace")
        return json.loads(raw) if raw else None


def seerr_title(kind, tmdb):
    """Deutscher Titel aus TMDB über Seerr (kein externer Dienst)."""
    if not SEERR or not SEERR_KEY or not tmdb:
        return ""
    req = urllib.request.Request("%s/api/v1/%s/%s?language=de" % (SEERR, kind, int(tmdb)),
                                 headers={"X-Api-Key": SEERR_KEY, "Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            d = json.loads(r.read().decode(errors="replace") or "{}")
        return d.get("title") or d.get("name") or ""
    except Exception:
        return ""


# ---- Indexer-Stufen ------------------------------------------------------------------------------
def parse_tiers(v):
    out = {}
    for part in re.split(r"[;,\s]+", v or ""):
        m = re.match(r"^(\d+)=([1-3])$", part)
        if m:
            out[int(m[1])] = int(m[2])
    return out


TIERS = parse_tiers(os.environ.get("SEARCH_TIERS", ""))
TIERS_ON = any(t == 1 for t in TIERS.values())
APPEAR_WAIT = float(os.environ.get("TIER_APPEAR_WAIT", "3"))     # so lange auf die Anfrage der Stufe davor warten
TIER_MAX_WAIT = float(os.environ.get("TIER_MAX_WAIT", "45"))     # höchstens so lange auf deren Ergebnis warten
BURST = 60                      # Anfragen einer Suche (alle Indexer parallel) kommen innerhalb dieser Zeit
REPEAT_WIN = 30 * 60            # gleiche Suche erneut innerhalb dieser Zeit -> an alle Stufen
ESC_TTL = 6 * 3600              # so lange gilt die Freigabe für alle Stufen
GRAB_WAIT = float(os.environ.get("GRAB_WAIT", "240"))            # danach prüfen, ob die App etwas geholt hat
RSS_TTL = float(os.environ.get("RSS_TTL", str(6 * 3600)))         # RSS bei Stufe 2/3 höchstens so oft echt abfragen
rss_lock = threading.Lock()
RSS_CACHE = {}                  # (indexer, abfrage ohne apikey) -> (zeit, status, header, body)


def rss_cached(ixid, rest, headers):
    """RSS für Stufe 2/3: echte Abfrage höchstens alle RSS_TTL, sonst die letzte Antwort.
    Nie leer antworten – die Apps testen Indexer beim Anlegen über RSS."""
    u = urllib.parse.urlsplit(rest)
    k = (ixid, "&".join(sorted(x for x in u.query.split("&") if not x.lower().startswith("apikey="))))
    with rss_lock:
        hit = RSS_CACHE.get(k)
    if hit and time.time() - hit[0] < RSS_TTL:
        tstat(ixid, "rss_skipped")
        return hit[1], hit[2], hit[3]
    st, hd, body = prowlarr(rest, headers)
    if st == 200:
        with rss_lock:
            RSS_CACHE[k] = (time.time(), st, hd, body)
            if len(RSS_CACHE) > 500:
                for old in sorted(RSS_CACHE, key=lambda x: RSS_CACHE[x][0])[:100]:
                    RSS_CACHE.pop(old, None)
    return st, hd, body
ID_KEYS = ("imdbid", "tmdbid", "tvdbid", "tvmazeid", "rid", "traktid", "season", "ep", "artist", "album", "label", "track", "year", "genre")
NOKEY = ("apikey", "offset", "limit", "extended", "o", "attrs")

co_lock = threading.Lock()
COORD = {}                      # suchschlüssel -> {"t": .., "tiers": {stufe: {"ev", "found", "pending"}}}
SEEN = {}                       # suchschlüssel -> beginn der letzten Suche
ESC = {}                        # suchschlüssel -> freigegeben bis
GRAB_CHECKED = {}               # suchschlüssel -> zeitpunkt der letzten Prüfung


PROWLARR_KEY = read_file("PROWLARR_KEY_FILE")
names_lock = threading.Lock()
IXNAMES = {"t": 0, "map": {}}


def ix_names():
    """Indexer-Namen aus Prowlarr (nur für die Statusseite), 10 Minuten zwischengespeichert."""
    with names_lock:
        if time.time() - IXNAMES["t"] < 600 or not PROWLARR_KEY:
            return IXNAMES["map"]
    try:
        req = urllib.request.Request(PROWLARR + "/api/v1/indexer", headers={"X-Api-Key": PROWLARR_KEY, "Accept": "application/json"})
        with urllib.request.urlopen(req, timeout=10) as r:
            m = {int(x["id"]): x.get("name") or "?" for x in json.loads(r.read().decode(errors="replace") or "[]") if isinstance(x, dict) and "id" in x}
    except Exception as e:
        log("Indexer-Namen", e)
        m = None
    with names_lock:
        IXNAMES["t"] = time.time() if m is not None else time.time() - 540     # bei Fehler in 1 Min. erneut
        if m is not None:
            IXNAMES["map"] = m
        return IXNAMES["map"]


def tier_of(ixid):
    return TIERS.get(ixid, 2) if TIERS_ON else 0


def search_key(app, qs):
    return app + "|" + "&".join("%s=%s" % (k, qs[k].strip().lower()) for k in sorted(qs) if k not in NOKEY)


# Radarr/Sonarr schicken jedem Indexer die Suchart, die er kann (TMDB-, IMDb-, TVDB-ID oder Titel).
# Damit die Stufen greifen, wird jede Anfrage auf den gesuchten Eintrag der App zurückgeführt.
lib2_lock = threading.Lock()
ARRLIB = {}                     # app -> {"t", "map": {(art, wert): id}}
SXE_Q = re.compile(r"\bs(\d{1,2})(?:e(\d{1,3}))?\b", re.I)


def norm_imdb(v):
    v = str(v or "").strip().lower()
    v = v[2:] if v.startswith("tt") else v
    return v.lstrip("0") if v.isdigit() else ""


def arr_library(app):
    with lib2_lock:
        hit = ARRLIB.get(app)
        if hit and time.time() - hit["t"] < 600:
            return hit["map"]
    m = {}
    try:
        items = arr_api(app, "GET", "/movie" if app == "radarr" else "/series", timeout=60) or []
        for it in items:
            i = it.get("id")
            for art, f in (("tmdb", "tmdbId"), ("tvdb", "tvdbId"), ("tvmaze", "tvMazeId")):
                if it.get(f):
                    m[(art, str(it[f]))] = i
            if norm_imdb(it.get("imdbId")):
                m[("imdb", norm_imdb(it.get("imdbId")))] = i
            titles = [it.get("title"), it.get("originalTitle")] + [a.get("title") for a in it.get("alternateTitles") or []]
            for t in titles:
                if t:
                    m.setdefault(("title", joined(strip_years(ntok(t)))), i)
    except Exception as e:
        log("Bibliothek", app, e)
        with lib2_lock:
            ARRLIB[app] = {"t": time.time() - 540, "map": (ARRLIB.get(app) or {}).get("map", {})}
            return ARRLIB[app]["map"]
    with lib2_lock:
        ARRLIB[app] = {"t": time.time(), "map": m}
    return m


def canon(app, qs):
    """-> (schlüssel, info) für den gesuchten Eintrag, oder (None, None)."""
    q = qs.get("q", "").strip()
    if app == "whisparr":
        mi = identify(q) if q and ARR["whisparr"]["url"] and WHISPARR_KEY else None
        return ("whisparr|m%s" % mi["id"], {"id": mi["id"]}) if mi and mi.get("id") is not None else (None, None)
    if app not in ("radarr", "sonarr"):
        return None, None
    L = arr_library(app)
    iid = None
    for art, p in (("tmdb", "tmdbid"), ("tvdb", "tvdbid"), ("tvmaze", "tvmazeid")):
        if qs.get(p, "").strip().isdigit():
            iid = iid or L.get((art, qs[p].strip()))
    if iid is None and norm_imdb(qs.get("imdbid")):
        iid = L.get(("imdb", norm_imdb(qs.get("imdbid"))))
    season, ep = qs.get("season", "").strip(), qs.get("ep", "").strip()
    if iid is None and q:
        m = SXE_Q.search(q)
        if m:
            season = season or str(int(m[1]))
            ep = ep or (str(int(m[2])) if m[2] else "")
        base = SXE_Q.sub(" ", q)
        iid = L.get(("title", joined(strip_years(ntok(base)))))
    if iid is None:
        return None, None
    season = str(int(season)) if season.isdigit() else ""
    ep = str(int(ep)) if ep.isdigit() else ep.lower()
    return "%s|i%s|s%s|e%s" % (app, iid, season, ep), {"id": iid, "season": season, "ep": ep}


def is_rss(qs):
    return not qs.get("q", "").strip() and not any(qs.get(k, "").strip() for k in ID_KEYS)


EMPTY_RSS = (b'<?xml version="1.0" encoding="UTF-8"?>\n<rss version="2.0" xmlns:newznab="http://www.newznab.com/DTD/2010/feeds/attributes/"'
             b' xmlns:torznab="http://torznab.com/schemas/2015/feed"><channel><title>mediastack-search</title>'
             b'<newznab:response offset="0" total="0"/></channel></rss>')


def empty():
    return 200, {"Content-Type": "application/rss+xml; charset=utf-8"}, EMPTY_RSS


def tstat(ixid, field, n=1):
    with st_lock:
        t = S.setdefault("tiers", {}).setdefault(str(ixid), {"asked": 0, "suppressed": 0, "found": 0, "rss_skipped": 0})
        t[field] = t.get(field, 0) + n


def astat(app, field, n=1):
    with st_lock:
        a = S.setdefault("apps", {}).setdefault(app, {})
        a[field] = a.get(field, 0) + n


def escalated(key):
    with co_lock:
        return ESC.get(key, 0) > time.time()


def escalate(key, why):
    with co_lock:
        if ESC.get(key, 0) > time.time():
            return
        ESC[key] = time.time() + ESC_TTL
    with st_lock:
        S["stats"]["escalated"] = S["stats"].get("escalated", 0) + 1
    recent("Eskalation (%s): %s" % (why, key.split("|", 1)[1][:120]))


def note_seen(key):
    """Neue Suche (nicht nur weitere Indexer derselben Suche)? Wiederholung -> eskalieren."""
    now = time.time()
    with co_lock:
        last = SEEN.get(key, 0)
        if now - last > BURST:
            SEEN[key] = now
            if len(SEEN) > 5000:
                for k in sorted(SEEN, key=SEEN.get)[:1000]:
                    SEEN.pop(k, None)
            repeat = last and now - last < REPEAT_WIN
        else:
            repeat = False
    if repeat:
        escalate(key, "wiederholte Suche")


def count_results(st, body):
    if st != 200:
        return 0
    return len(ITEM.findall(body.decode("utf-8", errors="replace")))


def gated(app, ixid, key, run, info=None):
    """Stufen-Logik für eine Suche. run() führt die Suche bei Prowlarr aus und liefert (st, hd, body)."""
    tier = tier_of(ixid)
    if tier == 0 or escalated(key):
        res = run()
        tstat(ixid, "asked"); tstat(ixid, "found", 1 if count_results(res[0], res[2]) else 0)
        return res
    now = time.time()
    with co_lock:
        for k in [k for k, c in COORD.items() if now - c["t"] > 180]:
            COORD.pop(k, None)
        c = COORD.setdefault(key, {"t": now, "tiers": {}, "suppressed": False})
        mine = c["tiers"].setdefault(tier, {"ev": threading.Event(), "found": False, "pending": 0})
        mine["pending"] += 1
    try:
        for lower in range(1, tier):
            dl = time.time() + APPEAR_WAIT
            lt = None
            while time.time() < dl:
                with co_lock:
                    lt = c["tiers"].get(lower)
                if lt:
                    break
                time.sleep(0.1)
            if not lt:
                continue                         # diese Stufe wird für diese Suche gar nicht gefragt
            lt["ev"].wait(TIER_MAX_WAIT)
            if lt["found"]:
                with co_lock:
                    first = not c["suppressed"]
                    c["suppressed"] = True
                tstat(ixid, "suppressed")
                if first:
                    schedule_grab_check(app, key, info)
                return empty()
        res = run()
        n = count_results(res[0], res[2])
        tstat(ixid, "asked"); tstat(ixid, "found", 1 if n else 0)
        with co_lock:
            if n:
                mine["found"] = True
        return res
    finally:
        with co_lock:
            mine["pending"] -= 1
            if mine["found"] or mine["pending"] <= 0:
                mine["ev"].set()


# ---- Eskalation, wenn die App aus Stufe 1 nichts holt ------------------------------------------
def _history_grabbed_since(app, path, t0):
    h = arr_api(app, "GET", path) or []
    recs = h.get("records") if isinstance(h, dict) else h
    for r in recs or []:
        d = str(r.get("date") or "")
        try:
            ts = time.mktime(time.strptime(d[:19], "%Y-%m-%dT%H:%M:%S")) - time.timezone
        except ValueError:
            continue
        if str(r.get("eventType")).lower() in ("grabbed", "1") and ts >= t0 - 5:
            return True
    return False


def grab_check(app, key, info, t0):
    """Hat die App nach einer Suche, bei der nur Stufe 1 gefragt wurde, etwas geholt? Sonst: an alle Stufen."""
    try:
        iid = int(info["id"])
        if app == "radarr":
            if _history_grabbed_since(app, "/history/movie?movieId=%d&eventType=1" % iid, t0):
                return
            escalate(key, "nichts geholt")
            arr_api(app, "POST", "/command", {"name": "MoviesSearch", "movieIds": [iid]})
            astat(app, "researched")
            recent("Radarr: Film %d erneut gesucht, jetzt bei allen Stufen" % iid)
        elif app == "sonarr":
            if _history_grabbed_since(app, "/history/series?seriesId=%d&eventType=1" % iid, t0):
                return
            escalate(key, "nichts geholt")
            season = int(info["season"]) if str(info.get("season", "")).isdigit() else None
            ep = int(info["ep"]) if str(info.get("ep", "")).isdigit() else None
            if season is not None and ep is not None:
                eps = arr_api(app, "GET", "/episode?seriesId=%d&seasonNumber=%d" % (iid, season)) or []
                ids = [e["id"] for e in eps if e.get("episodeNumber") == ep]
                cmd = {"name": "EpisodeSearch", "episodeIds": ids} if ids else None
            elif season is not None:
                cmd = {"name": "SeasonSearch", "seriesId": iid, "seasonNumber": season}
            else:
                cmd = {"name": "SeriesSearch", "seriesId": iid}
            if cmd:
                arr_api(app, "POST", "/command", cmd)
                astat(app, "researched")
                recent("Sonarr: Serie %d erneut gesucht, jetzt bei allen Stufen" % iid)
    except Exception as e:
        log("Grab-Prüfung", app, e)


def schedule_grab_check(app, key, info=None):
    if app not in ("radarr", "sonarr") or not info:
        return
    with co_lock:
        if time.time() - GRAB_CHECKED.get(key, 0) < 24 * 3600:
            return
        GRAB_CHECKED[key] = time.time()
    t0 = time.time()
    threading.Timer(GRAB_WAIT, grab_check, args=(app, key, info, t0)).start()


# ---- Deutsche Titel und Umlaute ------------------------------------------------------------------
UML = str.maketrans({"ä": "ae", "ö": "oe", "ü": "ue", "Ä": "Ae", "Ö": "Oe", "Ü": "Ue", "ß": "ss"})
SXE = re.compile(r"^s\d{1,2}(e\d{1,3})*$")
titles_lock = threading.Lock()
TITLES = {}                     # (app, id) -> {"t", "main", "year", "alts"}


def umlaut_variants(q):
    """'Die Brücke' -> ['Die Bruecke', 'Die Brucke']"""
    if not re.search(r"[äöüÄÖÜß]", q):
        return []
    ae = q.translate(UML)
    a = unicodedata.normalize("NFKD", q.replace("ß", "ss")).encode("ascii", "ignore").decode()
    return [v for v in dict.fromkeys([ae, a]) if v != q]


def title_forms(t):
    """Vergleichsformen: ä->a und ä->ae (Releases schreiben es so oder so)."""
    return {tuple(core(ntok(t))), tuple(core(ntok(str(t).translate(UML))))} - {()}


def item_titles(app, qs):
    """Haupttitel (wie die App ihn kennt) + andere Titel (deutsch aus TMDB, alternative)."""
    try:
        if app == "radarr" and qs.get("tmdbid", "").isdigit():
            ck = (app, "tmdb", qs["tmdbid"])
        elif app == "sonarr" and qs.get("tvdbid", "").isdigit():
            ck = (app, "tvdb", qs["tvdbid"])
        else:
            return None
        with titles_lock:
            hit = TITLES.get(ck)
            if hit and time.time() - hit["t"] < 24 * 3600:
                return hit
        if app == "radarr":
            ms = arr_api(app, "GET", "/movie?tmdbId=%s" % int(qs["tmdbid"])) or []
            if not ms:
                return None
            m = ms[0]
            alts = [m.get("originalTitle")] + [a.get("title") for a in m.get("alternateTitles") or []]
            alts.append(seerr_title("movie", m.get("tmdbId")))
            info = {"main": m.get("title") or "", "year": m.get("year") or 0}
        else:
            ss = arr_api(app, "GET", "/series?tvdbId=%s" % int(qs["tvdbid"])) or []
            if not ss:
                return None
            m = ss[0]
            alts = [a.get("title") for a in m.get("alternateTitles") or []]
            alts.append(seerr_title("tv", m.get("tmdbId")))
            info = {"main": m.get("title") or "", "year": m.get("year") or 0}
        main_forms = title_forms(info["main"])
        info["alts"] = [a for a in dict.fromkeys(x for x in alts if x) if not (title_forms(a) & main_forms)]
        info["t"] = time.time()
        with titles_lock:
            TITLES[ck] = info
            if len(TITLES) > 3000:
                for k in sorted(TITLES, key=lambda k: TITLES[k]["t"])[:500]:
                    TITLES.pop(k, None)
        return info
    except Exception as e:
        log("Titel", app, e)
        return None


def german_rename(app, info, title):
    """Release nach deutschem/alternativem Titel benannt -> Titel, den die App kennt. Sonst None."""
    if not info or not info.get("alts") or not info.get("main"):
        return None
    raws, flat = raw_tokens(title)
    wl = [(t, i) for t, i in flat if t not in STOP]
    words = [t for t, _ in wl]
    for form in title_forms(info["main"]):
        if tuple(words[:len(form)]) == form:
            return None                          # heißt schon so, wie die App es kennt
    for alt in info["alts"]:
        for form in sorted(title_forms(alt), key=len, reverse=True):
            n = len(form)
            if n == 0 or tuple(words[:n]) != form:
                continue
            nxt = words[n] if n < len(words) else ""
            if app == "sonarr":
                if not (SXE.match(nxt) or (YEAR.match(nxt) and n + 1 < len(words) and SXE.match(words[n + 1]))
                        or nxt in ("complete", "staffel", "season")):
                    continue
            else:
                if not YEAR.match(nxt) or (info["year"] and abs(int(nxt) - int(info["year"])) > 1):
                    continue
            last = wl[n - 1][1]
            return "%s %s" % (info["main"], " ".join(raws[last + 1:]))
    return None


def arr_search(app, path, headers, qs):
    """Radarr/Sonarr/Lidarr: deutsche Releases umbenennen, bei Textsuchen ohne Treffer Umlaut-Varianten."""
    st, hd, body = prowlarr(path, headers)
    if st != 200:
        return st, hd, body
    text = body.decode("utf-8", errors="replace")
    if "<rss" not in text[:600]:
        return st, hd, body
    items = items_of(text)
    astat(app, "searches")
    q = qs.get("q", "").strip()
    extra = []
    if not items and q:
        for v in umlaut_variants(q)[:EXTRA_MAX]:
            st2, _, b2 = prowlarr(with_q(path, v), headers)
            with st_lock:
                S["stats"]["extra"] += 1
            if st2 == 200:
                extra = items_of(b2.decode("utf-8", errors="replace"))
                if extra:
                    astat(app, "umlaut_rescued")
                    recent("%s: „%s“ → „%s“ (%d Treffer)" % (app.capitalize(), q, v, len(extra)))
                    break
    info = item_titles(app, qs) if app in ("radarr", "sonarr") else None
    renamed = 0
    for it in items + extra:
        new = german_rename(app, info, it["title"])
        if new:
            it["blk"] = retitle(it["blk"], new); renamed += 1
    if renamed:
        astat(app, "renamed", renamed)
        recent("%s: %d deutsche Releases umbenannt → %s" % (app.capitalize(), renamed, info["main"]))
    if not renamed and not extra:
        return st, hd, body
    return st, hd, rebuild(text, items, extra)


def rebuild(text, kept, extra):
    first = ITEM.search(text)
    if first:
        head = text[:first.start()]
        tail = text[[m for m in ITEM.finditer(text)][-1].end():]
    else:
        cut = text.rfind("</channel>")
        head, tail = text[:cut], text[cut:]
    total = re.search(r'(<newznab:response\b[^>]*\btotal=")(\d+)(")', head)
    if total and extra:
        head = head[:total.start(2)] + str(int(total.group(2)) + len(extra)) + head[total.end(2):]
    return (head + "".join(x["blk"] for x in kept + extra) + tail).encode("utf-8")


# ---- HTTP --------------------------------------------------------------------------------------
STATUS_HTML = """<!DOCTYPE html><html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Such-Wrapper</title><style>body{font-family:system-ui,sans-serif;background:#14161a;color:#e8eaed;margin:0;padding:16px;max-width:900px}
h1{font-size:18px}h2{font-size:15px;margin-top:22px;color:#9aa2ad}.k{display:flex;gap:10px;flex-wrap:wrap}.k div{background:#1b1e24;border:1px solid #2a2e37;border-radius:10px;padding:10px 14px}
.k b{display:block;font-size:20px}table{border-collapse:collapse;width:100%;font-size:13px}td,th{border-bottom:1px solid #2a2e37;padding:5px 4px;vertical-align:top;text-align:left}
th{color:#9aa2ad;font-weight:500}.d{color:#9aa2ad}pre{white-space:pre-wrap;font-size:12px;background:#1b1e24;padding:10px;border-radius:8px}</style></head><body>
<h1>Such-Wrapper</h1><div class="k">{{kpis}}</div>
<h2>Indexer-Stufen {{tierstate}}</h2><table><tr><th>Indexer</th><th>Stufe</th><th>gefragt</th><th>mit Treffern</th><th>übersprungen</th><th>RSS aus Speicher</th></tr>{{tiers}}</table>
<h2>Je App</h2><table><tr><th>App</th><th>Suchen</th><th>deutsch umbenannt</th><th>per Umlaut gerettet</th><th>erneut gesucht</th></tr>{{apps}}</table>
<h2>Whisparr: was wirkt (Erfolgsquote je Suchbegriff-Art)</h2><table>{{kinds}}</table>
<h2>Whisparr: ohne passenden Treffer ({{nmiss}}) – hier hilft nur die Suche von Hand</h2><table>{{misses}}</table><h2>Zuletzt</h2><pre>{{recent}}</pre></body></html>"""
KIND_NAME = {"noyear": "ohne Jahr", "nozero": "ohne führende Null", "alt": "alternativer Titel", "short": "ohne Untertitel",
             "studio": "Studio + Titel", "scene_date": "Studio + Datum (JJ.MM.TT)", "scene_title": "Studio + Titel", "title": "nur Titel"}


def status_page():
    with st_lock:
        s = dict(S["stats"]); kinds = json.loads(json.dumps(S["kinds"])); misses = list(S["misses"].values()); rec = list(S["recent"])
        tiers = json.loads(json.dumps(S.get("tiers", {}))); apps = json.loads(json.dumps(S.get("apps", {})))
    kp = [("Whisparr-Suchen", s["searches"]), ("gerettet", s["rescued"]), ("umbenannt", s["renamed"]),
          ("Zusatzsuchen", s["extra"]), ("eskaliert", s.get("escalated", 0))]
    kr = []
    for g, ks in sorted(kinds.items()):
        for k, (tr, wi) in sorted(ks.items(), key=lambda kv: -kv[1][1]):
            kr.append("<tr><td>%s</td><td>%s</td><td>%d von %d</td></tr>" % ("Szene" if g == "scene" else "Film", html.escape(KIND_NAME.get(k, k)), wi, tr))
    names = ix_names()
    ids = sorted(set(tiers) | {str(i) for i in TIERS} | {str(i) for i in names},
                 key=lambda x: (TIERS.get(int(x), 2), (names.get(int(x)) or "").lower(), int(x)))
    label = lambda x: html.escape(names.get(int(x)) or "Indexer %s" % x) + ' <span class=d>(%s)</span>' % html.escape(x)
    tr_ = ["<tr><td>%s</td><td>%s</td><td>%d</td><td>%d</td><td>%d</td><td>%d</td></tr>" % (
        label(x), TIERS.get(int(x), 2) if TIERS_ON else "–", tiers.get(x, {}).get("asked", 0), tiers.get(x, {}).get("found", 0),
        tiers.get(x, {}).get("suppressed", 0), tiers.get(x, {}).get("rss_skipped", 0)) for x in ids]
    ar = ["<tr><td>%s</td><td>%d</td><td>%d</td><td>%d</td><td>%d</td></tr>" % (
        a.capitalize(), v.get("searches", 0), v.get("renamed", 0), v.get("umlaut_rescued", 0), v.get("researched", 0)) for a, v in sorted(apps.items())]
    misses.sort(key=lambda m: -m["t"])
    mr = ["<tr><td>%s%s</td><td class=d>%s</td><td class=d>%s</td></tr>" % (html.escape(m["title"]), " (%s)" % m["year"] if m.get("year") else "",
          html.escape(m.get("q", "")), time.strftime("%d.%m. %H:%M", time.localtime(m["t"]))) for m in misses[:80]]
    out = STATUS_HTML
    for k, v in {"kpis": "".join("<div>%s<b>%s</b></div>" % (a, b) for a, b in kp),
                 "tierstate": "" if TIERS_ON else "(aus – kein Indexer auf Stufe 1)",
                 "tiers": "".join(tr_) or "<tr><td class=d colspan=6>noch keine Anfragen</td></tr>",
                 "apps": "".join(ar) or "<tr><td class=d colspan=5>noch keine Anfragen</td></tr>",
                 "kinds": "".join(kr) or "<tr><td class=d>noch nichts gelernt</td></tr>",
                 "nmiss": str(len(misses)), "misses": "".join(mr) or "<tr><td class=d>keine</td></tr>",
                 "recent": html.escape("\n".join(rec)) or "–"}.items():
        out = out.replace("{{%s}}" % k, v)
    return out


def stats_json():
    """Dieselben Zahlen wie die Statusseite, als JSON (für die iOS-App)."""
    with st_lock:
        s = dict(S["stats"]); kinds = json.loads(json.dumps(S["kinds"])); misses = list(S["misses"].values()); rec = list(S["recent"])
        tiers = json.loads(json.dumps(S.get("tiers", {}))); apps = json.loads(json.dumps(S.get("apps", {})))
    names = ix_names()
    ids = sorted(set(tiers) | {str(i) for i in TIERS} | {str(i) for i in names},
                 key=lambda x: (TIERS.get(int(x), 2), (names.get(int(x)) or "").lower(), int(x)))
    misses.sort(key=lambda m: -m["t"])
    return {"tiers_on": TIERS_ON, "stats": s,
            "tiers": [{"id": int(x), "name": names.get(int(x)) or "Indexer %s" % x, "tier": TIERS.get(int(x), 2),
                       "asked": tiers.get(x, {}).get("asked", 0), "found": tiers.get(x, {}).get("found", 0),
                       "suppressed": tiers.get(x, {}).get("suppressed", 0), "rss_skipped": tiers.get(x, {}).get("rss_skipped", 0)}
                      for x in ids],
            "apps": [{"app": a, "searches": v.get("searches", 0), "renamed": v.get("renamed", 0),
                      "umlaut_rescued": v.get("umlaut_rescued", 0), "researched": v.get("researched", 0)} for a, v in sorted(apps.items())],
            "kinds": [{"group": g, "kind": k, "label": KIND_NAME.get(k, k), "tried": tr, "won": wi}
                      for g, ks in sorted(kinds.items()) for k, (tr, wi) in sorted(ks.items(), key=lambda kv: -kv[1][1])],
            "misses": [{"title": m["title"], "year": m.get("year"), "q": m.get("q", ""), "t": m["t"]} for m in misses[:80]],
            "recent": rec[-60:]}


def split_app(path):
    """/radarr/5/api?.. -> ('radarr', '/5/api?..'); ohne Präfix (alte Whisparr-Einträge) -> whisparr"""
    m = re.match(r"^/(radarr|sonarr|lidarr|whisparr)(/.*)?$", path)
    if m:
        return m[1], m[2] or "/"
    return "whisparr", path


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def reply(self, st, hd, body):
        self.send_response(st)
        for k, v in hd.items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def authed(self):
        if not ADMIN_USER or not ADMIN_PASS:
            return False
        a = self.headers.get("Authorization", "")
        if not a.startswith("Basic "):
            return False
        try:
            u, _, p = base64.b64decode(a[6:]).decode().partition(":")
        except Exception:
            return False
        return hmac.compare_digest(u.encode(), ADMIN_USER.encode()) and hmac.compare_digest(p.encode(), ADMIN_PASS.encode())

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        p = urllib.parse.urlsplit(self.path)
        if p.path == "/ping":
            return self.reply(200, {"Content-Type": "text/plain"}, b"OK")
        if p.path in ("/", "/status"):
            if not self.authed():
                return self.reply(401, {"WWW-Authenticate": 'Basic realm="Such-Wrapper"', "Content-Type": "text/plain"}, b"Login erforderlich")
            return self.reply(200, {"Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store"}, status_page().encode())
        if p.path == "/api/stats":
            if not self.authed():
                return self.reply(401, {"WWW-Authenticate": 'Basic realm="Such-Wrapper"', "Content-Type": "text/plain"}, b"Login erforderlich")
            return self.reply(200, {"Content-Type": "application/json", "Cache-Control": "no-store"}, json.dumps(stats_json()).encode())
        app, rest = split_app(self.path)
        rp = urllib.parse.urlsplit(rest)
        qs = {k.lower(): v for k, v in urllib.parse.parse_qsl(rp.query, keep_blank_values=True)}
        hdrs = {k: v for k, v in self.headers.items()}
        m = re.match(r"^/(\d+)/api$", rp.path)
        try:
            t = qs.get("t", "").lower()
            if not m or t in ("", "caps") or qs.get("offset", "0") not in ("", "0"):
                return self.reply(*prowlarr(rest, hdrs))          # Caps, Downloads, Folgeseiten: unverändert
            ixid = int(m[1])
            if ixid == 0:
                return self.reply(*prowlarr(rest, hdrs))          # Prowlarrs Verbindungstest (Test-Indexer 0)
            if is_rss(qs):
                if tier_of(ixid) > 1:
                    return self.reply(*rss_cached(ixid, rest, hdrs))   # Stufe 2/3: RSS selten, aus dem Speicher
                return self.reply(*prowlarr(rest, hdrs))
            key, info = canon(app, qs) if TIERS_ON else (None, None)
            key = key or search_key(app, qs)
            if TIERS_ON:
                note_seen(key)
            if app == "whisparr":
                q = qs.get("q", "").strip()
                if t in ("search", "movie") and q:
                    run = lambda: smart_search(rest, hdrs, q)
                else:
                    run = lambda: prowlarr(rest, hdrs)
            else:
                run = lambda: arr_search(app, rest, hdrs, qs)
            return self.reply(*gated(app, ixid, key, run, info))
        except Exception as e:
            log("Fehler bei", rp.path, e)
            try:
                return self.reply(*prowlarr(rest, hdrs))          # im Zweifel unverändert durchreichen
            except Exception as e2:
                return self.reply(502, {"Content-Type": "text/plain"}, ("Prowlarr nicht erreichbar: %s" % e2).encode())


def saver():
    while True:                     # Zähler regelmäßig sichern – sie gehen sonst beim Neuanlegen verloren
        time.sleep(60)
        try:
            save_state(force=True)
        except Exception as e:
            log("Zustand", e)


def on_term(*_):
    save_state(force=True)          # docker stop / Neuanlegen beim Update
    os._exit(0)


def main():
    os.makedirs(DATA, exist_ok=True)
    load_state()
    signal.signal(signal.SIGTERM, on_term)
    threading.Thread(target=saver, daemon=True).start()
    if ARR["whisparr"]["url"] and WHISPARR_KEY:
        threading.Thread(target=lambda: (time.sleep(2), library()), daemon=True).start()
    log("mediastack-search auf Port %d · Prowlarr %s · Stufen %s" % (PORT, PROWLARR, TIERS if TIERS_ON else "aus"))
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), H)
    srv.daemon_threads = True
    try:
        srv.serve_forever()
    finally:
        save_state(force=True)


if __name__ == "__main__":
    main()
