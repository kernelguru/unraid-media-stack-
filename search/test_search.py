#!/usr/bin/env python3
# Offline-Test für whisparr-search: simuliertes Prowlarr + Whisparr, der Wrapper läuft im selben Prozess.
#   python3 test_search.py
import json, os, sys, tempfile, threading, time, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TMP = tempfile.mkdtemp()
open(os.path.join(TMP, "wk"), "w").write("WKEY")
open(os.path.join(TMP, "ap"), "w").write("geheim")

INDEX = {   # Suchtext (klein) -> Release-Titel, so wie ein Indexer sie liefert
    "load sharing 4": ["Load.Sharing.4.XXX.1080p.WEB.H264-GRP", "Load.Sharing.5.XXX.1080p.WEB-GRP"],
    "tabooheat 26.12.28": ["TabooHeat.26.12.28.Emma.Shay.First.Time.XXX.1080p.MP4-P2P", "TabooHeat.26.12.27.Other.XXX.1080p"],
    "anal takeover": ["Anal.Takeover.XXX.2026.WEBRip.1080p-P2P"],
    "anal takeover 2026": ["Anal.Takeover.2.XXX.2026.1080p-P2P"],          # Teil 2 -> darf NICHT passen
    "gina wild jetzt wird es schmutzig": ["Gina.Wild.Jetzt.Wird.Es.Schmutzig.1999.German.XXX.DVDRip-GRP"],
    "old movie": ["Old.Movie.2019.XXX.1080p"],                            # falsches Jahr
    "random thing": ["Random.Thing.XXX.720p"],
    "other title 7": ["Other.Title.7.XXX.1080p"],
}
CALLS = []


def rss(titles, total=None):
    items = "".join('<item><title>%s</title><guid isPermaLink="true">http://p/%s</guid><link>http://p/1/download?id=%s</link></item>'
                    % (t, t, t) for t in titles)
    return ('<?xml version="1.0" encoding="utf-8"?><rss version="2.0" xmlns:newznab="http://www.newznab.com/DTD/2010/feeds/attributes/">'
            '<channel><title>Prowlarr</title><newznab:response offset="0" total="%d"/>%s</channel></rss>' % (len(titles) if total is None else total, items)).encode()


class Prowlarr(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        q = dict(urllib.parse.parse_qsl(u.query))
        CALLS.append((u.path, q.get("t"), q.get("q"), self.headers.get("User-Agent")))
        if u.path.endswith("/download"):
            self.send_response(302); self.send_header("Location", "http://indexer.example/nzb/1"); self.send_header("Content-Length", "0"); self.end_headers(); return
        if q.get("t") == "caps":
            body = b'<?xml version="1.0"?><caps><searching><search available="yes"/></searching></caps>'
        else:
            body = rss(INDEX.get((q.get("q") or "").lower(), []))
        self.send_response(200); self.send_header("Content-Type", "application/rss+xml"); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)


MOVIES = [
    {"id": 1, "title": "Load Sharing 04", "year": 2026, "monitored": True, "hasFile": False, "itemType": "movie", "studioTitle": "Lethal"},
    {"id": 2, "title": "First Time Anal With Busty Step Daughter", "year": 2026, "monitored": True, "hasFile": False,
     "itemType": "scene", "studioTitle": "Taboo Heat", "releaseDate": "2026-12-28T00:00:00Z"},
    {"id": 3, "title": "Anal Takeover", "year": 2026, "monitored": True, "hasFile": False, "itemType": "movie"},
    {"id": 4, "title": "Gina Wild - Jetzt wird es schmutzig!", "year": 1999, "monitored": True, "hasFile": False, "itemType": "movie"},
    {"id": 5, "title": "Old Movie", "year": 2026, "monitored": True, "hasFile": False, "itemType": "movie"},
    {"id": 6, "title": "Other Title 07", "year": 2025, "monitored": True, "hasFile": False, "itemType": "movie"},
]


class Whisparr(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def do_GET(self):
        assert self.headers.get("X-Api-Key") == "WKEY"
        body = json.dumps(MOVIES).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)


def serve(h):
    s = ThreadingHTTPServer(("127.0.0.1", 0), h); threading.Thread(target=s.serve_forever, daemon=True).start(); return s.server_address[1]


pp, wp = serve(Prowlarr), serve(Whisparr)
os.environ.update(PROWLARR_URL="http://127.0.0.1:%d" % pp, WHISPARR_URL="http://127.0.0.1:%d" % wp, DATA_DIR=TMP,
                  WHISPARR_KEY_FILE=os.path.join(TMP, "wk"), ADMIN_USER="admin", ADMIN_PASS_FILE=os.path.join(TMP, "ap"), PORT="0")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import search  # noqa: E402

