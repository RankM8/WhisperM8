---
status: aktiv
stand: 2026-12-14
feature: GPT-Konten (mehrere ChatGPT-Konten im GPT-Backend)
---

# GPT-Konten (GPT-Backend)

Das GPT-Backend führt beliebig viele ChatGPT-Konten gleichzeitig. Jedes Konto
ist ein eigener Login des `claude-code-proxy` mit eigenem Credential-Store und
eigener Proxy-Instanz; jeder Claude-Chat trägt beim Anlegen den Stempel des
Kontos, über das er laufen soll. Der Wechsel kostet weder Re-Login noch einen
Neustart laufender Sessions.

Grundlagen des Backends selbst (Proxy-Binary, Mix-Router, Modellkatalog)
stehen in `CLAUDE.md` → *GPT-Backend* und im Plan
[`../../plans/claudex-gpt-backend/PLAN.md`](../../plans/claudex-gpt-backend/PLAN.md);
Entwurf und Verifikationsprotokoll der Konto-Fähigkeit in
[`../../plans/gpt-account-switcher.md`](../../plans/gpt-account-switcher.md).

## Zwei getrennte Logins — der wichtigste Punkt

Es gibt **zwei voneinander unabhängige ChatGPT-Anmeldungen**, und sie lassen
sich leicht verwechseln:

| Login | Store | Wer daran hängt |
|---|---|---|
| **GPT-Backend** (diese Seite) | Config-Dir des Proxys, darin `codex/auth.json` | Claude-Chats mit GPT-Modell, native `gpt`-Subagents, GPT-Modelle im `/model`-Picker, Diktat: Transkription „ChatGPT-Abo“ und Nachbearbeitung der Textmodi (aktives Konto) |
| **Codex-CLI** (`codex login`) | `~/.codex/auth.json` | Codex-Chats, Diktat-Nachbearbeitung für Task und Ultra-Prompt sowie als Rückfall, `whisperm8 agent`, ChatGPT-App |

