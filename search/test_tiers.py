#!/usr/bin/env python3
# Offline-Test: Indexer-Stufen, RSS, Eskalation, deutsche Titel/Umlaute.
# Simuliert Prowlarr (Indexer 1/2/3), Radarr, Sonarr, Lidarr und Seerr. Anfragen an die Indexer kommen
# wie bei einem echten Arr gleichzeitig.   python3 test_tiers.py
import json, os, sys, tempfile, threading, time, urllib.error, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TMP = tempfile.mkdtemp()
for n, v in (("pk", "PKEY"), ("rk", "RKEY"), ("sk", "SKEY"), ("lk", "LKEY"), ("ek", "EKEY"), ("ap", "geheim")):
    open(os.path.join(TMP, n), "w").write(v)

# Indexer -> Suchschlüssel -> Releases
INDEX = {
    1: {"tmdbid=100": ["Ziemlich.beste.Freunde.2011.German.DL.1080p.BluRay.x264-GRP", "The.Intouchables.2011.1080p.BluRay-ENG"],
        "tvdbid=300": ["Haus.des.Geldes.S01E01.German.DL.1080p.WEB.h264-GRP", "Money.Heist.S01E01.1080p.WEB-ENG",
                       "Haus.des.Geldes.Korea.S01E01.German.1080p-GRP"],
        "tvdbid=400": ["Die.Bruecke.Transit.in.den.Tod.S01E02.German.720p.HDTV-GRP"],
        "rss": ["Neu.im.RSS.2026.German.1080p-GRP"], "tmdbid=555": ["Dune.Part.Three.2026.German.DL.2160p-GRP"]},
    2: {"imdbid=0555": ["Dune.Part.Three.2026.1080p-ZWEI"], "tvdbid=200": ["Frisco.King.S01E01.German.DL.1080p.WEB-GRP"], "tmdbid=100": ["Zweit.Indexer.Treffer.2011-GRP"],
        "q=die aerzte jazz ist anders": ["Die.Aerzte-Jazz.ist.anders-DE-2007-GRP"]},
    3: {"q=dune part three 2026": ["Dune.Part.Three.2026.720p-DREI"], "tvdbid=200": ["Dritt.Indexer.S01E01-GRP"], "tmdbid=100": ["Dritt.Indexer.2011-GRP"]},
}
CALLS = []


def rss(titles):
    items = "".join('<item><title>%s</title><guid>http://p/%s</guid><link>http://p/dl?id=%s</link></item>' % (t, t, t) for t in titles)
    return ('<?xml version="1.0" encoding="utf-8"?><rss version="2.0" xmlns:newznab="http://www.newznab.com/DTD/2010/feeds/attributes/">'
            '<channel><newznab:response offset="0" total="%d"/>%s</channel></rss>' % (len(titles), items)).encode()


INDEX[0] = {"rss": ["Prowlarr.Test.Ergebnis"]}


class Prowlarr(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        q = dict(urllib.parse.parse_qsl(u.query))
        if u.path == "/api/v1/indexer":
            assert self.headers.get("X-Api-Key") == "PKEY"
            b = json.dumps([{"id": 1, "name": "NZBgeek"}, {"id": 2, "name": "House of Usenet"}, {"id": 3, "name": "DrunkenSlug"},
                            {"id": 9, "name": "Noch ungenutzt"}]).encode()
            self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b); return
        ix = int(u.path.strip("/").split("/")[0])
        CALLS.append((ix, q.get("t"), q.get("q") or q.get("tmdbid") or q.get("imdbid") or q.get("tvdbid") or "rss"))
        time.sleep(0.3)                                   # Indexer antworten nicht sofort
        if q.get("tmdbid"):
            k = "tmdbid=" + q["tmdbid"]
        elif q.get("imdbid"):
            k = "imdbid=" + q["imdbid"]
        elif q.get("tvdbid"):
            k = "tvdbid=" + q["tvdbid"]
        elif q.get("q"):
            k = "q=" + q["q"].lower()
        else:
            k = "rss"
        b = rss(INDEX.get(ix, {}).get(k, []))
        self.send_response(200); self.send_header("Content-Type", "application/rss+xml"); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)


ARRLOG = []
GRABBED = {"radarr": False}


