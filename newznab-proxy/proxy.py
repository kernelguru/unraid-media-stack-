#!/usr/bin/env python3
"""Newznab-Proxy: sitzt zwischen Prowlarr/Radarr/Sonarr und den Usenet-Indexern.

Jeder Indexer bekommt eine eigene Adresse (http://host:5077/<kürzel>/api). Caps, Suche und
NZB-Download laufen über den Proxy, nach außen gilt der eingestellte User-Agent.
Nur Python-Standardbibliothek, keine Abhängigkeiten.

Umgebung (jede Variable geht auch als <NAME>_FILE mit Pfad zu einer Datei):
  PORT (5077) · DATA_DIR (/data) · ADMIN_USER (admin) · ADMIN_PASS · PROXY_API_KEY
  PUBLIC_URL (z. B. http://192.168.1.10:5077) · PROWLARR_URL · PROWLARR_API_KEY
"""
import base64
import hashlib
import hmac
import html
import ipaddress
import json
import os
import re
import secrets
import socket
import sqlite3
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = "1.0.0"
MAX_BODY = 200 * 1024 * 1024
CAPS_TTL = 24 * 3600
SESSION_TTL = 30 * 86400
LOG_KEEP = 2000
KEY_MARK = "__APIKEY__"
UA_MODES = ("sabnzbd", "nzbget", "custom", "client")
RESERVED = {"ui", "ping", "api", "static", "favicon.ico"}
DEFAULTS = {
    "sabnzbd_version": "5.2.0", "nzbget_version": "26.3",
    "search_mode": "sabnzbd", "search_custom": "",
    "grab_mode": "sabnzbd", "grab_custom": "",
    "timeout": 60,
}


def env(name, default=""):
    path = os.environ.get(name + "_FILE")
    if path:
        with open(path, encoding="utf-8") as fh:
            return fh.read().strip("\r\n")
    return os.environ.get(name) or default


class UserError(Exception):
    """Fehler, dessen Text die Weboberfläche anzeigen darf."""


class UpstreamError(Exception):
    def __init__(self, msg, timeout=False):
        super().__init__(msg)
        self.timeout = timeout


# ------------------------------------------------------------------ Datenbank
class Store:
    def __init__(self, path):
        self.lock = threading.RLock()
        os.close(os.open(path, os.O_CREAT | os.O_RDWR, 0o600))
        os.chmod(path, 0o600)                      # enthält die Indexer-API-Keys
        self.db = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self.db.row_factory = sqlite3.Row
        self.db.executescript("""
          CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY, v TEXT);
          CREATE TABLE IF NOT EXISTS indexers(
            id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, slug TEXT NOT NULL UNIQUE,
            url TEXT NOT NULL, api_path TEXT NOT NULL, apikey TEXT NOT NULL,
            enabled INTEGER NOT NULL DEFAULT 1,
            search_mode TEXT NOT NULL DEFAULT '', search_custom TEXT NOT NULL DEFAULT '',
            grab_mode TEXT NOT NULL DEFAULT '', grab_custom TEXT NOT NULL DEFAULT '');
          CREATE TABLE IF NOT EXISTS caps(
            indexer INTEGER, variant TEXT, ts REAL, ctype TEXT, body BLOB, PRIMARY KEY(indexer, variant));
          CREATE TABLE IF NOT EXISTS log(
            id INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL, indexer INTEGER, name TEXT, kind TEXT,
            query TEXT, ua TEXT, client TEXT, client_ua TEXT, status INTEGER, ms INTEGER,
            bytes INTEGER, note TEXT);
          CREATE TABLE IF NOT EXISTS stats(
            indexer INTEGER, day TEXT, search INTEGER DEFAULT 0, grab INTEGER DEFAULT 0,
            errors INTEGER DEFAULT 0, PRIMARY KEY(indexer, day));
        """)

    def q(self, sql, *args):
        with self.lock:
            return self.db.execute(sql, args).fetchall()

    def one(self, sql, *args):
        rows = self.q(sql, *args)
        return rows[0] if rows else None

    def get(self, key, default=None):
        row = self.one("SELECT v FROM kv WHERE k=?", key)
        return json.loads(row["v"]) if row else default

    def put(self, key, value):
        self.q("INSERT OR REPLACE INTO kv VALUES(?,?)", key, json.dumps(value))

    def settings(self):
        return {**DEFAULTS, **self.get("settings", {})}

    def record(self, ix, kind, query, ua, client, client_ua, status, ms, size, note=""):
        """Protokoll und Tageszähler. Gezählt wird nur, was wirklich beim Indexer ankam."""
        with self.lock:
            cur = self.db.execute(
                "INSERT INTO log(ts,indexer,name,kind,query,ua,client,client_ua,status,ms,bytes,note)"
                " VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                (time.time(), ix["id"], ix["name"], kind, query[:500], ua[:300], client,
                 client_ua[:200], status, ms, size, note[:300]))
            if cur.lastrowid % 50 == 0:
                self.db.execute("DELETE FROM log WHERE id <= ?", (cur.lastrowid - LOG_KEEP,))
            if note.startswith("Cache"):
                return
            col = "grab" if kind == "grab" else "search"
            bad = int(status == 0 or status >= 400 or note.startswith("Newznab"))
            self.db.execute(
                f"INSERT INTO stats(indexer,day,{col},errors) VALUES(?,?,1,?) ON CONFLICT(indexer,day)"
                f" DO UPDATE SET {col}={col}+1, errors=errors+excluded.errors",
                (ix["id"], time.strftime("%Y-%m-%d"), bad))


# ------------------------------------------------------------------ User-Agent
def ua_from(mode, custom, cfg, client_ua):
    if mode == "sabnzbd":
        return "SABnzbd/" + cfg["sabnzbd_version"]      # wie sabnzbd/urlgrabber.py
    if mode == "nzbget":
        return "nzbget/" + cfg["nzbget_version"]        # wie daemon/connect/WebDownloader.cpp
    if mode == "client":
        return clean_header(client_ua) or "newznab-proxy/" + VERSION
    return custom


def pick_ua(ix, purpose, cfg, client_ua):
    """purpose: 'search' (Caps, Suche, Listen) oder 'grab' (NZB-Download)."""
    if ix[purpose + "_mode"]:
        return ua_from(ix[purpose + "_mode"], ix[purpose + "_custom"], cfg, client_ua)
    return ua_from(cfg[purpose + "_mode"], cfg[purpose + "_custom"], cfg, client_ua)


def clean_header(value):
    return re.sub(r"[^\x20-\x7e]", "", value or "").strip()[:300]


# ------------------------------------------------------------------ Verbindung zum Indexer
def host_allowed(url, own_host):
    """Ein Indexer darf den Proxy nicht auf Adressen im eigenen Netz schicken.
    Ausnahme: der eingetragene Indexer selbst liegt im LAN."""
    parts = urllib.parse.urlsplit(url)
    if parts.scheme not in ("http", "https") or not parts.hostname:
        return False
    if parts.hostname.lower() == own_host:
        return True
    try:
        infos = socket.getaddrinfo(parts.hostname, parts.port or 443, type=socket.SOCK_STREAM)
    except OSError as exc:
        raise UpstreamError(f"{parts.hostname}: Name nicht auflösbar") from exc
    return all(ipaddress.ip_address(i[4][0].split("%")[0]).is_global for i in infos)