Ein `codex login` stellt also **nicht** das GPT-Backend um, und ein Login in
den GPT-Backend-Einstellungen **nicht** die Codex-CLI. Die Trennung ist
gewollt (keine Token-Kollision zwischen Proxy und CLI, keine rotierende
Refresh-Familie in einem gemeinsamen Verzeichnis). Die [Limit-Übersicht](ui/README.md#kontolimits-in-der-fußzeile) fragt jeden Login einmal separat ab:
Ein gültiger CLI-Login darf einen fehlgeschlagenen Proxy-Abruf nicht verdecken. Nur wenn die live
abgefragte Konto-ID **und** die vom Dienst gelieferte Adresse übereinstimmen, zeigt sie die
Limits einmal mit allen Profilnamen und gegebenenfalls „Auch für Codex-CLI / Diktat“.
Eine Adresse kann zu mehreren Arbeitsbereichen gehören, ein Arbeitsbereich zu mehreren Personen.
Ein lokaler Sitzungsstand ohne sichere Zuordnung bleibt immer unter „Codex-CLI / Diktat“.

## Extra-Resets prüfen

Das Ticketsymbol unter **Limits** und die Zeile unter **Einstellungen → GPT-Backend → ChatGPT-Konten**
zeigen den Vorrat. Die Zeit neben einem Balken ist die **automatische** Rücksetzung dieses Fensters.
Bezahltes Guthaben (`credits`) ist kein Extra-Reset. Der vorhandene Leseabruf `wham/usage` liefert
in `rate_limit_reset_credits.available_count` gegebenenfalls eine eigene Anzahl. Nur eine explizite
0 bedeutet „keine mehr“. Bei einer fehlenden, kaputten oder nicht sicher zugeordneten Angabe steht
„—“ oder „kein aktueller Stand“. Lokale Codex-Verläufe liefern dafür keinen Beleg.

**Extra-Reset prüfen …** liest nur das gewählte Profil neu. Die Konto-ID der Antwort, die des
Profils und der verwendete Arbeitsbereich müssen zusammenpassen, ebenso die E-Mail-Adresse.
Kein Rückfall auf `main`, die Codex-CLI oder einen Cache. Der Dialog zeigt die gemeldeten Zeitfenster
mit Auslastung und regulärer Rücksetzung. Vor der Anleitung prüft er den Stand nochmals. Bei Änderungen
gilt die neue Vorschau und die alte Entscheidung verfällt. Abbrechen ist die Vorgabe.

**Einlösen nur beim Anbieter:** Codex 0.177.1 kennt `/usage` → „Redeem reset“. Der Befehl nutzt den
eigenen Codex-Login, nicht das markierte Proxy-Profil. Die Anzahl allein belegt weder Ablauf noch
Wirkung eines einzelnen Resets. Ein interner Verbrauchspfad im CLI-Programm ist kein gesicherter
Schreibvertrag für Proxy-Profile. Die App schickt keine Reset-Anfrage und bedient kein Terminal.
Vergleiche zuerst Konto **und** Arbeitsbereich. Kannst du sie nicht eindeutig prüfen, brich ab.
Prüfe dort Anzahl, Wirkung, alle betroffenen Limits und Ablauf. Bestätige höchstens **einen** Reset.
Kein Guthaben kaufen. Anschließend im Dialog **Limits erneut prüfen**. Nur der Anbieter bestätigt die
Einlösung. Auch ein abgelaufener Reset kann den Vorrat verringern.

Die Prüfung gilt fensterübergreifend. Nach Anzeige der Anleitung bleibt eine ungeklärte Einlösung
für dasselbe Konto auch nach Schließen des Dialogs während der App-Sitzung vorgemerkt. Bei unklarem
Ergebnis nicht nochmals einlösen. Die App kann keine Aktionen in externen Programmen verhindern.
Lokaler Entwurf: [Extra-Resets](../../design/extra-resets.html). Tests: `ExtraResetTests`,
Beispielansichten: `make snapshots ONLY=extra-reset`.

## Was ein Konto ist

- **`main`** ist der bisherige Default-Store des Proxys unter
  `~/.config/claude-code-proxy` (folgt `XDG_CONFIG_HOME`) und läuft auf dem
  Backend-Port (Standard 18765). Wer nie ein zweites Konto anlegt, merkt vom
  Feature nichts: Sessions ohne Stempel verhalten sich wie vorher.
- **Zusatzkonten** sind Unterordner von `~/.gpt-profiles/<name>`. Der Ordner
  wird dem Proxy als `CCP_CONFIG_DIR` mitgegeben; er legt darin seinen eigenen
  OAuth-Grant ab (`codex/auth.json`, eigene Refresh-Familie).
- **Angemeldet** heißt: die Auth-Datei des Profils existiert *und* trägt eine
  `accountId`. Das wird bewusst an der Datei geprüft, nicht an der Ausgabe von
  `codex auth status`: ein leeres Config-Dir lässt den Proxy still auf den
  Default-Store zurückfallen und dessen Konto melden. Meldet der Statusbefehl
  eine fremde Konto-ID, gilt das Profil als nicht angemeldet (Logzeile
  `gpt_profile_auth_fallback_detected`).
- **`.active`** in `~/.gpt-profiles` merkt sich das aktive Konto. Fehlt die
  Datei oder zeigt sie auf ein gelöschtes Profil, gilt `main`.
- **Kontometadaten** (E-Mail, Plan, `accountId`, Abrufzeitpunkt — keine
  Secrets) liegen als `whisperm8-account.json` im Profilordner, für `main`
  unter `~/.gpt-profiles/.main-account.json`, weil in fremden Tool-Verzeichnissen
  nichts geschrieben wird. Sie werden nur angezeigt, wenn ihre `accountId` zum
  aktuellen Grant passt.

Auch `main` startet inzwischen mit gesetztem `CCP_CONFIG_DIR` — auf genau den
Pfad, den der Proxy ohne die Variable nähme. Grund: ohne die Variable
bevorzugt der Proxy auf macOS den Keychain, dessen Schreibzugriff im
nicht-interaktiven Betrieb scheitert; refreshte Tokens landeten dann nie in
der Datei und die Limit-Anzeige las einen längst abgelaufenen Token. Mit der
Variable arbeitet der Proxy rein dateibasiert.

## Eine Proxy-Instanz je Konto

Ein Proxy-Prozess bedient genau ein Konto, also läuft je Konto eine eigene
Instanz. `main` bleibt auf dem Backend-Port; Zusatzkonten bekommen beim ersten
Start einen freien Port ab **Backend-Port + 10** (Suchfenster 40 Ports, Router-
und main-Port ausgespart). Die Zuordnung lebt nur im Speicher der App — die
Sessions selbst kennen ohnehin nur den Router-Port (Standard 18766).

Gestartet wird eine Instanz beim Aktivieren des Kontos und spätestens beim
Start eines Chats, der darauf gestempelt ist. Ein Profil ohne eigene
Auth-Datei wird **nie** gestartet; ein Chat auf einem abgemeldeten Profil
startet stattdessen über `main`. Beim Beenden der App, beim Abschalten des
Backends und über „Proxy stoppen" werden alle selbst gestarteten Instanzen
mitbeendet; ein von Hand gestarteter main-Proxy wird weiterhin nur geprüft,
nie adoptiert.

## Bedienung

### Konto anlegen und anmelden

Einstellungen → **GPT-Backend** → Abschnitt **„Konto hinzufügen"**: Name
eingeben (ASCII-Buchstaben, Ziffern, `-`, `_`; `main` ist reserviert) und
**„Anlegen & anmelden…"**. Der Gerätecode erscheint daraufhin mit URL und
Kopier-Knopf in der Kontoliste darüber. In den ChatGPT-Sicherheitseinstellungen
muss die Autorisierung per Gerätecode erlaubt sein.

Wichtig beim zweiten Konto: Ist im Browser bereits ein anderes ChatGPT-Konto
angemeldet, landet der Login stillschweigend wieder dort — dann ein
Inkognito-Fenster verwenden. WhisperM8 vergleicht nach dem Login die neue
Konto-ID mit allen anderen Profilen und warnt, wenn dasselbe Konto ein
zweites Mal verbunden wurde.

Ein bereits vorhandenes Profil meldet man über den Knopf **„Anmelden…"** in
seiner Zeile oder über **⋯ → Neu anmelden…** an.

### Konto aktiv setzen

Der Radioknopf links in der Kontozeile bestimmt das Konto für **neu
gestartete** Chats. Nach dem Klick fährt WhisperM8 die zugehörige Proxy-Instanz
gleich hoch (die Zeile zeigt dann „Proxy-Instanz auf Port …"), damit der erste
Chat nicht in den 503-Wiederholversuch läuft. Laufende Chats bleiben
unverändert.

### Bestehende Chats umstellen

Kontextmenü eines Chats (oder einer Mehrfachauswahl) → **„GPT-Konto"** →
Konto wählen. Das Menü gibt es nur für interaktive Claude-Chats bei
aktiviertem GPT-Backend; nicht angemeldete Konten sind ausgegraut. Anders als
beim Claude-Konto zieht dabei **kein Transcript um** — gesetzt wird nur der
Stempel, und der wirkt, wie das Menü auch schreibt, **beim nächsten Start des
Chats**. Ein Hot-Switch laufender Chats existiert noch nicht.

### Abmelden und entfernen

Im ⋯-Menü der Kontozeile, beides mit Rückfrage. **Abmelden** verwirft den
Grant des Profils und stoppt seine Instanz; war es das aktive Konto, fällt die
Auswahl auf `main` zurück, und Chats mit diesem Stempel laufen beim nächsten
Start über das Hauptkonto, bis das Konto wieder angemeldet ist. **Entfernen**
(nicht für `main`, nicht für das aktive Konto) löscht das ganze
Profilverzeichnis, bricht einen laufenden Login des Profils ab und stellt alle
darauf gestempelten Chats auf `main` um. Während ein Gerätecode-Login läuft,
sind Radio, Abmelden und Entfernen gesperrt — der Proxy erlaubt nur einen
Login gleichzeitig.

## Wo das Konto sichtbar wird

- **Settings-Sektion „ChatGPT-Konten (GPT-Backend)"** — je Konto: Radio für
  „aktiv", Name, Plan-Badge (Pro, Pro Lite, Plus, Team, …), `main`-Badge,
  E-Mail (ersatzweise die letzten Stellen der Konto-ID), Port der laufenden
  Instanz, Balken für die Fenster und modellgescopten Zusatzlimits und bei
  erschöpftem Kontingent „Gesperrt — Kontingent erschöpft · frei ab …" (Reset
  des vollen Fensters). Der Knopf **„Limits aktualisieren"** holt die Werte
  aller angemeldeten Konten parallel neu.
- **Limits** (Fußzeile der Sidebar) — eine Liste mit Claude, GPT-Backend und
  Codex-CLI / Diktat. Ist das Backend aus, gibt es keinen Proxy-Abruf. Ist nur
  die Profilfunktion aus, kommt vom Backend ausschließlich `main` infrage.
- **Statuszeile im Terminal** — solange ein GPT-Modell läuft, steht hinter dem
  Claude-Konto das GPT-Konto der Session als gelbes `⇄gpt:<name>`, für das
  Hauptkonto dezent `⇄gpt:main`. Bei Claude-Modellen erscheint der Zusatz
  nicht. Der Zusatz `gpt:` ist Absicht: „main" allein wäre von Git-Branch und
  Claude-Konto nicht zu unterscheiden.
- **CLI** — `whisperm8 chats show --json` führt das Konto unter
  `detail.gptProfileName` (`null` = `main`).

## Wie das Routing funktioniert

1. **Stempel beim Anlegen.** Jede neue Claude-Session bekommt das aktive Konto
   als `gptProfileName` (`nil` = `main`) — auch ohne GPT-Modell, damit ein
   späterer `/model`-Wechsel auf GPT das Konto trifft, das beim Anlegen aktiv
   war. Codex-Sessions und Background-Agents bekommen immer `nil`. Ein Fork
   erbt den Stempel der Quelle.
2. **Header beim Start.** Der Kommandobauer setzt beim Spawn
   `ANTHROPIC_CUSTOM_HEADERS` auf `X-WhisperM8-GPT-Profile: <name>` — **immer**,
   für das Hauptkonto ausdrücklich `main`. Die Variable ist ab da eingefroren,
   der Stempel also session-stabil: auch ein main-Chat folgt keinem späteren
   Kontowechsel. Subagents erben das Environment und damit das Konto ihrer
   Elternsession. Ein geerbtes `ANTHROPIC_CUSTOM_HEADERS` oder `CCP_CONFIG_DIR`
   aus der Shell, die WhisperM8 gestartet hat, wird vorher entfernt. Zeigt der
   Stempel auf ein entferntes oder abgemeldetes Profil, lautet der Header
   `main` (Logzeile `gpt_profile_unavailable_fallback_main`).
3. **Auflösung im Router.** Der Mix-Router liest den Header, sucht den Port
   der Instanz (`main` → Backend-Port) und entfernt den Header **vor jedem**
   Upstream — Anthropic bekommt ihn nie zu sehen. Header mit ungültigem
   Profilnamen gelten als nicht gesetzt.
4. **Kein Header?** Das betrifft nur Sessions von vor dem Update oder extern
   gestartete Prozesse mit Router-URL. Dann gilt das **aktive** Konto, nicht
   stur `main`, damit ein alter Chat nicht gegen ein erschöpftes Konto läuft,
   obwohl der Nutzer längst gewechselt hat.
5. **Instanz läuft nicht?** Ist das Profil angemeldet, antwortet der Router mit
   `503` („GPT-Konto ‚x' ist nicht verbunden …") und stößt den Start im
   Hintergrund an — pro Profil nur einen gleichzeitig, Fehler landen im Log
   (`gpt_profile_instance_start_failed`). Der nächste Versuch kommt durch. Ist
   das Profil abgemeldet, sagt die 503-Meldung genau das
   (`gpt_profile_not_logged_in`), ohne Startversuch. Ein stiller Rückfall auf
   ein anderes Konto findet im Router nicht statt.

## Kill-Switches

| Schalter | Wirkung |
|---|---|
| `defaults write com.whisperm8.app gptAccountProfilesEnabled -bool NO` | Konto-Profile aus: ein Proxy, ein Konto (der Default-Store), Stempel werden beim Start ignoriert, der Router ignoriert den Header. Die Settings-Seite zeigt wieder die alte Sektion „ChatGPT-Konto" mit dem einzelnen Device-Login, das Kontextmenü „GPT-Konto" entfällt, `main` läuft wieder ohne `CCP_CONFIG_DIR`. |
| Schalter „GPT-Backend aktivieren" (Settings → GPT-Backend) | Aus: alle Claude-Chats verbinden sich direkt mit Anthropic, GPT-Stempel vorhandener Sessions bleiben ungenutzt. |

## Neue Modelle und Proxy-Version

Ein GPT-Modell erscheint in WhisperM8 nur, wenn es der Codex-Katalog
(`~/.codex/models_cache.json`) **und** der laufende Proxy (`GET /v1/models`)
kennen. Bis v0.1.47 hatte der Proxy eine fest eingebaute Modellliste, jedes
neue Modell brauchte also ein Proxy-Update. Ab v0.1.48 (Upstream #130)
ergänzt der Proxy diese Liste zur Laufzeit aus `$CODEX_HOME/models_cache.json`,
sonst aus `$HOME/.codex`. Aufgenommen werden Einträge mit
`supported_in_api: true`, gelistet werden nur die mit `visibility: list`.

Zusatzkonten laufen mit `HOME` = Profilordner (siehe unten) und fänden dort
keinen Katalog. Deshalb setzt `launchEnvironment(forProfile:)` für jede
selbst gestartete Instanz `CODEX_HOME` auf den Katalog-Ordner der App. Das ist
dieselbe Datei, die auch Router und Picker lesen. Ein in
der Login-Shell gesetztes `CODEX_HOME` wird dafür bewusst überschrieben, sonst
läsen Proxy und App verschiedene Kataloge. Ohne diese Zeile böte die App ein neues Modell
an (die Modellliste kommt vom main-Proxy), die Instanz des Zusatzkontos
lehnte es aber als unbekannt ab. Der Proxy liest aus `CODEX_HOME` nur
`models_cache.json`, sein Login kommt aus `CCP_CONFIG_DIR`.

**Eigene Kopie des Katalogs (seit 14.12.2026).** Router, Picker und Proxys
lesen nicht mehr `~/.codex/models_cache.json` selbst, sondern
`~/Library/Application Support/WhisperM8/codex-home/models_cache.json`
(`CodexModelCacheMirror`). Grund ist der Vorfall vom 13.12.2026: Die
ChatGPT-App bringt eine eigene Codex-CLI mit (dort 0.177.1), Homebrew hatte
0.153.4. Beide schreiben dieselbe Datei, und der Server liefert jeder Version
nur die Modelle, die sie kennt. Ein Start der alten Version ließ gpt-6.1 bis
gpt-6.3 aus der Datei verschwinden, Router und Proxy lehnten laufende Chats mit
„400 Invalid GPT model identifier“ ab. Die Kopie übernimmt die Quelle nur, wenn
sie von derselben oder einer neueren `client_version` stammt, oder wenn die
Kopie mehr als 14 Tage älter ist (`fetched_at`), damit kein verwaister Stand
ewig gilt. Abgeglichen wird, sobald sich die Quelle ändert (Router pro Anfrage
über den Stat-Cache, `CodexModelCatalogWatcher`, jeder Proxy-Start).
`codex_model_cache_kept_newer` im Log zeigt, dass eine ältere Version die
Quelle überschrieben hat. Nach einer Änderung holt der Watcher die Modell-Liste
des main-Proxys neu, der Router-Dienst zusätzlich jede Minute.

**Stand 18.11.2026 (WM8-133, GPT 6.2 Sol und Astra):** v0.1.48 gibt es nur
als Tag, nicht als Release mit Programmdatei. Sie wird deshalb aus dem Tag
gebaut und von Hand in `~/Library/Application Support/WhisperM8/bin/`
gelegt, zusammen mit dem Versionsstempel `claude-code-proxy.version` =
`0.1.48`. Das Auto-Update vergleicht `releases/latest` mit diesem Stempel
und installiert nur echte Upgrades, setzt eine 0.1.48 also nicht auf 0.1.47
zurück. **Ohne Stempel** gälte das Binary als nicht installiert, und das
Auto-Update legte beim nächsten App-Start 0.1.47 darüber. Erscheint später
ein Release ab 0.1.49, ersetzt es die selbst gebaute Datei wie gewohnt.
Die bekannte Version für die Ersteinrichtung bleibt 0.1.42, weil nur echte
Releases mit Prüfsumme gepinnt werden.

Welche Modelle WhisperM8 dann anbietet, folgt ohne Codeänderung aus dem
Katalog: 6.2 Sol (Standardfenster 500k) und 6.2 Astra (272k) gehören mit
`max_context_window` 872k zur 1M-Klasse und tragen das 900k-Profil; beide
haben die Fast-Stufe. `auto` zeigt danach auf `gpt-6.2-sol` (höchste
Version, kleinste `priority`). Das 900k-Profil ist für 6.2 bisher nicht
gemessen (bei GPT 6 Astra: 905.911 Tokens am 06.09.2026). Die
Statistik-Preistabelle (`ModelPricing`) kennt 6.2 noch nicht, solche Chats
erscheinen dort ohne Preis.

Der Austausch wirkt erst, wenn jede Instanz mit der neuen Datei neu
gestartet ist. Der Proxy wird zur Laufzeit nie neu gestartet. Mit „Neustart
ohne Chatverlust“ übernimmt die App nach dem Neustart lebende Proxys aus
dem Register (`gpt-proxies.json`), und der Waisen-Guard ersetzt sie nicht.
Eine so übernommene Instanz läuft also mit der alten Version weiter, bis
sie gestoppt wird (Einstellungen → GPT-Backend → „Proxy stoppen“, nur wenn
gerade kein GPT-Chat arbeitet).

## Lange Antworten und Kompaktierung

Die CLI kann eine Zusammenfassung im Hintergrund vorbereiten und bei `/compact`
auf den laufenden Versuch warten. Sie fordert unter anderem technische Details,
Code und ausdrücklich zu erhaltende Anweisungen an. Auch die Ausgabe kann daher
lange dauern. Aus der Größe einer Anfrage oder dem Zeitpunkt allein lässt sich
weder ihr Zweck noch eine Wiederholung sicher ableiten.

Der Mix-Router behandelt deshalb alle GPT-Anfragen an `/v1/messages` mit
`stream: true` gleich, unabhängig vom Startmodell der Sitzung. Vorher beendete
`timeoutIntervalForResource` auch aktive Antworten nach zehn Minuten.
`GPTStreamWatch` unterscheidet jetzt drei Fälle:

* Nicht leere Text-, Denk- und Tool-Eingabedeltas geben dem Strom wieder zehn
  Minuten Zeit. Pings, Kommentare, leere Blöcke und reine Netzwerkaktivität
  zählen nicht. Ohne Fortschritt gilt die Frist ab dem Start der Anfrage.
* Nach insgesamt 20 Minuten endet der Versuch auch bei laufender Ausgabe.
  Der Router wiederholt ihn nicht. Beim Wechsel der Router-Generation bleibt
  genug Zeit zum Auslaufen. Native Modelle und nicht gestreamte Anfragen
  behalten ihre bisherigen Fristen.
* Bei HTTP 200 mit `text/event-stream` braucht es `message_stop` und ein
  fehlerfreies Transportende. Nach einem bereits versandten Kopf bekommt der
  Client bei einem Fehler keinen abschließenden HTTP-Nullblock. Nur die enge
  Overflow-Probe darf vor dem Versand einen eindeutigen Kontextfehler in HTTP
  400 übersetzen. `max_tokens` bleibt als eigener Stoppgrund für die CLI erhalten.

`gpt_stream_end` meldet das Ergebnis, den Kopfstatus, Laufzeit, Zeit bis zum
ersten Delta (`-1` bei keinem), Zeit seit dem letzten Fortschritt, Anzahl der
Deltas und Textbytes. `sdkRetry` ist nur bei
positivem `x-stainless-retry-count` wahr. Ein neuer Versuch der CLI kann auch
ohne diesen Hinweis starten. Die Meldung enthält keine Texte oder Kennungen.

Der Router kürzt weder Verlauf noch Antwort und ändert weder Modell noch
Denkstufe. Er aktiviert keine zweite Kompaktierung im Proxy. Der prozessweite
Deckel `CLAUDE_CODE_AUTO_COMPACT_WINDOW` bleibt wegen nativer 1M-Modelle in
Mischsitzungen bei 1M. Das gesonderte GPT-Profil ist keine Zusicherung des
Upstreams: Das 900k-Profil kann über dem Katalogwert des Modells liegen.

## Bekannte Grenzen

- **Limit-Anzeige kann leer bleiben.** Die Balken stammen vom
  `wham/usage`-Endpunkt, abgefragt mit dem Access-Token aus der Auth-Datei des
  Profils. Schlägt das fehl, steht dort „Limits nicht abrufbar — Token in der
  Datei veraltet"; die Instanz arbeitet trotzdem weiter, nur die Anzeige fehlt.
  Abhilfe: ⋯ → Neu anmelden…
- **Kein Hot-Switch.** Das Umstellen eines Chats wirkt erst beim nächsten
  Start, weil der Konto-Header beim Spawn eingefroren wird.
- **CLI ohne Konto-Flag.** `whisperm8 chats new` kennt kein `--gpt-account`,
  `chats list` zeigt keine Konto-Spalte. Lesbar ist das Konto bisher nur über
  `chats show --json`.
- **Erschöpftes Kontingent.** Ältere Proxy-Versionen wiederholten intern
  rund 170 Sekunden, bevor ein 429 kam. Laut Upstream schlägt ein
  erschöpftes Kontingent seit v0.1.40 sofort mit 429 und `retry-after` fehl
  (raine/claude-code-proxy#139); mit v0.1.47 live noch nicht nachgeprüft.
  Eine eigene Limit-Erkennung im Router gibt es nicht.
- **Background-Agents (`claude --bg`) laufen immer über `main`.** Der
  Launch-Guard ist dort portbasiert; ein Konto-Stempel wäre eine Lüge.
- **Login-Zustand lebt in der Settings-Seite.** Wer während eines
  Gerätecode-Logins die Seite verlässt, sieht den Code beim Zurückkommen
  nicht mehr; der Login-Prozess läuft weiter, und die Konto-Aktionen bleiben
  solange gesperrt. Im Zweifel den Login über ⋯ → Neu anmelden… erneut starten.
- **Proxy-Logs je Konto.** `CCP_CONFIG_DIR` allein hängt das
  State-Verzeichnis nicht um. Weil Zusatzprofile aber mit `HOME` =
  Profilordner laufen, schreibt jede Zusatzinstanz ihr eigenes Log nach
  `~/.gpt-profiles/<name>/.local/state/claude-code-proxy/`, main nach
  `~/.local/state/claude-code-proxy/`.
- **Transport HTTP für alle Instanzen** (seit 05.11.2026). Der Proxy nimmt
  bis v0.1.47 WebSocket als Standard; darüber kamen 401-Wellen und Abbrüche
  nach rund 177 s (Upstream #73, #172). Die HTTP-Einstellung stand bisher nur
  per Hand in der main-Config, Zusatzkonten liefen deshalb über WebSocket.
  Jetzt setzt `launchEnvironment(forProfile:)` `CCP_CODEX_TRANSPORT=http` für
  jede selbst gestartete Instanz; ein bewusst in der Login-Shell gesetzter
  Wert bleibt stehen. Zwei Folgen: Es greift erst beim nächsten Start der
  Instanz (laufende Instanzen behalten ihren Transport, App-Neustart oder
  „Proxy stoppen“ hilft). Und die Variable überstimmt im Proxy jeden
  `transport`-Eintrag in einer `config.json`, auch den Standard `auto` mit
  HTTP-Rückfall, den der Upstream ab v0.1.48 einführt. Wer `auto` oder
  WebSocket will, setzt `CCP_CODEX_TRANSPORT` selbst in der Login-Shell.

## Schlüsseldateien

- `WhisperM8/Services/AgentChats/GPTAccountProfiles.swift` entdeckt Profile, liest `accountId` und Kontometadaten, verwaltet das aktive Profil und liefert den `CCP_CONFIG_DIR`-Override.
- `WhisperM8/Services/AgentChats/ClaudeCodeProxyManager.swift` hält die Instanz-Registry je Profil, vergibt Ports, startet und stoppt Instanzen und führt Auth-Status, Device-Login und Logout pro Konto aus.
- `WhisperM8/Services/AgentChats/ClaudeGPTMixRouter.swift` wertet den Profil-Header aus, entfernt ihn vor den Upstreams und beantwortet fehlende Instanzen mit 503.
- `WhisperM8/Services/AgentChats/AgentCommandBuilder.swift` setzt den Konto-Header beim Spawn über `ANTHROPIC_CUSTOM_HEADERS`.
- `WhisperM8/Services/AgentChats/AgentSessionStore.swift` stempelt neue Sessions auf das aktive Konto und schreibt Umstellungen bestehender Chats.
- `WhisperM8/Models/AgentChat.swift` trägt den Session-Stempel `gptProfileName`.
- `WhisperM8/Views/Settings/Pages/GPTAccountsSection.swift` rendert Kontoliste, Gauges, Device-Login und Verwaltungsmenü auf der GPT-Backend-Seite.
- `WhisperM8/Views/Settings/Pages/GPTBackendSettingsPage.swift` bindet die Sektion ein und hält Status, geführte Einrichtung und Konfiguration des Backends.
- `WhisperM8/Views/AgentChatsView+GPTAccount.swift` baut das Kontextmenü „GPT-Konto" für Einzel- und Mehrfachauswahl.
- `WhisperM8/Views/AgentUsagePopovers.swift` zeigt die Konten aus `WhisperM8/Services/AgentChats/AccountUsageOverview.swift`.
- `WhisperM8/Services/AgentChats/CodexUsageReader.swift` enthält den `CodexUsageFetcher`, der Plan, E-Mail und Wochenlimits holt — wahlweise aus dem Codex-Home oder aus dem Store eines Profils.
- `WhisperM8/Resources/whisperm8-statusline.sh` liest den Konto-Header aus dem Environment und zeigt `⇄gpt:<name>`.
- `Tests/WhisperM8Tests/GPTAccountProfilesTests.swift` und `Tests/WhisperM8Tests/GPTAccountRoutingTests.swift` decken Discovery, Validierung, Header-Injektion und Routing ab.

## Verwandte Bereiche

- [`../settings/`](../settings/) ordnet die Seite **GPT-Backend** in die Settings-Navigation ein (Gruppe *Claude Code*).
- [`../agent-chats-cli.md`](../agent-chats-cli.md) beschreibt das Claude-Konto-Pendant für `whisperm8 chats new` und den Account-Umzug bestehender Chats.
- [`sub-agents/workflows.md`](sub-agents/workflows.md) beschreibt die nativen `gpt`-Subagents, die das Konto ihrer Elternsession erben.

## Keywords

GPT-Konten, ChatGPT-Konten, GPT-Backend, Konto-Profil, Account-Switcher,
mehrere ChatGPT-Konten, Proxy-Login, `claude-code-proxy`, `CCP_CONFIG_DIR`,
`~/.gpt-profiles`, `.active`, `codex/auth.json`, `whisperm8-account.json`,
`.main-account.json`, `codex login`, Device-Code-Login, Gerätecode,
Inkognito-Fenster, Konto anlegen, Konto aktivieren, Abmelden, Entfernen,
Wochenlimit, Kontingent, `wham/usage`, Plan-Badge, Pro Lite, Limit erschöpft,
Token veraltet, Usage-Popover, Statuszeile, `⇄gpt`, Kontextmenü GPT-Konto,
Session-Stempel, `gptProfileName`, `X-WhisperM8-GPT-Profile`,
`ANTHROPIC_CUSTOM_HEADERS`, `CODEX_HOME`, `models_cache.json`, Proxy v0.1.48, GPT 6.2, Mix-Router, Router-Port, Backend-Port,
Proxy-Instanz, 503, 429, `gptAccountProfilesEnabled`,
`claudeGPTBackendEnabled`, `GPTAccountProfiles`, `GPTAccountsSection`,
`ClaudeCodeProxyManager`, `ClaudeGPTMixRouter`, `CodexUsageFetcher`,
`gpt_profile_auth_fallback_detected`, `gpt_profile_missing`,
`gpt_profile_invalid_name`, `gpt_profile_proxy_started`,
`gpt_profile_proxy_unavailable`, `gpt_profile_not_logged_in`,
`gpt_profile_instance_start_failed`, `gpt_profile_unavailable_fallback_main`.

## Betriebswissen aus CLAUDE.md

*Am 19.10.2026 wörtlich aus der Projekt-CLAUDE.md übernommen (LR-DOK-008); dort stehen nur noch die Arbeitsregeln. Beim nächsten Überarbeiten dieser Seite in den Fließtext einarbeiten.*

- **GPT-Backend, Proxy und Modellwahl**: Proxy ist Upstream `raine/claude-code-proxy` (Managed Download nach `~/Library/Application Support/WhisperM8/bin/`, known-good gepinnt, beim App-Start automatisch auf das neueste Release gehoben, SHA über das Release-Sidecar; Kill-Switch `defaults write com.whisperm8.app claudeCodeProxyAutoUpdateEnabled -bool NO`). Ein PATH-Binary hat nur ab `ClaudeCodeProxyBinaryInstaller.minimumVersion` Vorrang (Vorfall 2026-09-08: Homebrew 0.1.21 gewann gegen alles). **Waisen-Schutz** (`ClaudeCodeProxyOrphanGuard`): `make kill`/`make dev` beenden die App per SIGTERM ohne `willTerminate`, der selbst gestartete Proxy überlebt als Waise (PPID 1) und wurde von der neuen App weiterbenutzt — Binary-Wechsel und Auto-Update griffen nie. Beim App-Start wird eine Waise namens `claude-code-proxy` mit anderem Binary oder älter als dessen letzte Änderung beendet — mit aktiver ChatGPT-Abo-Transkription auch eine, der die Transkriptions-Route fehlt (`reason=transcription_route_missing`, Probe ohne Upstream-Aufruf: 415 = Route da, 404 = fehlt); ein im Terminal gestarteter Proxy (Elternprozess Shell) bleibt. Jede selbst gestartete Instanz bekommt `CCP_CODEX_TRANSCRIPTIONS_API=1` (Env-Aufbau zentral in `launchEnvironment(forProfile:)`). Angeboten wird nur die Schnittmenge aus Codex-Katalog (`~/.codex/models_cache.json`) und `GET /v1/models` des laufenden Proxys (`ClaudeCodeProxyModelRegistry`) — so bietet nie ein Picker, Stempel oder `gpt.md` ein Modell an, das der Proxy ablehnt. Der WhisperM8-Proxy-Fork (06.–23.09.2026) ist damit abgelöst. **Welches Modell ein neuer Claude-Chat nutzt, entscheidet Claude Code** (`/model` + Enter speichert den Default im Profil); WhisperM8 stempelt `--model` nur beim ausdrücklichen „Neuer GPT-Chat". Das frühere Feld „Standard-Modell für neue Claude-Chats" stempelte jeden Chat und hebelte `/model` aus — entfernt. Kein Haiku-Ersatz und kein Tool-Concurrency-Deckel mehr: Hintergrundaufgaben, Web Search, Fetch und Claudes native Titel laufen über echtes Haiku (der Router reicht `claude-*` an Anthropic durch).
- **Claude-Modellliste trotz Router** (seit 10.11.2026): Mit `ANTHROPIC_BASE_URL` auf dem lokalen Router hielt Claude Code die Sitzung für ein fremdes Gateway. Es schaltete deshalb die Modellliste vom Server ab (Debug-Log: `[servedCatalog] off (not_first_party)`). Der Picker zeigte dann nur die alte Bootstrap-Option aus `additionalModelOptionsCache` in `<profil>/.claude.json`, also „Fable 5.1“ statt Fable 5.2. Das Router-Env setzt jetzt zusätzlich `_CLAUDE_CODE_ASSUME_FIRST_PARTY_BASE_URL=1`. Das stimmt, weil der Router alles außer GPT unverändert an Anthropic durchreicht. Geprüft mit CLI 2.1.322: Picker mit Fable 5.2 und GPT-Eintrag, `fable` löst auf `claude-fable-5-2` auf, GPT-Anfragen und `/context` (900k) unverändert, der Neuabruf der Liste läuft über den Router. Die Variable ist CLI-intern. Entfällt sie in einer späteren Version, kommt nur das alte Picker-Verhalten zurück. Notlösung ohne Update: `/model claude-fable-5-2`. `LoginShellEnvironment` entfernt die Variable aus geerbtem Env.
- **GPT-Konto-Profile** (seit 2026-09-23, `GPTAccountProfiles.swift`, Plan `docs/plans/gpt-account-switcher.md`): Mehrere ChatGPT-Konten im GPT-Backend, Bedienmodell wie „Claude Accounts". **Zwei getrennte Logins auf der Maschine:** Der Proxy hat einen EIGENEN OAuth-Grant (`~/.config/claude-code-proxy/codex/auth.json`), `codex login` (`~/.codex/auth.json`) stellt nur Codex-CLI, Diktat, `whisperm8 agent` und ChatGPT.app um — Vorfall 2026-09-16: Popover zeigte das neue CLI-Konto, GPT-Sessions liefen weiter gegen das gesperrte Proxy-Konto. Zusatzkonten leben je in `~/.gpt-profiles/<name>/` (= `CCP_CONFIG_DIR`), `main` = Default-Store; eingeloggt zählt NUR eine eigene `codex/auth.json` mit `accountId`, weil der Proxy bei fehlender Datei still auf den Default-Store zurückfällt (reproduziert). **Zusatzprofile laufen deshalb mit `HOME` = Profil-Ordner** (seit 08.10.2026): Der Proxy liest als Altlast `$HOME/.config/claude-code-proxy/codex/auth.json` — das ist der main-Store —, und `clear_auth` löscht beide Dateien; ohne eigenes `HOME` meldete „Abmelden" eines Zusatzkontos (oder ein abgelehnter Refresh) main auf Disk mit ab. Der `ClaudeCodeProxyManager` startet je Zusatzprofil eine eigene Instanz (`ensureRunning(profile:)`, Ports ab Backend-Port + 10), Sessions tragen den Stempel `gptProfileName` und nennen ihr Konto per `ANTHROPIC_CUSTOM_HEADERS` (`X-WhisperM8-GPT-Profile`, beim Spawn eingefroren, Subagents erben es) — **immer, auch `main` ausdrücklich** (Review-Blocker 2026-09-23: ohne Header folgte ein main-Chat dem aktiven Profil); der Mix-Router leitet danach an die Instanz, entfernt den Header vor jedem Upstream und antwortet 503 + asynchronem Start (pro Profil einer), wenn die Instanz fehlt. Nur Requests ohne Header (Sessions von vor dem Update) gehen an das aktive Profil. Profilnamen sind ASCII-alnum + `-_`; ein entferntes/abgemeldetes Profil fällt beim Launch auf `main` zurück. `LoginShellEnvironment` strippt `ANTHROPIC_CUSTOM_HEADERS` und `CCP_CONFIG_DIR` aus dem geerbten Env. UI: Sektion „ChatGPT-Konten" auf der GPT-Backend-Seite, Popover-Block je Konto, Kontextmenü „GPT-Konto". Usage pro Konto liest den Datei-Token des Stores — ein 401 heißt meist „Proxy hat im Speicher refresht, Datei veraltet", die Instanz läuft trotzdem. Bei Limit hängt der Proxy ~170 s in Retries, bevor 429 kommt (Slice 5 offen). Kill-Switch: `defaults write com.whisperm8.app gptAccountProfilesEnabled -bool NO`.
- **Hauptkonto tauschen** (seit 08.10.2026, ⋯-Menü „Make Main Account…" bzw. „Zum Hauptkonto machen…"): `main` ist kein Zeiger, sondern das Default-Verzeichnis (`~/.claude` bzw. Default-Store des Proxys) — dort laufen Terminal-`claude`, `claude --bg` und alle ungestempelten Chats. Ein totes Konto in main ließ sich bisher weder ersetzen noch entfernen. Der Login des Profils wird nach main **verschoben, nie kopiert** (zwei Stores mit derselben Refresh-Familie entwerten sich beim ersten Refresh gegenseitig), der alte main-Login ist danach weg, das Profil verschwindet. Claude (`ClaudeAccountProfiles+Promote`): Keychain-Secret + `oauthAccount` in `~/.claude.json` (Rest der Datei bleibt), `projects/` und `file-history/` werden in main gemischt (gleichnamige Dateien wie `memory/MEMORY.md` nie überschrieben, sie gehen mit dem Profil-Ordner in den Papierkorb), Stempel → `nil`; gesperrt, solange ein Chat des Profils läuft. GPT (`GPTAccountProfiles.promoteToMain` über `ClaudeCodeProxyManager.replaceMainGrant`): Profil-Instanz und main-Proxy werden vor dem Datei-Tausch beendet (sonst schriebe einer seinen alten Grant zurück), main startet danach neu; ein extern gestarteter main-Proxy blockiert. Laufende Chats mit eingefrorenem Profil-Header leitet der Router per In-Memory-Alias (`GPTPromotedProfiles`) an main.
- **Router als eigener Dienst** (Labs `restartKeepsChatsEnabled`, ab Werk aus, im Bau seit 12.11.2026, Paket 3 aus [neustart-ohne-chatverlust.md](../../plans/neustart-ohne-chatverlust.md)): Mit Schalter an läuft der Mix-Router nicht mehr in der App, sondern als Prozess `WhisperM8 gpt-router --root <Application Support>/WhisperM8/gpt-router --port <Router-Port>` auf BSD-Sockets. Er überlebt App-Neustarts. Die App findet ihn über `router.sock` (Ordner 0700), übernimmt ihn bei gleichem Build und startet bei anderem Build eine neue Generation mit `--take-over`: Die alte hält an, reicht den lauschenden Socket per `SCM_RIGHTS` weiter, schließt ihn erst nach dem `ack` der neuen und bringt laufende Antworten zu Ende. Den Socket bekommt nur dasselbe Programm gleicher Herkunft: Code-Signatur der Gegenseite über `LOCAL_PEERTOKEN` bei jeder Nachricht, dazu im Handshake Test-Instanz-Ordner und Test-Upstreams (die es nur im Debug-Build gibt); `--root` muss der Ordner der App sein. Scheitert eine Übernahme, ersetzt die App den Dienst geordnet. Stirbt der Dienst, startet ihn die App neu (kqueue); hält ein Dienst ohne erreichbaren Steuer-Socket den Port, beendet sie ihn (gleiche UID, gleiches Programm, Argument `gpt-router`). `gptRouter.startProfile` wirkt nur im Dienst-Modus mit Backend und Profilen an und startet nur die Profil-Instanz. Profil-Ports und beförderte Profile liest er aus `gpt-proxies.json` (Proxy-Register: PID, Startzeit, Port, Programm je Instanz; nur mit Schalter an geschrieben), fehlende Instanzen startet die App auf seine Bitte (`gptRouter.startProfile` über den Control-Socket). Nach einem Neustart übernimmt die App lebende Proxys aus dem Register; der Waisen-Guard ersetzt sie nie. Der Schalter wirkt ab dem nächsten App-Start, ein Dienst aus einem Lauf mit Schalter an wird beim Start ohne Schalter freigegeben. `make kill` und `test-instance.sh stop` nehmen den Dienst aus. Leerlauf-Frist: Die Aufsicht hält eine `attach`-Verbindung zum Steuer-Socket; ist 30 Minuten lang keine App verbunden und läuft keine Anfrage, beendet sich der Dienst geordnet (Status-Feld `attached`). `stop()` (Stop-Knopf, echtes Beenden) wartet nicht auf den Dienst. Log: `gpt-router/gpt-router.log`. Code: `ClaudeGPTRouterService`, `ClaudeGPTRouterServiceSupervisor`, `ClaudeGPTRouterHost`, `ClaudeGPTRouterPeerCheck`, `ClaudeGPTRouterServiceReaper`, `ClaudeCodeProxyManager+Register`.