class Arr(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def _j(self, o):
        b = json.dumps(o).encode(); self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)

    def do_GET(self):
        u = urllib.parse.urlsplit(self.path); q = dict(urllib.parse.parse_qsl(u.query)); p = u.path
        ARRLOG.append(("GET", p, q))
        if p == "/api/v3/movie":
            mv = [{"id": 7, "title": "The Intouchables", "originalTitle": "Intouchables", "year": 2011, "tmdbId": 100, "imdbId": "tt1675434",
                   "alternateTitles": [{"title": "Les Intouchables"}]},
                  {"id": 8, "title": "Dune Part Three", "year": 2026, "tmdbId": 555, "imdbId": "tt0555", "alternateTitles": []}]
            return self._j([m for m in mv if "tmdbId" not in q or str(m["tmdbId"]) == q["tmdbId"]])
        if p == "/api/v3/history/movie":
            return self._j([{"eventType": "grabbed", "date": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}] if GRABBED["radarr"] else [])
        if p == "/api/v3/series":
            db = {"300": {"id": 3, "title": "Money Heist", "year": 2017, "tmdbId": 71446, "alternateTitles": [{"title": "La Casa de Papel"}]},
                  "400": {"id": 4, "title": "The Bridge (2011)", "year": 2011, "tmdbId": 33238, "alternateTitles": []},
                  "200": {"id": 2, "title": "Frisco King", "year": 2026, "tmdbId": 9, "alternateTitles": []}}
            for k, v in db.items():
                v.setdefault("tvdbId", int(k))
            return self._j([db[q["tvdbId"]]] if q.get("tvdbId") in db else ([] if "tvdbId" in q else list(db.values())))
        if p == "/api/v3/history/series":
            return self._j([])
        if p == "/api/v3/episode":
            return self._j([{"id": 51, "episodeNumber": 1}, {"id": 52, "episodeNumber": 2}])
        return self._j([])

    def do_POST(self):
        b = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        ARRLOG.append(("POST", self.path, b)); self._j({"id": 1})


class Seerr(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def do_GET(self):
        assert self.headers.get("X-Api-Key") == "EKEY"
        d = {"/api/v1/movie/100": {"title": "Ziemlich beste Freunde"}, "/api/v1/tv/71446": {"name": "Haus des Geldes"},
             "/api/v1/tv/33238": {"name": "Die Brücke – Transit in den Tod"}}.get(urllib.parse.urlsplit(self.path).path, {})
        b = json.dumps(d).encode(); self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)


def serve(h):
    s = ThreadingHTTPServer(("127.0.0.1", 0), h); s.daemon_threads = True
    threading.Thread(target=s.serve_forever, daemon=True).start(); return "http://127.0.0.1:%d" % s.server_address[1]


PU, AU, SU = serve(Prowlarr), serve(Arr), serve(Seerr)
os.environ.update(PROWLARR_URL=PU, RADARR_URL=AU, SONARR_URL=AU, LIDARR_URL=AU, SEERR_URL=SU, DATA_DIR=TMP,
                  RADARR_KEY_FILE=os.path.join(TMP, "rk"), SONARR_KEY_FILE=os.path.join(TMP, "sk"), LIDARR_KEY_FILE=os.path.join(TMP, "lk"),
                  SEERR_KEY_FILE=os.path.join(TMP, "ek"), PROWLARR_KEY_FILE=os.path.join(TMP, "pk"), ADMIN_USER="admin", ADMIN_PASS_FILE=os.path.join(TMP, "ap"),
                  SEARCH_TIERS="1=1;2=2;3=3", TIER_APPEAR_WAIT="1", GRAB_WAIT="1.5", WHISPARR_URL="")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import search  # noqa: E402

srv = ThreadingHTTPServer(("127.0.0.1", 0), search.H); srv.daemon_threads = True
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = "http://127.0.0.1:%d" % srv.server_address[1]


def get(path):
    with urllib.request.urlopen(urllib.request.Request(BASE + path, headers={"User-Agent": "Radarr/6"}), timeout=60) as r:
        body = r.read().decode()
    return [search.html.unescape(t) for t in search.re.findall(r"<item><title>(.*?)</title>", body)]


def burst(app, params, ixs=(1, 2, 3)):
    """Eine Suche, wie sie ein Arr schickt: an alle Indexer gleichzeitig."""
    n = len(CALLS); res = {}
    def one(i): res[i] = get("/%s/%d/api?%s" % (app, i, urllib.parse.urlencode(dict(params, apikey="PK"))))
    ts = [threading.Thread(target=one, args=(i,)) for i in ixs]
    [t.start() for t in ts]; [t.join() for t in ts]
    return res, sorted(c[0] for c in CALLS[n:])