class SafeRedirect(urllib.request.HTTPRedirectHandler):
    max_redirections = 5

    def __init__(self, own_host):
        self.own_host = own_host

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not host_allowed(newurl, self.own_host):
            raise UpstreamError("Weiterleitung auf eine interne Adresse blockiert")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def read_limited(resp):
    body = resp.read(MAX_BODY + 1)
    if len(body) > MAX_BODY:
        raise UpstreamError("Antwort zu groß")
    enc = (resp.headers.get("Content-Encoding") or "").lower()
    if enc in ("gzip", "x-gzip", "deflate"):
        wbits = 31 if "gzip" in enc else 15
        try:
            dec = zlib.decompressobj(wbits)
            body = dec.decompress(body, MAX_BODY)
        except zlib.error as exc:
            raise UpstreamError("Antwort ist fehlerhaft komprimiert") from exc
        if dec.unconsumed_tail:
            raise UpstreamError("Antwort zu groß")
    return body


def fetch(url, ua, own_host, timeout):
    """-> (status, headers, body). Header des Clients werden bewusst nicht weitergegeben."""
    if not host_allowed(url, own_host):
        raise UpstreamError("Link zeigt auf eine interne Adresse – blockiert")
    req = urllib.request.Request(url, headers={"User-Agent": ua, "Accept-Encoding": "gzip"})
    opener = urllib.request.build_opener(SafeRedirect(own_host))
    try:
        try:
            resp = opener.open(req, timeout=timeout)
        except urllib.error.HTTPError as exc:
            resp = exc                                  # 4xx/5xx unverändert durchreichen
        with resp:
            return resp.status, resp.headers, read_limited(resp)
    except UpstreamError:
        raise
    except TimeoutError as exc:
        raise UpstreamError("Zeitüberschreitung beim Indexer", True) from exc
    except urllib.error.URLError as exc:
        slow = isinstance(exc.reason, TimeoutError)
        raise UpstreamError("Zeitüberschreitung beim Indexer" if slow else f"Verbindung fehlgeschlagen: {exc.reason}",
                            slow) from exc
    except Exception as exc:                            # http.client-Fehler, ungültige URL …
        raise UpstreamError(f"Verbindung fehlgeschlagen: {type(exc).__name__}") from exc


# ------------------------------------------------------------------ NZB-Links
def sign(secret, slug, payload):
    mac = hmac.new(secret.encode(), f"{slug}|{payload}".encode(), hashlib.sha256).digest()
    return base64.urlsafe_b64encode(mac[:18]).decode()


def make_link(secret, base, ix, url):
    """Signierter Link: bleibt unbegrenzt gültig und lässt sich nicht auf fremde Ziele umbiegen.
    Der API-Key des Indexers steht nur als Platzhalter darin."""
    if ix["apikey"]:
        url = url.replace(ix["apikey"], KEY_MARK)
    payload = base64.urlsafe_b64encode(url.encode()).decode().rstrip("=")
    return f"{base}/{ix['slug']}/nzb/{payload}.{sign(secret, ix['slug'], payload)}"


def open_link(secret, ix, token):
    payload, _, mac = token.rpartition(".")
    if not payload or not hmac.compare_digest(mac.encode(), sign(secret, ix["slug"], payload).encode()):
        return None
    url = base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)).decode()
    return url.replace(KEY_MARK, ix["apikey"])


ITEM_RE = re.compile(rb"<item\b.*?</item>", re.S | re.I)
ENC_RE = re.compile(rb"(<enclosure\b[^>]*?\burl\s*=\s*)(\"[^\"]*\"|'[^']*')", re.S | re.I)
LINK_RE = re.compile(rb"(<link>)\s*(<!\[CDATA\[)?(.*?)(\]\]>)?\s*(</link>)", re.S | re.I)


def rewrite_xml(body, ix, link):
    """Schreibt nur die Download-Links um, der Rest der Antwort bleibt Byte für Byte erhalten."""
    count = 0

    def do_item(m):
        nonlocal count
        item, seen = m.group(0), set()

        def do_enc(e):
            url = html.unescape(e.group(2)[1:-1].decode("utf-8", "replace")).strip()
            if not url.lower().startswith(("http://", "https://")):
                return e.group(0)
            seen.add(url)
            return e.group(1) + b'"' + html.escape(link(url)).encode() + b'"'

        def do_link(e):
            raw = e.group(3).decode("utf-8", "replace").strip()
            url = raw if e.group(2) else html.unescape(raw)
            # Ohne <enclosure> ist <link> der Download, sonst kann es auch die Detailseite sein
            is_nzb = url in seen or not seen or (ix["apikey"] and ix["apikey"] in url)
            if not is_nzb or not url.lower().startswith(("http://", "https://")):
                return e.group(0)
            return e.group(1) + html.escape(link(url)).encode() + e.group(5)

        out = LINK_RE.sub(do_link, ENC_RE.sub(do_enc, item))
        count += out != item
        return out

    return ITEM_RE.sub(do_item, body), count


def rewrite_json(body, ix, link):
    try:
        data = json.loads(body)
    except ValueError:
        return body, 0
    count = 0

    def is_url(v):
        return isinstance(v, str) and v.lower().startswith(("http://", "https://"))

    def item(node):
        nonlocal count
        enc = node.get("enclosure")
        attrs = enc.get("@attributes", enc) if isinstance(enc, dict) else {}
        for key in ("url", "_url"):
            if is_url(attrs.get(key)):
                old = attrs[key]
                attrs[key] = link(old)
                count += 1
                if node.get("link") == old:
                    node["link"] = attrs[key]
        if is_url(node.get("link")) and "/nzb/" not in node["link"] and (
                not attrs or (ix["apikey"] and ix["apikey"] in node["link"])):
            node["link"] = link(node["link"])
            count += not attrs

    def walk(node):
        if isinstance(node, dict):
            items = node.get("item")
            for it in items if isinstance(items, list) else [items]:
                if isinstance(it, dict):
                    item(it)
            for key, val in node.items():
                if key != "item":
                    walk(val)
        elif isinstance(node, list):
            for val in node:
                walk(val)

    walk(data)
    return json.dumps(data, ensure_ascii=False).encode(), count


def rewrite(body, ix, link):
    body, count = (rewrite_json if body.lstrip()[:1] in (b"{", b"[") else rewrite_xml)(body, ix, link)
    if len(ix["apikey"]) >= 8:                          # z. B. in guid oder atom:link
        body = body.replace(ix["apikey"].encode(), b"hidden")
    return body, count


ERR_RE = re.compile(rb"<error\b[^>]*>", re.I)


