"""Tests gegen einen simulierten Indexer: python3 -m unittest -v (im Ordner newznab-proxy)"""
import gzip
import html
import json
import os
import re
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

import proxy

KEY = "geheimer-indexer-key-123"
NZB = b'<?xml version="1.0"?><nzb xmlns="http://www.newzbin.com/DTD/2003/nzb"/>'
CAPS = b'<?xml version="1.0"?><caps><categories><category id="2000" name="Movies"/><category id="5000" name="TV"/></categories></caps>'


class Indexer(BaseHTTPRequestHandler):
    seen = []
    mode = "ok"

    def log_message(self, *a):
        pass

    def reply(self, body, code=200, ctype="application/xml", **headers):
        body = gzip.compress(body)
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Encoding", "gzip")
        for k, v in headers.items():
            self.send_header(k.replace("_", "-"), v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        u = urlsplit(self.path)
        q = {k: v[0] for k, v in parse_qs(u.query).items()}
        Indexer.seen.append((u.path, q, dict(self.headers)))
        base = f"http://127.0.0.1:{self.server.server_port}"
        if self.mode == "limit":
            return self.reply(b"slow down", 429, Retry_After="120")
        if self.mode == "slow":
            time.sleep(2)
        if u.path == "/redir":
            self.send_response(302)
            self.send_header("Location", q["to"])
            self.end_headers()
            return
        if u.path.startswith("/getnzb/") or q.get("t") == "get":
            return self.reply(NZB, ctype="application/x-nzb", X_DNZB_Name="Film",
                              Content_Disposition='attachment; filename="Film.nzb"')
        if q.get("apikey") != KEY:
            return self.reply(b'<error code="100" description="Incorrect user credentials"/>')
        if q.get("t") == "caps":
            return self.reply(CAPS)
        nzb = f"{base}/getnzb/abc.nzb?i=1&r={KEY}"
        if q.get("o") == "json":
            return self.reply(json.dumps({"channel": {"item": [
                {"title": "Müller", "link": nzb, "enclosure": {"@attributes": {"url": nzb}}}]}}).encode(),
                ctype="application/json")
        evil = f"http://localhost:{self.server.server_port}/getnzb/x"
        self.reply(f"""<?xml version="1.0" encoding="UTF-8"?>
<rss xmlns:newznab="http://www.newznab.com/DTD/2010/feeds/attributes/"><channel>
<link>{base}/</link>
<item><title>Müller &amp; Söhne</title><guid isPermaLink="true">{base}/details/abc</guid>
<link>{html.escape(nzb)}</link><comments>{base}/details/abc#c</comments>
<enclosure url="{html.escape(nzb)}" length="5" type="application/x-nzb"/><newznab:attr name="size" value="5"/></item>
<item><title>Zwei</title><link>{base}/details/zwei</link><enclosure url='{base}/getnzb/zwei' length="1" type="x"/></item>
<item><title>Drei</title><link><![CDATA[{base}/getnzb/drei?a=1&b=2]]></link></item>
<item><title>Intern</title><enclosure url="{evil}" type="x"/></item>
<item><title>Umleitung</title><enclosure url="{base}/redir?to={evil}" type="x"/></item>
</channel></rss>""".encode())


class Prowlarr(BaseHTTPRequestHandler):
    items = []

    def log_message(self, *a):
        pass

    def reply(self, data):
        body = json.dumps(data).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        assert self.headers["X-Api-Key"] == "pkey"
        fields = [{"name": n} for n in ("baseUrl", "apiPath", "apiKey")]
        self.reply([{"implementation": "Newznab", "name": "Generic Newznab", "fields": fields}]
                   if self.path.endswith("schema") else self.items)

    def do_POST(self):
        self.items.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
        self.reply({})


def serve(handler):
    s = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return s


class ProxyTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.up, cls.pr = serve(Indexer), serve(Prowlarr)
        cls.tmp = tempfile.TemporaryDirectory()
        os.environ.update(ADMIN_PASS="passwort1", PROXY_API_KEY="proxykey", PROWLARR_API_KEY="pkey",
                          PROWLARR_URL=f"http://127.0.0.1:{cls.pr.server_port}")
        cls.srv = proxy.make_server(0, cls.tmp.name)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        cls.base = f"http://127.0.0.1:{cls.srv.server_port}"
        cls.cookie = ""
        cls.cookie = cls.ui("POST", "login", {"user": "admin", "password": "passwort1"})[2]["Set-Cookie"].split(";")[0]
        cls.url = f"http://127.0.0.1:{cls.up.server_port}"
        code, cls.ix, _ = cls.ui("POST", "indexers", {"name": "Mein Indexer", "url": cls.url + "/api/", "apikey": KEY})
        assert code == 200, cls.ix

    @classmethod
    def tearDownClass(cls):
        for s in (cls.srv, cls.up, cls.pr):
            s.shutdown()
            s.server_close()
        cls.tmp.cleanup()

    def setUp(self):
        Indexer.seen.clear()
        Indexer.mode = "ok"
        self.ui("PUT", "settings", {"search_mode": "sabnzbd", "grab_mode": "sabnzbd", "timeout": 60})

    @classmethod
    def req(cls, url, method="GET", data=None, headers=None):
        r = urllib.request.Request(url, method=method, data=data, headers=headers or {})
        try:
            with urllib.request.urlopen(r, timeout=20) as resp:
                return resp.status, resp.read(), resp.headers
        except urllib.error.HTTPError as e:
            with e:
                return e.code, e.read(), e.headers

    @classmethod
    def ui(cls, method, path, data=None, csrf=True, cookie=None):
        h = {"Cookie": cls.cookie if cookie is None else cookie}
        if csrf:
            h["X-Requested-With"] = "newznab-proxy"
        s, b, hd = cls.req(f"{cls.base}/ui/{path}", method, json.dumps(data).encode() if data else None, h)
        return s, json.loads(b), hd

    def api(self, query, key="proxykey", ua="Prowlarr/2.0"):
        return self.req(f"{self.base}/mein-indexer/api?{query}&apikey={key}", headers={"User-Agent": ua})

    def links(self):
        body = self.api("t=search&q=x")[1].decode()
        return [html.unescape(x) for x in re.findall(r"<enclosure url=[\"']([^\"']+)", body)], body

    def test_caps_and_cache(self):
        self.req(f"{self.base}/ui/indexers/{self.ix['id']}/test", "POST", b"{}",
                 {"Cookie": self.cookie, "X-Requested-With": "newznab-proxy"})
        Indexer.seen.clear()
        for _ in range(2):
            s, body, _ = self.api("t=caps")
            self.assertEqual((s, body), (200, CAPS))
        self.assertEqual(Indexer.seen, [])
        Indexer.mode = "limit"
        self.assertEqual(self.api("t=caps")[1], CAPS)

    def test_search_params_and_ua(self):
        self.api("t=tvsearch&tvdbid=1&season=2&ep=3&cat=5000,5040&q=M%C3%BCller")
        path, q, headers = Indexer.seen[-1]
        self.assertEqual(path, "/api")
        self.assertEqual(q, {"t": "tvsearch", "tvdbid": "1", "season": "2", "ep": "3", "cat": "5000,5040",
                             "q": "Müller", "apikey": KEY})
        self.assertEqual(headers["User-Agent"], "SABnzbd/5.2.0")
        self.assertNotIn("Prowlarr", str(headers))

    def test_rewrite_keeps_rest(self):
        links, body = self.links()
        self.assertNotIn(KEY, body)
        self.assertTrue(all(x.startswith(self.base + "/mein-indexer/nzb/") for x in links))
        self.assertIn("Müller &amp; Söhne", body)
        self.assertIn("<newznab:attr", body)
        self.assertIn(f'<guid isPermaLink="true">{self.url}/details/abc</guid>', body)
        self.assertIn(f"<link>{self.url}/details/zwei</link>", body)
        self.assertIn(f"<link>{self.url}/</link>", body)
        import xml.etree.ElementTree as ET
        self.assertEqual(len(ET.fromstring(body).findall(".//item")), 5)
        cdata = re.search(r"<title>Drei</title><link>([^<]+)</link>", body).group(1)
        self.assertEqual(self.req(html.unescape(cdata))[1], NZB)
        self.assertEqual(Indexer.seen[-1][1], {"a": "1", "b": "2"})

    def test_grab(self):
        self.ui("PUT", "settings", {"grab_mode": "nzbget", "nzbget_version": "26.3"})
        links, _ = self.links()
        s, body, h = self.req(links[0], headers={"User-Agent": "Radarr/6"})
        self.assertEqual((s, body), (200, NZB))
        self.assertIn("Film.nzb", h["Content-Disposition"])
        self.assertEqual(h["X-DNZB-Name"], "Film")
        path, q, headers = Indexer.seen[-1]
        self.assertEqual((path, q["r"]), ("/getnzb/abc.nzb", KEY))
        self.assertEqual(headers["User-Agent"], "nzbget/26.3")
        self.assertEqual(Indexer.seen[-2][2]["User-Agent"], "SABnzbd/5.2.0")
        self.assertEqual(self.api("t=get&id=1")[1], NZB)
        self.assertEqual(Indexer.seen[-1][2]["User-Agent"], "nzbget/26.3")

    def test_forged_and_internal_links(self):
        links, _ = self.links()
        Indexer.seen.clear()
        self.assertEqual(self.req(links[0][:-3] + "AAA")[0], 403)
        self.assertEqual(self.req(links[2])[0], 502)
        self.assertEqual(Indexer.seen, [])
        self.assertEqual(self.req(links[3])[0], 502)
        self.assertEqual([x[0] for x in Indexer.seen], ["/redir"])

    def test_json(self):
        data = json.loads(self.api("t=search&o=json")[1])
        it = data["channel"]["item"][0]
        self.assertEqual(it["title"], "Müller")
        self.assertEqual(it["link"], it["enclosure"]["@attributes"]["url"])
        self.assertEqual(self.req(it["link"])[1], NZB)

    def test_errors(self):
        self.assertIn(b'code="100"', self.api("t=search", key="falsch")[1])
        self.assertIn(b'code="200"', self.api("q=x")[1])
        self.assertEqual(self.req(self.base + "/gibtsnicht/api?t=caps")[0], 404)
        self.assertEqual(Indexer.seen, [])
        Indexer.mode = "limit"
        s, body, h = self.api("t=search")
        self.assertEqual((s, body, h["Retry-After"]), (429, b"slow down", "120"))

    def test_timeout(self):
        self.srv.RequestHandlerClass.app.store.put("settings", {"timeout": 1})
        Indexer.mode = "slow"
        self.assertEqual(self.api("t=search")[0], 504)

    def test_modes(self):
        self.ui("PUT", "settings", {"search_mode": "client"})
        self.api("t=search")
        self.assertEqual(Indexer.seen[-1][2]["User-Agent"], "Prowlarr/2.0")
        self.assertEqual(self.ui("PUT", "settings", {"search_mode": "custom", "search_custom": "a\r\nX: y"})[0], 400)
        self.assertEqual(self.ui("PUT", "settings", {"search_mode": "custom", "search_custom": ""})[0], 400)
        body = {"name": "Mein Indexer", "url": self.url, "enabled": True, "search_mode": "custom", "search_custom": "Eigen/1"}
        self.assertEqual(self.ui("PUT", f"indexers/{self.ix['id']}", body)[0], 200)
        self.api("t=search")                              # leerer API-Key im Formular = unverändert
        self.assertEqual(Indexer.seen[-1][2]["User-Agent"], "Eigen/1")
        self.assertEqual(Indexer.seen[-1][1]["apikey"], KEY)
        self.ui("PUT", f"indexers/{self.ix['id']}", {**body, "search_mode": ""})

    def test_ui_auth(self):
        self.assertEqual(self.ui("GET", "state", cookie="")[0], 401)
        self.assertEqual(self.ui("GET", "state", cookie="nzp=9999999999.abc")[0], 401)
        self.assertEqual(self.ui("DELETE", "log", csrf=False)[0], 403)
        self.assertEqual(self.ui("POST", "login", {"user": "admin", "password": "x"})[0], 401)
        s, state, _ = self.ui("GET", "state")
        self.assertEqual(s, 200)
        self.links()
        self.assertNotIn(KEY, json.dumps([state, self.ui("GET", "log")[1]]))
        self.assertEqual(os.stat(os.path.join(self.tmp.name, "proxy.db")).st_mode & 0o777, 0o600)

    def test_prowlarr(self):
        s, r, _ = self.ui("POST", f"indexers/{self.ix['id']}/prowlarr")
        self.assertEqual(s, 200, r)
        fields = {f["name"]: f.get("value") for f in Prowlarr.items[0]["fields"]}
        self.assertEqual(fields, {"baseUrl": self.base + "/mein-indexer", "apiPath": "/api", "apiKey": "proxykey"})
        self.assertIn("schon", self.ui("POST", f"indexers/{self.ix['id']}/prowlarr")[1]["text"])
        self.assertEqual(len(Prowlarr.items), 1)


if __name__ == "__main__":
    unittest.main()