srv = ThreadingHTTPServer(("127.0.0.1", 0), search.H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
BASE = "http://127.0.0.1:%d" % srv.server_address[1]


class NoRedir(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k): return None


op = urllib.request.build_opener(NoRedir)


def get(path, auth=None):
    h = {"User-Agent": "Whisparr/3.0"}
    if auth:
        import base64; h["Authorization"] = "Basic " + base64.b64encode(auth.encode()).decode()
    try:
        with op.open(urllib.request.Request(BASE + path, headers=h), timeout=30) as r:
            return r.status, dict(r.headers), r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), (e.read() or b"").decode()


def search_q(q):
    n = len(CALLS)
    st, hd, body = get("/1/api?" + urllib.parse.urlencode({"t": "search", "q": q, "cat": "6000", "apikey": "PK"}))
    titles = [search.html.unescape(t) for t in search.re.findall(r"<title>(.*?)</title>", body)][1:]
    return st, titles, [c[2] for c in CALLS[n:]], body


ok = True


def check(name, cond, info=""):
    global ok
    print(("OK   " if cond else "FAIL ") + name + ("" if cond else "  -> %s" % (info,)))
    ok &= bool(cond)


search.library()
st, hd, body = get("/1/api?t=caps&apikey=PK")
check("Caps werden durchgereicht", st == 200 and "<caps>" in body)
st, hd, body = get("/1/download?id=x&apikey=PK")
check("Download-Redirect geht an Whisparr zurück (nicht selbst gefolgt)", st == 302 and hd.get("Location") == "http://indexer.example/nzb/1")
check("Wrapper hat den Indexer nie selbst angesprochen", all(not (c[0] or "").startswith("http://indexer") for c in CALLS))
check("User-Agent von Whisparr bleibt erhalten", CALLS[-1][3] == "Whisparr/3.0", CALLS[-1])

st, titles, qs, body = search_q("Load Sharing 04 2026 2026")
check("Load Sharing: gerettet über 'ohne Null'", "Load Sharing 04 (2026) XXX 1080p WEB H264-GRP" in titles, (titles, qs))
check("Load Sharing: Teil 5 wird nicht zugeordnet", not any("5" in t.split() or "Sharing.5" in t for t in titles), titles)
check("Load Sharing: höchstens 2 Zusatzsuchen", len(qs) <= 3, qs)
check("newznab total angepasst", 'total="1"' in body, body[:400])

st, titles, qs, body = search_q("Taboo Heat 2026-12-28")
check("Szene: Studio + Datum JJ.MM.TT findet die Szene", any(t.startswith("TabooHeat.26.12.28.Emma.Shay") for t in titles), (titles, qs))
check("Szene: falsches Datum bleibt draußen", not any("26.12.27" in t for t in titles), titles)

st, titles, qs, body = search_q("Anal Takeover 2026")
check("Teil 2 wird verworfen, Originaltitel per 'ohne Jahr' gefunden (XXX bleibt)",
      "Anal Takeover (2026) XXX WEBRip 1080p-P2P" in titles, (titles, qs))
check("Teil 2 nicht umbenannt", "Anal.Takeover.2.XXX.2026.1080p-P2P" in titles or not any("Takeover 2" in t for t in titles), titles)

st, titles, qs, body = search_q("Gina Wild - Jetzt wird es schmutzig! 1999")
check("Satzzeichen/Untertitel: Gina Wild gefunden", any(t.startswith("Gina Wild - Jetzt wird es schmutzig! (1999)") for t in titles), (titles, qs))

st, titles, qs, body = search_q("Old Movie 2026")
check("Falsches Jahr (2019 statt 2026) wird nicht zugeordnet", not any("(2026)" in t for t in titles), titles)
n_before = len(CALLS)
st, titles, qs2, body = search_q("Old Movie 2026")
check("Negativ-Cache: erfolglose Varianten werden nicht wiederholt", len(qs2) == 1, qs2)

st, titles, qs, body = search_q("Other Title 07 2025")
check("Gelernt: 'ohne führende Null' wird zuerst probiert", len(qs) >= 2 and qs[1] == "Other Title 7", qs)

st, titles, qs, body = search_q("Random Thing")
check("Unbekannter Titel mit Treffern: unverändert durchgereicht", titles == ["Random.Thing.XXX.720p"] and len(qs) == 1, (titles, qs))

st, hd, body = get("/")
check("Statusseite ohne Login gesperrt", st == 401)
st, hd, body = get("/", auth="admin:geheim")
check("Statusseite mit Login", st == 200 and "gerettet" in body and "Old Movie" in body, body[:200])

s = search.S["stats"]
check("Statistik zählt", s["rescued"] >= 4 and s["renamed"] >= 4, s)
search.save_state(force=True)
check("Zustand gespeichert", os.path.exists(os.path.join(TMP, "state.json")))
print("\nalle Tests bestanden" if ok else "\nFEHLER")
sys.exit(0 if ok else 1)