ok = True
def check(name, cond, info=""):
    global ok
    print(("OK   " if cond else "FAIL ") + name + ("" if cond else "  -> %s" % (info,))); ok &= bool(cond)


# 1. Stufe 1 liefert -> 2 und 3 werden nicht gefragt
res, asked = burst("radarr", {"t": "movie", "tmdbid": "100", "cat": "2000"})
check("Radarr: Stufe 1 liefert -> nur Indexer 1 bei Prowlarr gefragt", asked == [1], asked)
check("Radarr: Indexer 2/3 bekommen eine leere Antwort", res[2] == [] and res[3] == [], res)
check("Radarr: deutscher Release auf Radarr-Titel umbenannt",
      "The Intouchables 2011 German DL 1080p BluRay x264-GRP" in res[1], res[1])
check("Radarr: englischer Release unverändert", "The.Intouchables.2011.1080p.BluRay-ENG" in res[1], res[1])

# 1b. Wie bei dir: jeder Indexer bekommt eine andere Suchart (TMDB / IMDb / Titel) für denselben Film
n = len(CALLS); res = {}
reqs = {1: {"t": "movie", "tmdbid": "555"}, 2: {"t": "movie", "imdbid": "0555"}, 3: {"t": "search", "q": "Dune Part Three 2026"}}
def one(i): res[i] = get("/radarr/%d/api?%s" % (i, urllib.parse.urlencode(dict(reqs[i], apikey="PK"))))
ts = [threading.Thread(target=one, args=(i,)) for i in reqs]; [t.start() for t in ts]; [t.join() for t in ts]
asked = sorted(c[0] for c in CALLS[n:])
check("Verschiedene Sucharten, derselbe Film: nur Stufe 1 gefragt", asked == [1], (asked, CALLS[n:]))
check("… Stufe 2 (IMDb) und 3 (Titel) leer", res[2] == [] and res[3] == [], res)

# 2. Stufe 1 leer -> Stufe 2 liefert -> 3 übersprungen
res, asked = burst("sonarr", {"t": "tvsearch", "tvdbid": "200", "season": "1", "ep": "1"})
check("Sonarr: Stufe 1 leer -> Stufe 2 gefragt, Stufe 3 nicht", asked == [1, 2], asked)
check("Sonarr: Treffer von Stufe 2 kommen an", res[2] == ["Frisco.King.S01E01.German.DL.1080p.WEB-GRP"], res)

# 3. alle leer -> alle gefragt
res, asked = burst("sonarr", {"t": "tvsearch", "tvdbid": "999", "season": "1", "ep": "1"})
check("Alle Stufen leer -> alle drei gefragt", asked == [1, 2, 3], asked)

# 4. RSS: Stufe 1 immer echt, Stufe 2/3 höchstens alle 6 Stunden (sonst aus dem Speicher, nie leer)
INDEX[2]["rss"] = ["Zweit.RSS.2026-GRP"]
res, asked = burst("radarr", {"t": "movie", "cat": "2000"})
check("RSS erster Abruf: alle echt gefragt (Speicher leer)", asked == [1, 2, 3], asked)
check("RSS: Stufe 2 liefert ihren Feed (nicht leer, sonst scheitern App-Tests)", res[2] == ["Zweit.RSS.2026-GRP"], res)
res, asked = burst("radarr", {"t": "movie", "cat": "2000"})
check("RSS zweiter Abruf: nur Stufe 1 echt, 2/3 aus dem Speicher", asked == [1] and res[2] == ["Zweit.RSS.2026-GRP"], (asked, res))
# Prowlarrs Verbindungstest: Test-Indexer 0 geht immer durch
n = len(CALLS); get("/radarr/0/api?t=movie&cat=2000&apikey=PK")
check("Prowlarr-Test (Indexer 0) wird durchgereicht", CALLS[n:] and CALLS[n][0] == 0, CALLS[n:])

# 5. Deutsche Serien-Titel
res, asked = burst("sonarr", {"t": "tvsearch", "tvdbid": "300", "season": "1", "ep": "1"}, ixs=(1,))
check("Sonarr: 'Haus des Geldes' -> 'Money Heist'", "Money Heist S01E01 German DL 1080p WEB h264-GRP" in res[1], res[1])
check("Sonarr: anderer Titel (Korea) nicht umbenannt", "Haus.des.Geldes.Korea.S01E01.German.1080p-GRP" in res[1], res[1])
check("Sonarr: englischer Release unverändert", "Money.Heist.S01E01.1080p.WEB-ENG" in res[1], res[1])
res, asked = burst("sonarr", {"t": "tvsearch", "tvdbid": "400", "season": "1", "ep": "2"}, ixs=(1,))
check("Sonarr: Umlaut 'Brücke' = 'Bruecke' erkannt", res[1] == ["The Bridge (2011) S01E02 German 720p HDTV-GRP"], res[1])

