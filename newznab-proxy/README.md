# Newznab-Proxy

Sitzt zwischen Prowlarr/Radarr/Sonarr und den Usenet-Indexern. Caps, Suche, die Liste der neuesten Einträge und der NZB-Download laufen über den Proxy. Der Indexer sieht dabei nur den User-Agent, den du einstellst.

```
Radarr/Sonarr ──► Prowlarr ──► Newznab-Proxy (:5077/<kürzel>/api) ──► Indexer
```

## Im Media-Stack einschalten

Dashboard → *Einstellungen → Add-ons → Newznab-Proxy*, oder `NEWZNAB_PROXY_ENABLED=true` in der `mediastack.conf` und danach `bash mediastack.sh update`.

1. `http://<server-ip>:5077` öffnen und mit dem Admin-Login der Apps anmelden.
2. **Indexer hinzufügen**: Name, Adresse und API-Key des Indexers.
3. **Testen** prüft Caps und Suche. Das kostet zwei API-Abfragen beim Indexer.
4. **In Prowlarr anlegen** trägt den Proxy als „Generic Newznab“ ein.
5. Den bisherigen, direkten Eintrag des Indexers in Prowlarr **deaktivieren**. Sonst fragt Prowlarr ihn doppelt ab, einmal ohne Proxy.

NZBHydra2 übernimmt seine Indexer aus Prowlarr und läuft damit ebenfalls über den Proxy.

Ohne Media-Stack: `docker compose up -d` in diesem Ordner.

## User-Agent

Für **Suche** (auch Caps) und **Download** getrennt einstellbar, als Vorgabe für alle und abweichend pro Indexer:

| Vorlage | gesendet wird |
|---|---|
| SABnzbd | `SABnzbd/<Version>` |
| NZBGet | `nzbget/<Version>` |
| Prowlarr | `Prowlarr/<Version> (<System>)`, z. B. `Prowlarr/3.2.1.5871 (alpine 3.24.4)` |
| Sonarr | `Sonarr/<Version> (<System>)` |
| Eigener Text | was du einträgst |
| Vom Client übernehmen | der User-Agent von Prowlarr, Radarr usw. |

Die Formate stammen aus dem Quellcode der Programme. Die Versionen trägst du unter *Einstellungen* selbst nach. Was deine eigenen Installationen senden, steht im *Protokoll* unter „Von“. Andere Header des Clients gibt der Proxy nie weiter.

> Manche Indexer schließen bestimmte Programme absichtlich aus. Wer das mit einem anderen User-Agent umgeht, kann seinen Account verlieren. Vorher die Regeln des Indexers lesen.

## Limits

Pro Indexer einstellbar, leer = kein Limit:

- **API-Abfragen** und **Downloads in 24 Stunden** (gleitend). Ist das Limit erreicht, antwortet der Proxy mit HTTP 429 und `Retry-After`. Der Indexer bekommt davon nichts mit.
- **Anfragen pro Minute** (Suche und Downloads zusammen). Der Proxy hält Anfragen bis zu 20 Sekunden zurück und lehnt erst dann ab.
- Meldet der **Indexer selbst** ein Limit (HTTP 429 oder Newznab-Fehler 500/501), pausiert der Proxy ihn für die genannte Zeit, ohne Angabe 5 Minuten. API-Abfragen und Downloads pausieren getrennt. *Pause aufheben* beendet das vorzeitig.

Viele Indexer setzen ihre Zähler zu einer festen Uhrzeit zurück. Der Proxy zählt gleitend und ist dadurch eher zu vorsichtig.

## Cache

| Was | Voreinstellung |
|---|---|
| Suchergebnisse | 15 Minuten |
| Neueste Einträge (RSS-Abgleich), Suche ohne Treffer | 5 Minuten |
| NZBs | 7 Tage, zusammen höchstens 1 GB (komprimiert), die ältesten fliegen zuerst |

Treffer aus dem Cache erreichen den Indexer nicht und zählen nicht gegen die Limits. Gleiche Anfragen zur selben Zeit gehen nur einmal hinaus. Fehler werden nie gespeichert. *Cache leeren* steht unter *Einstellungen*. Die Dateien liegen in `data/cache/`.

## Verhalten

- **Download-Links** in den Ergebnissen zeigen auf den Proxy und sind signiert. Der API-Key des Indexers steht nicht darin. Wer einen Link hat, kann das NZB ohne weiteren Key laden.
- **Caps** werden 24 Stunden gecacht und auch dann ausgeliefert, wenn der Indexer nicht erreichbar oder das Limit erreicht ist.
- **Fehler und Limits** des Indexers (z. B. HTTP 429 mit `Retry-After`) kommen unverändert beim Client an.
- **Interne Adressen:** Links und Weiterleitungen eines Indexers ins eigene Netz werden blockiert, außer der Indexer selbst liegt dort.
- **Protokoll:** die letzten 2000 Anfragen, ohne API-Keys.
- **Daten:** `data/proxy.db` (Rechte 600). Die API-Keys der Indexer stehen dort im Klartext.
- Port 5077 **nicht** ins Internet freigeben.

## Tests

```bash
cd newznab-proxy && python3 -m unittest -v
```
