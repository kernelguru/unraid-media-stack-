#!/usr/bin/env python3
# whisparr-search: sitzt zwischen Whisparr und Prowlarr und macht Whisparrs Suchen treffsicherer.
#
#   Whisparr ──► whisparr-search ──► Prowlarr ──► Indexer
#
# - Spricht NUR mit Prowlarr (und lesend mit Whisparr). Die Indexer sehen weiter nur Prowlarr.
# - Alles außer Textsuchen geht 1:1 durch (Caps, RSS, NZB-Download). Redirects werden NICHT
#   selbst verfolgt, sondern an Whisparr zurückgegeben – so wie ohne Wrapper.
# - Textsuche: ordnet den Suchtext dem gesuchten Film/der Szene in Whisparr zu, bewertet die
#   Treffer und probiert bei fehlenden passenden Treffern bis zu 2 bessere Suchbegriffe.
# - Sicher passende Releases bekommen einen Titel, den Whisparr zuordnen kann
#   ("Load.Sharing.4.XXX.1080p" -> "Load Sharing 04 (2026) XXX 1080p"). Die Datei bleibt unverändert.
# - Lernt, welche Art Suchbegriff wirkt, und wiederholt erfolglose Suchen einige Stunden nicht.
import base64, hmac, html, json, os, re, threading, time, unicodedata, urllib.error, urllib.parse, urllib.request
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
S = {"stats": {"searches": 0, "identified": 0, "rescued": 0, "renamed": 0, "extra": 0, "since": time.time()},
     "kinds": {}, "won": {}, "neg": {}, "misses": {}, "recent": []}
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


# ---- HTTP --------------------------------------------------------------------------------------
STATUS_HTML = """<!DOCTYPE html><html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Whisparr-Suche</title><style>body{font-family:system-ui,sans-serif;background:#14161a;color:#e8eaed;margin:0;padding:16px;max-width:900px}
h1{font-size:18px}h2{font-size:15px;margin-top:22px;color:#9aa2ad}.k{display:flex;gap:10px;flex-wrap:wrap}.k div{background:#1b1e24;border:1px solid #2a2e37;border-radius:10px;padding:10px 14px}
.k b{display:block;font-size:20px}table{border-collapse:collapse;width:100%;font-size:13px}td{border-bottom:1px solid #2a2e37;padding:5px 4px;vertical-align:top}
.d{color:#9aa2ad}pre{white-space:pre-wrap;font-size:12px;background:#1b1e24;padding:10px;border-radius:8px}</style></head><body>
<h1>Whisparr-Suche</h1><div class="k">{{kpis}}</div><h2>Was wirkt (Erfolgsquote je Suchbegriff-Art)</h2><table>{{kinds}}</table>
<h2>Ohne passenden Treffer ({{nmiss}}) – hier hilft nur die Suche von Hand</h2><table>{{misses}}</table><h2>Zuletzt</h2><pre>{{recent}}</pre></body></html>"""
KIND_NAME = {"noyear": "ohne Jahr", "nozero": "ohne führende Null", "alt": "alternativer Titel", "short": "ohne Untertitel",
             "studio": "Studio + Titel", "scene_date": "Studio + Datum (JJ.MM.TT)", "scene_title": "Studio + Titel", "title": "nur Titel"}


def status_page():
    with st_lock:
        s = dict(S["stats"]); kinds = json.loads(json.dumps(S["kinds"])); misses = list(S["misses"].values()); rec = list(S["recent"])
    kp = [("Suchen", s["searches"]), ("zugeordnet", s["identified"]), ("gerettet", s["rescued"]),
          ("umbenannt", s["renamed"]), ("Zusatzsuchen", s["extra"])]
    kr = []
    for g, ks in sorted(kinds.items()):
        for k, (tr, wi) in sorted(ks.items(), key=lambda kv: -kv[1][1]):
            kr.append("<tr><td>%s</td><td>%s</td><td>%d von %d</td></tr>" % ("Szene" if g == "scene" else "Film", html.escape(KIND_NAME.get(k, k)), wi, tr))
    misses.sort(key=lambda m: -m["t"])
    mr = ["<tr><td>%s%s</td><td class=d>%s</td><td class=d>%s</td></tr>" % (html.escape(m["title"]), " (%s)" % m["year"] if m.get("year") else "",
          html.escape(m.get("q", "")), time.strftime("%d.%m. %H:%M", time.localtime(m["t"]))) for m in misses[:80]]
    out = STATUS_HTML
    for k, v in {"kpis": "".join("<div>%s<b>%s</b></div>" % (a, b) for a, b in kp),
                 "kinds": "".join(kr) or "<tr><td class=d>noch nichts gelernt</td></tr>",
                 "nmiss": str(len(misses)), "misses": "".join(mr) or "<tr><td class=d>keine</td></tr>",
                 "recent": html.escape("\n".join(rec)) or "–"}.items():
        out = out.replace("{{%s}}" % k, v)
    return out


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
                return self.reply(401, {"WWW-Authenticate": 'Basic realm="Whisparr-Suche"', "Content-Type": "text/plain"}, b"Login erforderlich")
            return self.reply(200, {"Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store"}, status_page().encode())
        qs = {k.lower(): v for k, v in urllib.parse.parse_qsl(p.query, keep_blank_values=True)}
        hdrs = {k: v for k, v in self.headers.items()}
        try:
            if (p.path.endswith("/api") and qs.get("t", "").lower() in ("search", "movie")
                    and qs.get("q", "").strip() and qs.get("offset", "0") in ("", "0")):
                return self.reply(*smart_search(self.path, hdrs, qs["q"].strip()))
            return self.reply(*prowlarr(self.path, hdrs))
        except Exception as e:
            log("Fehler bei", p.path, e)
            try:
                return self.reply(*prowlarr(self.path, hdrs))   # im Zweifel unverändert durchreichen
            except Exception as e2:
                return self.reply(502, {"Content-Type": "text/plain"}, ("Prowlarr nicht erreichbar: %s" % e2).encode())


def main():
    os.makedirs(DATA, exist_ok=True)
    load_state()
    threading.Thread(target=lambda: (time.sleep(2), library()), daemon=True).start()
    log("whisparr-search auf Port %d · Prowlarr %s · Whisparr %s" % (PORT, PROWLARR, WHISPARR))
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), H)
    srv.daemon_threads = True
    try:
        srv.serve_forever()
    finally:
        save_state(force=True)


if __name__ == "__main__":
    main()