# 6. Lidarr: Umlaut-Variante bei Textsuche ohne Treffer
res, asked = burst("lidarr", {"t": "music", "q": "Die Ärzte Jazz ist anders"}, ixs=(2,))
check("Lidarr: 'Ärzte' ohne Treffer -> 'Aerzte' gefunden", res[2] == ["Die.Aerzte-Jazz.ist.anders-DE-2007-GRP"], (res, CALLS[-3:]))

# 7. Eskalation: Radarr hat nach Suche 1 nichts geholt -> neu suchen, jetzt alle Stufen
time.sleep(2.5)
cmds = [x for x in ARRLOG if x[0] == "POST"]
check("Nichts geholt -> Radarr-Suche neu angestoßen", {"name": "MoviesSearch", "movieIds": [7]} in [c[2] for c in cmds], cmds)
check("Nichts geholt -> Sonarr-Folge neu gesucht", {"name": "EpisodeSearch", "episodeIds": [51]} in [c[2] for c in cmds], cmds)
res, asked = burst("radarr", {"t": "movie", "tmdbid": "100", "cat": "2000"})
check("Nach Eskalation: alle Stufen gefragt", asked == [1, 2, 3], asked)

# 8. Wiederholte Suche (z. B. Interaktive Suche nochmal) -> alle Stufen
key, _ = search.canon("sonarr", {"t": "tvsearch", "tvdbid": "300", "season": "1", "ep": "1"})
search.SEEN[key] -= 120                      # erste Suche liegt 2 Minuten zurück
res, asked = burst("sonarr", {"t": "tvsearch", "tvdbid": "300", "season": "1", "ep": "1"})
check("Wiederholte Suche innerhalb 30 Min. -> alle Stufen", asked == [1, 2, 3], asked)

# 9. Mit Grab: keine erneute Suche
GRABBED["radarr"] = True; search.ESC.clear(); search.GRAB_CHECKED.clear()
n = len([x for x in ARRLOG if x[0] == "POST"])
burst("radarr", {"t": "movie", "tmdbid": "100", "cat": "2000", "x": "1"}); time.sleep(2.5)
check("Radarr hat geholt -> keine erneute Suche", len([x for x in ARRLOG if x[0] == "POST"]) == n)

# 10. Caps + Download unverändert
urllib.request.urlopen(BASE + "/radarr/2/api?t=caps&apikey=PK").read()
check("Caps gehen auch bei Stufe 2 durch", CALLS[-1][:2] == (2, "caps"), CALLS[-1])
page = urllib.request.urlopen(urllib.request.Request(BASE + "/", headers={"Authorization": "Basic YWRtaW46Z2VoZWlt"})).read().decode()
check("Statusseite zeigt Stufen und Apps", "Indexer-Stufen" in page and "Sonarr" in page and "RSS aus Speicher" in page)
check("Statusseite zeigt Indexer-Namen statt nur IDs", "House of Usenet <span class=d>(2)</span>" in page and "NZBgeek" in page, page[page.find("Indexer-Stufen"):][:600])
check("Auch noch ungenutzte Indexer stehen in der Liste", "Noch ungenutzt" in page)
st = json.loads(urllib.request.urlopen(urllib.request.Request(BASE + "/api/stats", headers={"Authorization": "Basic YWRtaW46Z2VoZWlt"})).read())
hou = next((t for t in st["tiers"] if t["id"] == 2), {})
check("JSON-Statistik für die App", st["tiers_on"] and hou.get("name") == "House of Usenet" and hou.get("suppressed", 0) > 0
      and any(a["app"] == "sonarr" for a in st["apps"]) and "searches" in st["stats"], st)
try:
    urllib.request.urlopen(BASE + "/api/stats"); check("JSON-Statistik nur mit Login", False)
except urllib.error.HTTPError as e:
    check("JSON-Statistik nur mit Login", e.code == 401)
print("\nalle Tests bestanden" if ok else "\nFEHLER")
sys.exit(0 if ok else 1)