def newznab_error(body):
    """Fehler, die Indexer mit HTTP 200 melden (<error code=… description=…>)."""
    m = ERR_RE.search(body[:4096])
    if not m:
        return ""
    attrs = dict(re.findall(rb"(\w+)\s*=\s*[\"']([^\"']*)", m.group(0)))
    text = html.unescape(attrs.get(b"description", b"").decode("utf-8", "replace"))
    return f"Newznab {attrs.get(b'code', b'?').decode('ascii', 'replace')}: {text}"


def error_xml(code, text):
    return (f'<?xml version="1.0" encoding="UTF-8"?>\n<error code="{code}" '
            f'description="{html.escape(text)}"/>\n').encode()


# ------------------------------------------------------------------ Anwendung
class App:
    def __init__(self, data_dir):
        os.makedirs(data_dir, exist_ok=True)
        self.store = Store(os.path.join(data_dir, "proxy.db"))
        self.public_url = env("PUBLIC_URL").rstrip("/")
        self.prowlarr = (env("PROWLARR_URL").rstrip("/"), env("PROWLARR_API_KEY"))
        self.user = env("ADMIN_USER", "admin")
        self.secret = self.store.get("secret")
        if not self.secret:
            self.secret = secrets.token_hex(32)
            self.store.put("secret", self.secret)
        self.key_fixed = bool(env("PROXY_API_KEY"))
        if self.key_fixed:
            self.store.put("api_key", env("PROXY_API_KEY"))
        elif not self.store.get("api_key"):
            self.store.put("api_key", secrets.token_hex(16))
        self.password = env("ADMIN_PASS") or self.store.get("password")
        if not self.password:
            self.password = secrets.token_urlsafe(12)
            self.store.put("password", self.password)
            print(f"Kein ADMIN_PASS gesetzt. Login: {self.user} / {self.password}", flush=True)
        self.fails = {}
        self.fail_lock = threading.Lock()

    # --- Sitzung ---
    def session(self):
        exp = str(int(time.time()) + SESSION_TTL)
        return f"{exp}.{self._session_mac(exp)}"

    def _session_mac(self, exp):
        key = f"{self.secret}|{self.user}|{self.password}".encode()   # neues Passwort meldet alle ab
        return hmac.new(key, exp.encode(), hashlib.sha256).hexdigest()

    def session_ok(self, token):
        exp, _, mac = (token or "").partition(".")
        return exp.isascii() and exp.isdigit() and int(exp) > time.time() and \
            hmac.compare_digest(mac.encode(), self._session_mac(exp).encode())

    def login(self, user, password, ip):
        now = time.time()
        with self.fail_lock:
            recent = [t for t in self.fails.get(ip, []) if now - t < 300]
            if len(recent) >= 8:
                raise UserError("Zu viele Fehlversuche – bitte 5 Minuten warten")
            ok = hmac.compare_digest(str(user).encode(), self.user.encode()) & \
                hmac.compare_digest(str(password).encode(), self.password.encode())
            if ok:
                self.fails.pop(ip, None)
            else:
                if len(self.fails) > 1000:
                    self.fails.clear()
                self.fails[ip] = recent + [now]
        return bool(ok)

    # --- Newznab ---
    def api(self, ix, params, base, client, client_ua, fresh=False):
        """-> (status, headers, body, info)"""
        t = next((v for k, v in params if k.lower() == "t"), "").lower()
        kind = "grab" if t in ("get", "getnzb") else "caps" if t == "caps" else "search"
        params = [(k, v) for k, v in params if k.lower() != "apikey"]
        shown = urllib.parse.unquote_plus(urllib.parse.urlencode(params))
        cfg = self.store.settings()
        ua = pick_ua(ix, "grab" if kind == "grab" else "search", cfg, client_ua)
        variant = next((v for k, v in params if k == "o"), "xml")
        cached = self.store.one("SELECT * FROM caps WHERE indexer=? AND variant=?", ix["id"], variant) \
            if kind == "caps" else None

        def from_cache(note):
            self.store.record(ix, kind, shown, "", client, client_ua, 200, 0, len(cached["body"]), note)
            return 200, {"Content-Type": cached["ctype"]}, cached["body"], {"cached": True, "ua": ua, "ms": 0}

        if cached and not fresh and time.time() - cached["ts"] < CAPS_TTL:
            return from_cache("Cache")
        if ix["apikey"]:
            params.append(("apikey", ix["apikey"]))
        url = ix["url"] + ix["api_path"] + "?" + urllib.parse.urlencode(params)
        start = time.time()
        try:
            status, headers, body = fetch(url, ua, self.own_host(ix), cfg["timeout"])
        except UpstreamError as exc:
            ms = int((time.time() - start) * 1000)
            self.store.record(ix, kind, shown, ua, client, client_ua, 0, ms, 0, str(exc))
            if cached and not fresh:
                return from_cache("Cache (Indexer nicht erreichbar)")
            return (504 if exc.timeout else 502), {"Content-Type": "application/xml; charset=utf-8"}, \
                error_xml(900, str(exc)), {"error": str(exc), "ua": ua, "ms": ms}
        ms = int((time.time() - start) * 1000)
        note = newznab_error(body)
        self.store.record(ix, kind, shown, ua, client, client_ua, status, ms, len(body), note)
        out = self.pass_headers(headers, kind)
        info = {"ua": ua, "ms": ms, "error": note, "cached": False}
        if kind != "grab":
            body, info["links"] = rewrite(body, ix, lambda u: make_link(self.secret, base, ix, u))
        if kind == "caps" and status == 200 and not note and b"categor" in body:
            self.store.q("INSERT OR REPLACE INTO caps VALUES(?,?,?,?,?)", ix["id"], variant, time.time(),
                         out.get("Content-Type", "application/xml"), body)
        return status, out, body, info

    def grab(self, ix, token, client, client_ua):
        url = open_link(self.secret, ix, token)
        if url is None:
            return 403, {"Content-Type": "application/xml"}, error_xml(100, "Ungültiger Download-Link")
        cfg = self.store.settings()
        ua = pick_ua(ix, "grab", cfg, client_ua)
        parts = urllib.parse.urlsplit(url)
        shown = f"{parts.hostname}{parts.path}"
        if ix["apikey"]:
            shown = shown.replace(ix["apikey"], "***")
        start = time.time()
        try:
            status, headers, body = fetch(url, ua, self.own_host(ix), cfg["timeout"])
        except UpstreamError as exc:
            self.store.record(ix, "grab", shown, ua, client, client_ua, 0,
                              int((time.time() - start) * 1000), 0, str(exc))
            return (504 if exc.timeout else 502), {"Content-Type": "application/xml; charset=utf-8"}, \
                error_xml(900, str(exc))
        self.store.record(ix, "grab", shown, ua, client, client_ua, status,
                          int((time.time() - start) * 1000), len(body), newznab_error(body))
        return status, self.pass_headers(headers, "grab"), body

    @staticmethod
    def own_host(ix):
        return urllib.parse.urlsplit(ix["url"]).hostname.lower()

    @staticmethod
    def pass_headers(headers, kind):
        keep = {"Content-Type": headers.get("Content-Type") or
                ("application/x-nzb" if kind == "grab" else "application/xml")}
        for name, value in headers.items():
            low = name.lower()
            if low == "retry-after" or low.startswith(("x-ratelimit", "x-dnzb-")) or \
                    (kind == "grab" and low == "content-disposition"):
                keep[name] = value
        return keep

    # --- Verwaltung ---
    def indexer_view(self, ix, base):
        day = self.store.one("SELECT * FROM stats WHERE indexer=? AND day=?", ix["id"], time.strftime("%Y-%m-%d"))
        last = self.store.one("SELECT ts,status,note FROM log WHERE indexer=? AND note NOT LIKE 'Cache%'"
                              " ORDER BY id DESC LIMIT 1", ix["id"])
        cfg = self.store.settings()
        view = {k: ix[k] for k in ("id", "name", "slug", "url", "api_path", "enabled", "search_mode",
                                   "search_custom", "grab_mode", "grab_custom")}
        view.update(has_key=bool(ix["apikey"]), proxy_url=f"{base}/{ix['slug']}",
                    search_ua=pick_ua(ix, "search", cfg, "(vom Client)"),
                    grab_ua=pick_ua(ix, "grab", cfg, "(vom Client)"),
                    today={k: day[k] if day else 0 for k in ("search", "grab", "errors")},
                    last=dict(last) if last else None)
        return view

    def save_indexer(self, data, ident=None):
        old = self.store.one("SELECT * FROM indexers WHERE id=?", ident) if ident else None
        if ident and not old:
            raise UserError("Indexer nicht gefunden")
        name = str(data.get("name", "")).strip()[:80]
        if not name:
            raise UserError("Name fehlt")
        slug = str(data.get("slug") or name).lower()
        for a, b in (("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")):
            slug = slug.replace(a, b)
        slug = re.sub(r"[^a-z0-9]+", "-", slug).strip("-")[:40]
        if not slug or slug in RESERVED:
            raise UserError("Kürzel ist ungültig oder reserviert")
        url = str(data.get("url", "")).strip().rstrip("/")
        if "://" not in url:
            url = "https://" + url
        path = "/" + str(data.get("api_path") or "/api").strip().strip("/")
        if url.lower().endswith(path.lower()):          # ".../api" mit eingefügt
            url = url[:-len(path)]
        try:
            parts = urllib.parse.urlsplit(url)
            valid = parts.scheme in ("http", "https") and parts.hostname and not parts.query \
                and not parts.username and (parts.port is None or parts.port > 0)
        except ValueError:
            valid = False
        if not valid or re.search(r"[^\x21-\x7e]", url + path) or "?" in path:
            raise UserError("Adresse ist ungültig, z. B. https://api.example.com")
        key = str(data.get("apikey") or "").strip() or (old["apikey"] if old else "")
        if re.search(r"[^\x21-\x7e]", key):
            raise UserError("API-Key enthält ungültige Zeichen")
        row = [name, slug, url, path, key, int(bool(data.get("enabled", True)))]
        for purpose in ("search", "grab"):
            row += self.check_ua(data.get(purpose + "_mode") or "", data.get(purpose + "_custom"), True)
        cols = "name slug url api_path apikey enabled search_mode search_custom grab_mode grab_custom".split()
        try:
            if old:
                self.store.q(f"UPDATE indexers SET {','.join(c + '=?' for c in cols)} WHERE id=?", *row, ident)
                self.store.q("DELETE FROM caps WHERE indexer=?", ident)
            else:
                self.store.q(f"INSERT INTO indexers({','.join(cols)}) VALUES({','.join('?' * len(cols))})", *row)
        except sqlite3.IntegrityError as exc:
            raise UserError(f"Kürzel „{slug}“ gibt es schon") from exc
        return self.store.one("SELECT * FROM indexers WHERE slug=?", slug)

    @staticmethod
    def check_ua(mode, custom, allow_empty=False):
        custom = str(custom or "").strip()
        if mode not in UA_MODES and not (allow_empty and mode == ""):
            raise UserError("Unbekannte User-Agent-Vorlage")
        if custom != clean_header(custom):
            raise UserError("User-Agent darf nur druckbare ASCII-Zeichen enthalten (max. 300)")
        if mode == "custom" and not custom:
            raise UserError("Eigener User-Agent ist leer")
        return [mode, custom]

    def save_settings(self, data):
        cfg = self.store.settings()
        for key in ("sabnzbd_version", "nzbget_version"):
            val = str(data.get(key, cfg[key])).strip()
            if not re.fullmatch(r"[0-9A-Za-z][0-9A-Za-z.+_-]{0,30}", val):
                raise UserError("Version ist ungültig, z. B. 5.2.0")
            cfg[key] = val
        for p in ("search", "grab"):
            cfg[p + "_mode"], cfg[p + "_custom"] = self.check_ua(
                data.get(p + "_mode", cfg[p + "_mode"]), data.get(p + "_custom", cfg[p + "_custom"]))
        try:
            cfg["timeout"] = min(300, max(5, int(data.get("timeout", cfg["timeout"]))))
        except (TypeError, ValueError) as exc:
            raise UserError("Zeitlimit muss eine Zahl sein") from exc
        self.store.put("settings", cfg)

    def test(self, ix, base):
        """Caps ohne Cache, eine Suche ohne Suchbegriff (= neueste Einträge). Kostet zwei API-Abfragen."""
        steps = []
        for label, params in (("Caps", [("t", "caps")]), ("Suche", [("t", "search"), ("limit", "5"), ("extended", "1")])):
            status, _, body, info = self.api(ix, params, base, "Weboberfläche", "Test", fresh=True)
            err = info.get("error") or ("" if status < 400 else f"HTTP {status}")
            if not err and label == "Caps" and b"categor" not in body:
                err = "Antwort enthält keine Kategorien – stimmt die Adresse?"
            if err:
                text = err
            elif label == "Caps":
                text = f"{len(re.findall(rb'<category\b', body))} Kategorien"
            else:
                text = f"{info['links']} Treffer, Download-Links laufen über den Proxy" if info["links"] \
                    else "keine Treffer mit Download-Link"
            steps.append({"step": label, "ok": not err and (label == "Caps" or info["links"] > 0),
                          "text": text, "ms": info["ms"], "ua": info["ua"]})
            if err:
                break
        return steps

    def to_prowlarr(self, ix, base):
        """Legt den Proxy-Eintrag als Generic Newznab in Prowlarr an."""
        url, key = self.prowlarr
        if not (url and key):
            raise UserError("Prowlarr ist nicht verbunden (PROWLARR_URL, PROWLARR_API_KEY)")

        def call(method, path, payload=None):
            req = urllib.request.Request(
                f"{url}/api/v1/{path}", method=method, data=json.dumps(payload).encode() if payload else None,
                headers={"X-Api-Key": key, "Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(req, timeout=120) as resp:
                    return json.load(resp)
            except urllib.error.HTTPError as exc:
                text = exc.read(20000).decode("utf-8", "replace")
                try:
                    msgs = [e.get("errorMessage", "") for e in json.loads(text)]
                    text = " · ".join(m for m in msgs if m)
                except (ValueError, AttributeError, TypeError):
                    text = ""
                raise UserError(f"Prowlarr lehnt ab: {text or 'HTTP ' + str(exc.code)}") from exc
            except (OSError, ValueError) as exc:
                raise UserError("Prowlarr ist nicht erreichbar") from exc

        target = f"{base}/{ix['slug']}"
        existing = call("GET", "indexer")
        for item in existing:
            if any(f.get("name") == "baseUrl" and str(f.get("value", "")).rstrip("/") == target
                   for f in item.get("fields", [])):
                return f"Steht schon in Prowlarr als „{item['name']}“"
        schemas = [s for s in call("GET", "indexer/schema") if s.get("implementation") == "Newznab"]
        schema = next((s for s in schemas if "generic" in s.get("name", "").lower()), schemas[0] if schemas else None)
        if not schema:
            raise UserError("Prowlarr bietet kein Generic Newznab an")
        names, name, n = {i["name"].lower() for i in existing}, f"{ix['name']} (Proxy)", 2
        while name.lower() in names:
            name, n = f"{ix['name']} (Proxy {n})", n + 1
        values = {"baseUrl": target, "apiPath": "/api", "apiKey": self.store.get("api_key")}
        schema.update(name=name, enable=True, appProfileId=1)
        for field in schema.get("fields", []):
            if field.get("name") in values:
                field["value"] = values[field["name"]]
        call("POST", "indexer", schema)
        return f"In Prowlarr angelegt als „{name}“"


# ------------------------------------------------------------------ HTTP
class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "newznab-proxy"
    sys_version = ""
    timeout = 60
    app = None

    def log_message(self, *args):                       # Zugriffe stehen im eigenen Protokoll
        pass

    def send(self, status, body, headers=None):
        self.send_response(status)
        for name, value in (headers or {}).items():
            self.send_header(name, re.sub(r"[\r\n]", "", value))
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def send_json(self, data, status=200, headers=None):
        self.send(status, json.dumps(data, ensure_ascii=False).encode(),
                  {"Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", **(headers or {})})

    def base(self):
        if self.app.public_url:
            return self.app.public_url
        host = self.headers.get("Host", "")
        if not re.fullmatch(r"[A-Za-z0-9.\-]+(:\d+)?|\[[0-9A-Fa-f:]+\](:\d+)?", host):
            host = "localhost"
        proto = self.headers.get("X-Forwarded-Proto", "http")
        return f"{proto if proto in ('http', 'https') else 'http'}://{host}"

    def do_GET(self):
        self.route()

    do_HEAD = do_POST = do_PUT = do_DELETE = do_GET

    def route(self):
        try:
            length = self.headers.get("Content-Length") or "0"
            if not length.isdigit() or int(length) > 100_000 or self.headers.get("Transfer-Encoding"):
                self.close_connection = True
                return self.send_json({"error": "Anfrage ungültig oder zu groß"}, 413)
            self.body = self.rfile.read(int(length))
            parts = urllib.parse.urlsplit(self.path)
            path = [urllib.parse.unquote(p) for p in parts.path.split("/") if p]
            if not path:
                return self.send(200, PAGE.encode(), {
                    "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store",
                    "X-Frame-Options": "DENY", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
                    "Content-Security-Policy": "default-src 'self'; script-src 'unsafe-inline'; "
                                               "style-src 'unsafe-inline'; frame-ancestors 'none'"})
            if path == ["ping"]:
                return self.send_json({"status": "OK", "version": VERSION})
            if path[0] == "ui":
                return self.ui(path[1:])
            return self.newznab(path, urllib.parse.parse_qsl(parts.query, keep_blank_values=True))
        except UserError as exc:
            return self.send_json({"error": str(exc)}, 400)
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        except Exception as exc:                        # Details nur ins Container-Log
            print(f"Fehler: {type(exc).__name__}: {exc}", file=sys.stderr, flush=True)
            self.close_connection = True
            return self.send_json({"error": "Interner Fehler – siehe Container-Log"}, 500)

    # --- Newznab-Seite ---
    def newznab(self, path, params):
        xml = {"Content-Type": "application/xml; charset=utf-8"}
        if self.command not in ("GET", "HEAD"):
            return self.send(405, error_xml(900, "Nur GET"), xml)
        ix = self.app.store.one("SELECT * FROM indexers WHERE slug=?", path[0])
        client, client_ua = self.client_address[0], self.headers.get("User-Agent", "")
        if ix and len(path) == 3 and path[1] == "nzb":
            if not ix["enabled"]:
                return self.send(403, error_xml(910, "Indexer ist im Proxy deaktiviert"), xml)
            status, headers, body = self.app.grab(ix, path[2], client, client_ua)
            return self.send(status, body, headers)
        if not ix or path[1:] != ["api"]:
            return self.send(404, error_xml(900, "Diese Adresse gibt es im Proxy nicht"), xml)
        given = next((v for k, v in params if k.lower() == "apikey"), "") or self.headers.get("X-Api-Key", "")
        # Fehler wie ein Newznab-Server melden: HTTP 200 mit <error>, das werten die Arr-Apps aus
        if not hmac.compare_digest(given.encode(), self.app.store.get("api_key").encode()):
            return self.send(200, error_xml(100, "Incorrect user credentials (Proxy-API-Key)"), xml)
        if not ix["enabled"]:
            return self.send(200, error_xml(910, "Indexer ist im Proxy deaktiviert"), xml)
        if not any(k.lower() == "t" and v for k, v in params):
            return self.send(200, error_xml(200, "Missing parameter (t)"), xml)
        status, headers, body, _ = self.app.api(ix, params, self.base(), client, client_ua)
        return self.send(status, body, headers)

    # --- Weboberfläche ---
    def ui(self, path):
        app, store, method = self.app, self.app.store, self.command
        cookies = dict(c.strip().partition("=")[::2] for c in self.headers.get("Cookie", "").split(";"))
        if method != "GET" and self.headers.get("X-Requested-With") != "newznab-proxy":
            return self.send_json({"error": "Anfrage abgelehnt"}, 403)        # Schutz gegen CSRF
        try:
            data = json.loads(self.body or b"{}")
        except ValueError:
            data = None
        if not isinstance(data, dict):
            raise UserError("Ungültige Daten")
        flags = "Path=/; HttpOnly; SameSite=Strict"
        if path == ["login"] and method == "POST":
            if not app.login(data.get("user", ""), data.get("password", ""), self.client_address[0]):
                return self.send_json({"error": "Benutzer oder Passwort falsch"}, 401)
            return self.send_json({"ok": True}, headers={
                "Set-Cookie": f"nzp={app.session()}; Max-Age={SESSION_TTL}; {flags}"})
        if not app.session_ok(cookies.get("nzp")):
            return self.send_json({"error": "Bitte anmelden"}, 401)
        if path == ["logout"] and method == "POST":
            return self.send_json({"ok": True}, headers={"Set-Cookie": f"nzp=; Max-Age=0; {flags}"})
        if path == ["state"] and method == "GET":
            rows = store.q("SELECT * FROM indexers ORDER BY name COLLATE NOCASE")
            return self.send_json({
                "version": VERSION, "api_key": store.get("api_key"), "key_fixed": app.key_fixed,
                "prowlarr": all(app.prowlarr), "settings": store.settings(),
                "indexers": [app.indexer_view(r, self.base()) for r in rows]})
        if path == ["log"] and method == "GET":
            return self.send_json([dict(r) for r in store.q("SELECT * FROM log ORDER BY id DESC LIMIT 200")])
        if path == ["log"] and method == "DELETE":
            store.q("DELETE FROM log")
            return self.send_json({"ok": True})
        if path == ["settings"] and method == "PUT":
            app.save_settings(data)
            return self.send_json({"ok": True})
        if path == ["key"] and method == "POST":
            if app.key_fixed:
                raise UserError("Der API-Key ist über PROXY_API_KEY fest vorgegeben")
            store.put("api_key", secrets.token_hex(16))
            return self.send_json({"ok": True})
        if path == ["indexers"] and method == "POST":
            return self.send_json(app.indexer_view(app.save_indexer(data), self.base()))
        if len(path) >= 2 and path[0] == "indexers" and path[1].isascii() and path[1].isdigit():
            ident = int(path[1])
            ix = store.one("SELECT * FROM indexers WHERE id=?", ident)
            if not ix:
                raise UserError("Indexer nicht gefunden")
            if len(path) == 2 and method == "PUT":
                return self.send_json(app.indexer_view(app.save_indexer(data, ident), self.base()))
            if len(path) == 2 and method == "DELETE":
                for table, col in (("indexers", "id"), ("caps", "indexer"), ("stats", "indexer")):
                    store.q(f"DELETE FROM {table} WHERE {col}=?", ident)
                return self.send_json({"ok": True})
            if path[2:] == ["test"] and method == "POST":
                return self.send_json({"steps": app.test(ix, self.base())})
            if path[2:] == ["prowlarr"] and method == "POST":
                return self.send_json({"text": app.to_prowlarr(ix, self.base())})
        return self.send_json({"error": "Nicht gefunden"}, 404)


PAGE = r"""<!DOCTYPE html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Newznab-Proxy</title>
<style>
  :root { --bg:#f4f5f7; --card:#fff; --text:#1d2129; --muted:#5f6673; --line:#e5e7eb;
          --ok:#15803d; --bad:#dc2626; --wait:#9ca3af; --accent:#2563eb; --on:#fff; }
  @media (prefers-color-scheme: dark) {
    :root { --bg:#0f1115; --card:#181b21; --text:#e5e7eb; --muted:#9ca3af; --line:#2c313b;
            --ok:#4ade80; --bad:#f87171; --accent:#60a5fa; --on:#0f1115; }
  }
  * { box-sizing:border-box; }
  body { margin:0; font:15px/1.45 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif; background:var(--bg); color:var(--text); }
  main { max-width:960px; margin:0 auto; padding:20px 16px 48px; }
  header { display:flex; align-items:center; gap:12px; margin-bottom:12px; }
  h1 { font-size:22px; margin:0; flex:1; }
  h2 { font-size:16px; margin:0; overflow-wrap:anywhere; }
  .muted { color:var(--muted); font-size:13px; }
  [hidden] { display:none !important; }
  nav { display:flex; gap:4px; border-bottom:1px solid var(--line); margin-bottom:16px; }
  nav button { border:0; border-bottom:2px solid transparent; border-radius:0; color:var(--muted); font-size:15px; }
  nav button.on { color:var(--text); border-bottom-color:var(--accent); font-weight:600; }
  .card { background:var(--card); border:1px solid var(--line); border-radius:12px; padding:14px; margin-bottom:14px; }
  .row { display:flex; gap:8px; align-items:center; flex-wrap:wrap; }
  .row .grow { flex:1; min-width:0; }
  .dot { width:10px; height:10px; border-radius:50%; background:var(--wait); flex:none; }
  .dot.ok { background:var(--ok); } .dot.bad { background:var(--bad); }
  button { border:1px solid var(--line); background:transparent; color:var(--text); border-radius:8px; padding:8px 12px; min-height:40px; font:inherit; font-size:14px; cursor:pointer; }
  button:hover { border-color:var(--accent); }
  button:focus-visible, input:focus-visible, select:focus-visible { outline:2px solid var(--accent); outline-offset:1px; }
  button.primary { background:var(--accent); border-color:var(--accent); color:var(--on); }
  button.danger { color:var(--bad); }
  button:disabled { opacity:.5; cursor:default; }
  code { font:13px ui-monospace,SFMono-Regular,Menlo,monospace; overflow-wrap:anywhere; }
  dl { display:grid; grid-template-columns:auto 1fr; gap:4px 14px; margin:12px 0; font-size:14px; }
  dt { color:var(--muted); } dd { margin:0; min-width:0; overflow-wrap:anywhere; }
  label { display:block; margin:12px 0; font-size:14px; }
  label > span { display:block; margin-bottom:4px; }
  label.check { display:flex; gap:8px; align-items:center; } label.check > span { margin:0; }
  input:not([type=checkbox]), select { width:100%; padding:9px 10px; border:1px solid var(--line); border-radius:8px; background:var(--bg); color:var(--text); font:inherit; font-size:16px; }
  input[type=checkbox] { width:18px; height:18px; }
  .two { display:grid; grid-template-columns:repeat(auto-fit,minmax(240px,1fr)); gap:0 16px; }
  .result { margin:10px 0 0; padding:0; list-style:none; font-size:14px; }
  .good { color:var(--ok); } .err { color:var(--bad); }
  .entry { border-top:1px solid var(--line); padding:10px 0; font-size:14px; }
  .entry:first-child { border-top:0; }
  .entry div { overflow-wrap:anywhere; }
  #login { max-width:360px; margin:12vh auto; }
  #toast { position:fixed; left:16px; right:16px; bottom:16px; margin:auto; max-width:480px; padding:12px 16px; border-radius:10px; background:var(--text); color:var(--bg); text-align:center; }
</style>
</head>
<body>
<main>
  <form id="login" class="card" hidden>
    <h1>Newznab-Proxy</h1>
    <label><span>Benutzer</span><input name="user" autocomplete="username" autocapitalize="none" required></label>
    <label><span>Passwort</span><input name="password" type="password" autocomplete="current-password" required></label>
    <p class="err" role="alert"></p>
    <button class="primary">Anmelden</button>
  </form>

  <div id="app" hidden>
    <header><h1>Newznab-Proxy</h1><button id="logout">Abmelden</button></header>
    <nav>
      <button data-tab="indexers" class="on">Indexer</button>
      <button data-tab="agent">User-Agent</button>
      <button data-tab="log">Protokoll</button>
    </nav>

    <section id="tab-indexers">
      <div class="card">
        <div class="muted">API-Key des Proxys (für Prowlarr, Radarr, Sonarr)</div>
        <p><code id="key"></code></p>
        <div class="row"><button id="showkey">Anzeigen</button><button id="copykey">Kopieren</button><button id="newkey">Neu erzeugen</button></div>
      </div>
      <div id="list"></div>
      <button id="add" class="primary">Indexer hinzufügen</button>
      <form id="edit" class="card" hidden>
        <h2></h2>
        <div class="two">
          <label><span>Name</span><input name="name" maxlength="80" required></label>
          <label><span>Kürzel in der Adresse</span><input name="slug" maxlength="40" autocapitalize="none" placeholder="wird aus dem Namen gebildet"></label>
          <label><span>Adresse des Indexers</span><input name="url" inputmode="url" autocapitalize="none" placeholder="https://api.example.com" required></label>
          <label><span>API-Pfad</span><input name="api_path" autocapitalize="none" placeholder="/api"></label>
        </div>
        <label><span>API-Key des Indexers</span><input name="apikey" type="password" autocomplete="off"></label>
        <div class="two">
          <div data-ua="search" data-inherit="1"></div>
          <div data-ua="grab" data-inherit="1"></div>
        </div>
        <label class="check"><input type="checkbox" name="enabled"><span>Aktiv</span></label>
        <p class="err" role="alert"></p>
        <div class="row"><button class="primary">Speichern</button><button type="button" id="cancel">Abbrechen</button></div>
      </form>
    </section>

    <section id="tab-agent" hidden>
      <form id="settings" class="card">
        <h2>Vorgabe für alle Indexer</h2>
        <p class="muted">Jeder Indexer kann davon abweichen. „Suche“ gilt auch für Caps und die Liste der neuesten Einträge.</p>
        <div class="two">
          <div data-ua="search"></div>
          <div data-ua="grab"></div>
          <label><span>SABnzbd-Version</span><input name="sabnzbd_version" required></label>
          <label><span>NZBGet-Version</span><input name="nzbget_version" required></label>
          <label><span>Zeitlimit in Sekunden</span><input name="timeout" type="number" min="5" max="300" required></label>
        </div>
        <p class="muted">Gesendet wird: Suche <code id="pv-search"></code>, Download <code id="pv-grab"></code></p>
        <p class="err" role="alert"></p>
        <button class="primary">Speichern</button>
      </form>
    </section>

    <section id="tab-log" hidden>
      <div class="row"><p class="muted grow">Die letzten 200 Anfragen, neueste zuerst</p><button id="reload">Aktualisieren</button><button id="clear" class="danger">Leeren</button></div>
      <div class="card" id="entries"></div>
    </section>
  </div>
</main>
<div id="toast" role="status" hidden></div>
<script>
const $ = s => document.querySelector(s);
const MODES = { sabnzbd: 'SABnzbd', nzbget: 'NZBGet', custom: 'Eigener Text', client: 'Vom Client übernehmen' };
const KINDS = { caps: 'Caps', search: 'Suche', grab: 'Download' };
let S = null, editing = null, keyShown = false;
const results = {};                          // Testergebnisse überstehen das Neuzeichnen der Karten

function el(tag, props = {}, ...kids) {
  const n = Object.assign(document.createElement(tag), props);
  n.append(...kids.filter(k => k !== null && k !== undefined));
  return n;
}
function toast(text) { const t = $('#toast'); t.textContent = text; t.hidden = false; clearTimeout(t.t); t.t = setTimeout(() => t.hidden = true, 4000); }
async function call(method, path, body) {
  let r;
  try {
    r = await fetch('/ui/' + path, { method, headers: { 'Content-Type': 'application/json', 'X-Requested-With': 'newznab-proxy' }, body: body ? JSON.stringify(body) : undefined });
  } catch { throw new Error('Proxy ist nicht erreichbar'); }
  const d = await r.json().catch(() => ({ error: 'HTTP ' + r.status }));
  if (r.status === 401 && path !== 'login') { $('#app').hidden = true; $('#login').hidden = false; }
  if (!r.ok) throw new Error(d.error || 'HTTP ' + r.status);
  return d;
}
async function run(btn, fn) {
  btn.disabled = true;
  try { await fn(); } catch (e) { toast(e.message); } finally { btn.disabled = false; }
}
async function submit(form, fn) {
  const err = form.querySelector('.err'), btn = form.querySelector('button.primary');
  err.textContent = ''; btn.disabled = true;
  try { await fn(); } catch (e) { err.textContent = e.message; } finally { btn.disabled = false; }
}
async function copy(text) {
  try { await navigator.clipboard.writeText(text); }
  catch {                                   // ohne HTTPS gibt es keine Clipboard-API
    const t = el('textarea', { value: text }); document.body.append(t); t.select(); document.execCommand('copy'); t.remove();
  }
  toast('Kopiert');
}

document.querySelectorAll('[data-ua]').forEach(box => {
  const p = box.dataset.ua, title = p === 'search' ? 'Suche' : 'Download';
  const sel = el('select', { name: p + '_mode' });
  if (box.dataset.inherit) sel.append(new Option('Vorgabe verwenden', ''));
  Object.entries(MODES).forEach(([v, l]) => sel.append(new Option(l, v)));
  const own = el('label', {}, el('span', { textContent: `Eigener Text (${title})` }),
    el('input', { name: p + '_custom', maxLength: 300, autocapitalize: 'none', placeholder: 'SABnzbd/5.2.0' }));
  sel.onchange = () => { own.hidden = sel.value !== 'custom'; preview(); };
  box.append(el('label', {}, el('span', { textContent: `User-Agent: ${title}` }), sel), own);
});
function values(form) {
  const d = Object.fromEntries(new FormData(form));
  form.querySelectorAll('[type=checkbox]').forEach(c => d[c.name] = c.checked);
  return d;
}
function fill(form, data) {
  for (const f of form.elements) {
    if (!f.name) continue;
    if (f.type === 'checkbox') f.checked = !!data[f.name]; else f.value = data[f.name] ?? '';
    if (f.tagName === 'SELECT') f.onchange();
  }
}
function preview() {
  const d = values($('#settings'));
  for (const p of ['search', 'grab'])
    $('#pv-' + p).textContent = { sabnzbd: 'SABnzbd/' + d.sabnzbd_version, nzbget: 'nzbget/' + d.nzbget_version, custom: d[p + '_custom'] || '–', client: '(vom Client)' }[d[p + '_mode']] || '';
}
$('#settings').oninput = preview;

function renderKey() { $('#key').textContent = keyShown ? S.api_key : '•'.repeat(16); $('#showkey').textContent = keyShown ? 'Verbergen' : 'Anzeigen'; $('#newkey').hidden = S.key_fixed; }
function card(ix) {
  const bad = ix.last && (ix.last.status === 0 || ix.last.status >= 400 || ix.last.note);
  const state = !ix.enabled ? 'deaktiviert' : !ix.last ? 'noch keine Anfrage' : bad ? (ix.last.note || 'HTTP ' + ix.last.status) : 'letzte Anfrage in Ordnung';
  const out = results[ix.id] ??= el('ul', { className: 'result' });
  const test = el('button', { textContent: 'Testen' });
  test.onclick = () => run(test, async () => {
    out.replaceChildren(el('li', { textContent: 'Prüfe Caps und Suche …' }));
    try {
      const r = await call('POST', `indexers/${ix.id}/test`);
      out.replaceChildren(...r.steps.map(s => el('li', { className: s.ok ? 'good' : 'err', textContent: `${s.ok ? '✓' : '✗'} ${s.step}: ${s.text} (${s.ms} ms)` })));
    } catch (e) { out.replaceChildren(el('li', { className: 'err', textContent: e.message })); return; }
    await load();
  });
  const pr = el('button', { textContent: 'In Prowlarr anlegen', hidden: !S.prowlarr || !ix.enabled });
  pr.onclick = () => run(pr, async () => {
    out.replaceChildren(el('li', { textContent: 'Prowlarr prüft den Eintrag …' }));
    try { out.replaceChildren(el('li', { className: 'good', textContent: '✓ ' + (await call('POST', `indexers/${ix.id}/prowlarr`)).text })); }
    catch (e) { out.replaceChildren(el('li', { className: 'err', textContent: '✗ ' + e.message })); }
  });
  const ed = el('button', { textContent: 'Bearbeiten', onclick: () => openEdit(ix) });
  const del = el('button', { textContent: 'Löschen', className: 'danger' });
  del.onclick = () => confirm(`„${ix.name}“ löschen? Alte Download-Links dieses Indexers funktionieren danach nicht mehr.`) && run(del, async () => { await call('DELETE', 'indexers/' + ix.id); await load(); });
  const dl = el('dl');
  const add = (k, ...v) => dl.append(el('dt', { textContent: k }), el('dd', {}, ...v));
  add('Adresse', el('code', { textContent: ix.proxy_url }));
  add('Indexer', ix.url + ix.api_path + (ix.has_key ? '' : ' (kein API-Key)'));
  add('Suche als', el('code', { textContent: ix.search_ua }));
  add('Download als', el('code', { textContent: ix.grab_ua }));
  add('Heute', `${ix.today.search} API-Abfragen, ${ix.today.grab} Downloads, ${ix.today.errors} Fehler`);
  return el('div', { className: 'card' },
    el('div', { className: 'row' }, el('span', { className: 'dot ' + (!ix.enabled || !ix.last ? '' : bad ? 'bad' : 'ok') }),
      el('div', { className: 'grow' }, el('h2', { textContent: ix.name }), el('div', { className: 'muted', textContent: state }))),
    dl, el('div', { className: 'row' }, test, pr, el('button', { textContent: 'Adresse kopieren', onclick: () => copy(ix.proxy_url) }), ed, del), out);
}
async function load() {
  S = await call('GET', 'state');
  $('#login').hidden = true; $('#app').hidden = false;
  renderKey();
  $('#list').replaceChildren(...(S.indexers.length ? S.indexers.map(card)
    : [el('div', { className: 'card' }, el('p', { className: 'muted', textContent: 'Noch kein Indexer eingetragen. Füge einen hinzu und trage danach seine Proxy-Adresse in Prowlarr ein.' }))]));
  fill($('#settings'), S.settings); preview();
}
function openEdit(ix) {
  editing = ix ? ix.id : null;
  const f = $('#edit');
  fill(f, ix || { enabled: true });
  f.elements.apikey.value = ''; f.elements.apikey.placeholder = ix && ix.has_key ? 'unverändert lassen' : '';
  f.querySelector('h2').textContent = ix ? `${ix.name} bearbeiten` : 'Neuer Indexer';
  f.querySelector('.err').textContent = '';
  f.hidden = false; $('#add').hidden = true;
  f.scrollIntoView({ block: 'start' }); f.elements.name.focus({ preventScroll: true });
}
function closeEdit() { $('#edit').hidden = true; $('#add').hidden = false; }
async function loadLog() {
  const rows = await call('GET', 'log');
  $('#entries').replaceChildren(...(rows.length ? rows.map(r => {
    const bad = r.status === 0 || r.status >= 400 || (r.note && !r.note.startsWith('Cache'));
    return el('div', { className: 'entry' },
      el('div', {}, el('b', { textContent: `${r.name} · ${KINDS[r.kind] || r.kind} ` }),
        el('span', { className: bad ? 'err' : 'good', textContent: r.status ? 'HTTP ' + r.status : 'keine Antwort' }),
        el('span', { className: 'muted', textContent: ` ${new Date(r.ts * 1000).toLocaleString('de-DE')} · ${r.ms} ms · ${(r.bytes / 1024).toFixed(1)} KB` })),
      el('div', {}, el('code', { textContent: r.query })),
      r.note ? el('div', { className: bad ? 'err' : 'muted', textContent: r.note }) : null,
      el('div', { className: 'muted', textContent: `Gesendet als: ${r.ua || '– (nicht beim Indexer angefragt)'}` }),
      el('div', { className: 'muted', textContent: `Von: ${r.client} ${r.client_ua}` }));
  }) : [el('p', { className: 'muted', textContent: 'Noch keine Anfragen.' })]));
}
document.querySelectorAll('nav button').forEach(b => b.onclick = () => {
  document.querySelectorAll('nav button').forEach(x => x.classList.toggle('on', x === b));
  ['indexers', 'agent', 'log'].forEach(t => $('#tab-' + t).hidden = t !== b.dataset.tab);
  run(b, b.dataset.tab === 'log' ? loadLog : load);
});
$('#login').onsubmit = e => { e.preventDefault(); submit(e.target, async () => { await call('POST', 'login', values(e.target)); e.target.reset(); await load(); }); };
$('#edit').onsubmit = e => { e.preventDefault(); submit(e.target, async () => { await call(editing ? 'PUT' : 'POST', 'indexers' + (editing ? '/' + editing : ''), values(e.target)); closeEdit(); await load(); toast('Gespeichert'); }); };
$('#settings').onsubmit = e => { e.preventDefault(); submit(e.target, async () => { await call('PUT', 'settings', values(e.target)); await load(); toast('Gespeichert'); }); };
$('#add').onclick = () => openEdit(null);
$('#cancel').onclick = closeEdit;
$('#logout').onclick = e => run(e.target, async () => { await call('POST', 'logout'); location.reload(); });
$('#showkey').onclick = () => { keyShown = !keyShown; renderKey(); };
$('#copykey').onclick = () => copy(S.api_key);
$('#newkey').onclick = e => confirm('Neuen API-Key erzeugen? Der alte gilt sofort nicht mehr und muss in Prowlarr ersetzt werden.') && run(e.target, async () => { await call('POST', 'key'); await load(); });
$('#reload').onclick = e => run(e.target, loadLog);
$('#clear').onclick = e => confirm('Protokoll leeren?') && run(e.target, async () => { await call('DELETE', 'log'); await loadLog(); });
load().catch(() => { $('#login').hidden = false; });
</script>
</body>
</html>
"""


def make_server(port, data_dir):
    handler = type("BoundHandler", (Handler,), {"app": App(data_dir)})
    server = ThreadingHTTPServer(("0.0.0.0", port), handler)
    server.daemon_threads = True
    return server


if __name__ == "__main__":
    PORT = int(env("PORT", "5077"))
    print(f"newznab-proxy {VERSION} auf Port {PORT}", flush=True)
    make_server(PORT, env("DATA_DIR", "/data")).serve_forever()
