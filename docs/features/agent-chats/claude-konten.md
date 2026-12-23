---
status: aktiv
updated: 2026-12-12
description: Claude-Konten in Agent Chats — Konto neuer Chats, Login-Frist und Erneuerung, Limit-Zurücksetzungen, Hauptkonto tauschen, gemeinsames Memory, Kontowechsel ohne Stoppen, MCP-Angleich.
---

# Claude-Konten

Mehrere Claude-Konten über eigene `CLAUDE_CONFIG_DIR`-Profile; Gegenstück für ChatGPT: [gpt-konten.md](gpt-konten.md).

## Welches Konto ein neuer Chat bekommt

Neue Claude-Chats starten im Konto, das unter Einstellungen → Konten aktiv ist (Datei `~/.claude-profiles/.active`,
fehlt sie, ist es `main`). Das gilt für die Oberfläche wie für `whisperm8 chats new`; dort wählt `--account <profil>`
ein anderes angemeldetes Konto, auch `main`. Die CLI prüft das Konto vor dem Anlegen und bricht ab, wenn es fehlt,
abgemeldet ist oder sein Login abgelaufen ist — kein stiller Rückfall auf `main`. Ausnahmen: Background-Agenten laufen
immer in `main`, ein Fork erbt das Konto der Quelle, ein Resume bleibt im Konto des Chats. Umziehen bestehender Chats
und das Ablesen des Kontos (`list`/`show --json`, Feld `account`): [agent-chats-cli.md](../agent-chats-cli.md).

## Login-Frist und Erneuerung

Seit 10.11.2026. Anlass: Mit sieben Konten musste alle paar Tage eines neu angemeldet werden.

**Warum Logins enden.** Jeder `/login` hat ein festes Enddatum von 30 Tagen. Claude Code legt es im Keychain-Eintrag als
`claudeAiOauth.refreshTokenExpiresAt` ab. Das laufende Erneuern des Access-Tokens (etwa alle acht Stunden) verschiebt das
Datum nicht, nur ein neuer Browser-Login. Ist die Frist um, leert die CLI beide Tokens und vermerkt `loginEnded: "time_limit"`
(gemessen an Claude Code 2.1.322). Das Limit sitzt bei Anthropic; es lässt sich weder verlängern noch umgehen. Der einzige
offizielle Ausweg ist `claude setup-token` (ein Jahr gültig, kann aber nur Modell-Anfragen: kein Remote Control, keine
claude.ai-Connectoren, keine Live-Limits). Den nutzt WhisperM8 nicht.

**Anzeige und Vorwarnung.** `ClaudeLoginExpiry` liest Frist und Zustand aus dem Keychain-Secret. Der `ClaudeLoginExpiryStore`
prüft beim App-Start und danach stündlich alle Konten mit Kontodaten (ein `security`-Aufruf je Konto, abseits des Main Threads)
und hält das Ergebnis für die Oberfläche bereit; Ansichten lesen nie selbst den Keychain. Sichtbar wird die Frist an drei Stellen:

- Konten-Seite: unter jedem Konto steht, bis wann der Login gilt. Ab sieben Tagen Rest wird die Zeile farbig.
- Seitenleiste: Punkt am Knopf „Limits“, sobald ein Login in drei Tagen endet oder beendet ist. Die gemeinsame [Limit-Übersicht](ui/README.md#kontolimits-in-der-fußzeile) nennt die
  betroffenen Konten und führt zur Konten-Seite.
- Mitteilung: einmal je Frist, wenn ein Login in drei Tagen endet, und einmal, wenn er beendet ist
  (`ClaudeLoginExpiryWarningPlanner`, Merker in `claudeLoginExpiryNotifiedMarkers`). Ein Klick öffnet die Konten-Seite.

Punkt und Mitteilung schaltet „Warn before a login ends“ auf der Konten-Seite ab (`claudeLoginExpiryWarningEnabled`); die
Frist auf der Konten-Seite bleibt immer sichtbar.

**Sammel-Erneuerung.** „Renew…“ auf der Konten-Seite öffnet einen Dialog mit allen Konten, deren Adresse bekannt ist.
Vorgewählt sind alle außer den gerade erst erneuerten, damit die Konten denselben Stichtag bekommen. Die
`ClaudeLoginRenewalSession` geht die Auswahl nacheinander durch, immer ein Konto zur Zeit, weil der Browser nur eine
claude.ai-Sitzung hat. Je Konto (`ClaudeLoginRenewer`):

1. `claude auth login --claudeai --email <adresse>` läuft ohne Terminal in einem leeren Zwischenordner unter
   `Application Support/WhisperM8/claude-login-staging/<id>/` (eigenes `CLAUDE_CONFIG_DIR`, eigener Keychain-Eintrag).
   Die CLI öffnet den Browser selbst, im zuletzt benutzten Fenster des Standard-Browsers; die Adresse ist eingetragen.
   Ist das Konto dort bei claude.ai angemeldet, genügt die Freigabe. Sonst schickt claude.ai eine Mail mit einem Link.
2. Danach wird geprüft, wer im Zwischenordner angemeldet ist (`oauthAccount` in dessen `.claude.json`): Konto und
   Organisation müssen zum Profil passen. War im Browser ein anderes Konto angemeldet, wird der Zwischen-Login verworfen,
   das Profil bleibt unverändert, und der Lauf hält an, bis im Browser das richtige Konto vorn ist. Dasselbe Konto in
   einer anderen Organisation ist ein eigener Fall mit eigenem Text: Abmelden hülfe dort nicht, auf der Anmeldeseite
   ist die andere Organisation zu wählen. Nennt der Zwischen-Login gar keine Organisation, obwohl das Profil eine
   erwartet, gilt das nicht als Treffer: Der Login wird verworfen („ließ sich nicht prüfen“), und der Sammel-Lauf hält
   an. Woran es liegt (Konto, Abfrage der Kontodaten, CLI), ist dabei offen; der Text rät, es noch einmal zu versuchen
   und sonst Claude Code zu aktualisieren oder ohne dieses Konto weiterzumachen. Eine leere Kennung zählt wie eine
   fehlende.
3. Passt das Konto, ersetzt der neue Login das `claudeAiOauth` im Keychain-Eintrag des Profils. Alles andere im Eintrag
   (`mcpOAuth`) bleibt stehen. Direkt vor dem Schreiben, nach dem Lesen des bestehenden Eintrags, wird noch einmal mit
   dem jetzigen Stand des Profils abgeglichen (der Login kann zehn Minuten gedauert haben): Das Profil muss noch
   dasselbe Konto in derselben Organisation sein wie am Anfang, und der frische Login muss zu diesem jetzigen Stand
   passen. Hat das Profil inzwischen ein anderes Konto, eine andere oder gar keine Organisation mehr, wird nichts
   geschrieben; lassen sich seine Kontodaten auch beim zweiten Versuch kurz darauf nicht lesen, ebenfalls nicht, mit
   eigenem Text. Musste der Abgleich auf die Kontodaten warten, wird der Eintrag danach neu gelesen, damit ein in
   der Wartezeit hinzugekommener MCP-Login nicht verloren geht. Lässt sich der bestehende
   Eintrag nicht sicher lesen (Lesefehler, kein JSON), wird nichts geschrieben: ein Lesefehler ist nicht „kein
   Eintrag“, sonst gingen die MCP-Logins verloren. Scheitert das Schreiben oder weicht das Rücklesen ab (Status 98),
   sieht die App erst nach, was im Eintrag steht, und fasst ihn nur an, wenn das nötig und sicher ist: Steht dort der
   neue Login, war nur die Rückmeldung falsch, und er gilt als geschrieben. Verglichen wird der Inhalt, nicht die
   Schreibweise, und es genügt der Refresh-Token des neuen Logins, falls ein laufender Chat inzwischen nur `mcpOAuth`
   ergänzt hat. Steht dort der alte Stand, ist nichts zu tun. Steht dort ein abgeschnittenes Stück des neuen Eintrags,
   wurde verstümmelt geschrieben: Der alte Stand kommt zurück, oder der Eintrag wird gelöscht, wenn es vorher keinen
   gab. Steht dort etwas anderes, hat ein anderer Prozess dazwischen geschrieben, etwa ein Login oder ein Abmelden im
   Terminal: Es bleibt stehen, und das Konto meldet „überschrieben“. Das gilt auch für Inhalt, der sich nicht als
   JSON lesen lässt, weil `security` Einträge mit Sonderzeichen als Hex ausgibt. Ebenso bleibt ein leerer Eintrag
   stehen. Fehlt der Eintrag ganz, bleibt es dabei; `security` aktualisiert an Ort und Stelle und löscht nie, einen
   fehlenden Eintrag hat also jemand anders entfernt. Lässt sich der Eintrag nach dem gescheiterten Schreiben nicht
   lesen, bleibt er unangetastet. Dann, und wenn sich der alte Stand nicht zurückschreiben ließ, rät der Text, in
   einem Chat dieses Kontos nachzusehen und sich bei Bedarf neu anzumelden. Auch hier bleibt ein Rest: Zwischen dem
   Nachsehen und dem Zurückschreiben oder Löschen kann ein anderer Prozess den Eintrag noch einmal schreiben; das
   träfe dann dessen Stand.
4. Nach anderthalb Sekunden wird nachgeprüft, ob der neue Login noch im Eintrag steht. Hat ein laufender Chat desselben
   Kontos in dem Moment seinen alten Stand zurückgeschrieben, wird einmal neu zusammengeführt und geschrieben, und
   nach weiteren anderthalb Sekunden wird noch einmal nachgeprüft; ein drittes Schreiben gibt es nicht. Auch vor dem
   Nachschreiben steht derselbe Abgleich: Hat sich in der Zwischenzeit jemand im Terminal mit einem anderen Konto für
   dieses Profil angemeldet, bleibt dessen Login stehen, und der frische wird verworfen. War die Nachprüfung nur am
   Lesen gescheitert und steht der frische Login doch noch im Eintrag, wird er wie unten beschrieben wieder
   herausgenommen. Lassen sich die Kontodaten
   des Profils nicht lesen (auch nach einem zweiten Versuch kurz darauf), wird ebenfalls nicht nachgeschrieben. Steht
   der frische Login dabei doch noch im Eintrag, entscheidet der letzte Abgleich unten; sonst ist das Konto noch
   einmal zu erneuern. Lässt sich der Eintrag selbst nach dem Schreiben auch beim erneuten Lesen nicht lesen, wird
   ebenfalls nicht nachgeschrieben, aber das Profil abgeglichen: Nennt es ein anderes Konto, greift die Rücknahme.
   Sonst sieht die App ein letztes Mal nach. Steht der neue Login darin, entscheidet der letzte Abgleich unten; steht
   dort etwas anderes (auch Inhalt, der kein JSON ist), heißt es „überschrieben“. Lässt sich der Eintrag wieder nicht
   lesen, meldet das Konto, dass der Login gespeichert wurde, sich aber nicht nachprüfen ließ; ob er noch im Eintrag
   steht, weiß dann niemand. Steht der neue Login im Eintrag, wird das Profil ein letztes Mal
   abgeglichen. Der Grund ist ein halb geschriebener Login aus dem Terminal: Hatte der seinen Eintrag schon
   geschrieben, die Kontodaten in der `.claude.json` aber noch nicht, passte der Abgleich vor dem Schreiben, und der
   neue Login hat den des anderen Kontos ersetzt. Deshalb liegt vor diesem letzten Abgleich nach jedem Schreiben die
   Wartezeit. Nennt das Profil jetzt ein anderes Konto, nimmt die App ihren Login wieder heraus und setzt das
   `claudeAiOauth` zurück, das sie ersetzt hat; das Konto meldet dann nicht „erneuert“, und der Text rät, in einem
   Chat dieses Kontos nachzusehen. Auch hier wird vorher nachgesehen: Trägt der Eintrag den neuen Login nicht mehr,
   bleibt er, wie er ist. Zurück kommt, was die App vor ihrem Schreiben gelesen hat. Das ist der Login des anderen
   Kontos, wenn dessen Eintrag da schon stand; hat der Terminal-Login seinen Eintrag erst zwischen diesem Lesen und
   dem Schreiben abgelegt, ist er verloren, und im Profil steht wieder der alte Login oder, wenn es vorher keinen
   Eintrag gab, gar keiner. Scheitert die Rücknahme, weil sich der Eintrag nicht lesen oder nicht schreiben
   lässt, bleibt es bei dem einen Versuch, und der Text rät, sich in einem Chat dieses Kontos neu anzumelden.
   Lassen sich die Kontodaten bei diesem letzten Abgleich auch nach einem zweiten Versuch nicht lesen, wartet die App noch einmal die vollen
   anderthalb Sekunden und gleicht neu ab. „Nicht lesbar“ heißt nämlich auch, dass die Datei gerade kein Konto nennt:
   Leert ein Login aus dem Terminal die Kontodaten, bevor er das neue Konto einträgt, wäre das genau der Moment, um
   den es hier geht (ob die CLI so vorgeht, ist nicht gemessen). Nennt das Profil danach ein anderes Konto, greift
   die Rücknahme. Sonst sieht die App noch einmal nach, ob der neue Login im Eintrag steht; erst dann gilt er als
   erneuert, auch wenn die Kontodaten weiter nicht lesbar sind, denn der Abgleich vor dem Schreiben hatte gepasst.
   Steht er nicht mehr darin, heißt es „überschrieben“; lässt sich der Eintrag nicht lesen, „nicht nachprüfbar“.
   Ein Rest bleibt: Die App hält beim Schreiben Claudes Lock nicht. Meldet
   sich jemand genau zwischen Abgleich und Schreiben an, oder schreibt ein Login aus dem Terminal seine Kontodaten
   erst nach dem letzten Abgleich, wird das nicht erkannt. In welcher Reihenfolge und mit welchem Abstand die CLI
   Eintrag und Kontodaten schreibt, ist nicht gemessen.
5. Zwischen-Eintrag und Zwischenordner werden gelöscht. Der Login ist damit verschoben, nicht kopiert.

Der Umweg über den Zwischenordner ist der Kern: Ein Login direkt im Profil hätte bei falscher Browser-Sitzung dessen noch
gültigen Login mit dem falschen Konto überschrieben. Ein Login wartet höchstens zehn Minuten, die Restzeit steht im
Dialog. Dialog und Abbruch rechnen beide mit der Wanduhr, damit die Anzeige auch nach dem Ruhezustand stimmt. Reagiert
die CLI beim Abbruch nicht auf SIGTERM, folgt nach drei Sekunden SIGKILL.

**Zwei Arten von Code** (seit 30.11.2026, WM8-149). „Open sign-in page again“ und „Copy link“ benutzen die
Ausweich-Adresse der CLI. Deren letzte Seite zeigt einen langen Code mit `#` in der Mitte, und nur der gehört ins
Code-Feld des Dialogs. Etwas anderes ist der kurze Bestätigungscode aus Ziffern, den claude.ai zeigt, wenn der Link aus
der Mail in einem anderen Fenster geöffnet wurde als die Anmeldung: Er gehört in den Browser-Tab, in dem die Anmeldung
begann. Der Dialog prüft die Eingabe vor dem Senden (`ClaudeLoginCodeInput`: die Regeln der CLI 2.1.332, dazu eine eigene,
kein Leerraum im Code),
lässt einen abgelehnten Code im Feld stehen und sagt, wohin er gehört. Diese Regeln hängen an der CLI-Version: Ändert
eine spätere CLI das Format des langen Codes, muss `ClaudeLoginCodeInput` nachziehen. Vorher ging jede Eingabe an die CLI, das Feld
leerte sich, die CLI lehnte mit einem Hinweis ab, den niemand sah, und wartete weiter. Hinweise der CLI erscheinen
jetzt in der Zeile des Kontos, sobald sie kommen (`ClaudeLoginProcessControl.onNotice`); Adressen der Anmeldung zeigt
und loggt die App dabei nie. Wörter, die eine Adresse, einen ihrer Parameter, einen langen Code oder ein Token tragen
könnten, werden geschwärzt (`[…]`), der Rest der Zeile bleibt stehen, damit etwa ein Netzfehler lesbar bleibt. Geprüft
wird auch die prozent-dekodierte Form eines Wortes und die ohne unsichtbare Formatzeichen; hinter einem Feldnamen wie
`code:` wird der Wert geschwärzt, auch wenn er erst im nächsten Wort steht; das gilt auch für mit `_`
zusammengesetzte Namen wie `authorization_code:` oder `session_token:`. Der Preis: Hinter einem solchen Namen
verschwindet auch ein harmloser Wert, wenn er nicht unter die Ausnahmen fällt, etwa `error_code: invalid_grant` oder
eine vierstellige Zahl. Drei Ausnahmen halten Fehler lesbar: ein
nackter Rechnername ohne Pfad und Parameter (`api.anthropic.com`), Fehlernamen nur aus Großbuchstaben und `_`
(`UNABLE_TO_GET_ISSUER_CERT_LOCALLY`) und hinter einem Feldnamen eine Zahl bis drei Stellen („status code: 401“). Die
kopierte Adresse wird als eigener Schreibvorgang beansprucht und landet nicht im Zwischenablage-Verlauf.

Es läuft nie mehr als ein Login, und nie einer ohne sichtbaren Dialog: Verschwindet die Konten-Seite oder wird die App
beendet, endet der laufende Login. Schließen des Dialogs fragt vorher nach, solange eine Anmeldung wartet, und sagt
dabei, dass ein dafür noch offener Browser-Tab danach nicht mehr gilt. Nach Überspringen, Stoppen oder Ablauf der Frist
steht derselbe Hinweis in der Zeile des Kontos. Liegengebliebene Zwischenordner samt Zwischen-Eintrag (Absturz mitten im Login) räumt
der App-Start weg, sonst der nächste Lauf nach 30 Minuten.

Der erste Login eines neuen Profils läuft weiter über das Terminal („Create & Log in…“), weil es dort noch keine
Kontodaten zum Abgleich gibt.

**Grenzen.** Laufende Chats behalten ihren alten Token im Speicher und lesen den neuen Eintrag, sobald sie das nächste Mal
erneuern; ob Claude dabei in jedem Fall ohne Neustart weiterläuft, ist nicht gemessen. Die Übernahme läuft ohne Claudes
eigenes Lock (`<config-dir>.lock`); die Nachprüfung in Schritt 4 fängt den wahrscheinlichsten Zusammenstoß ab, eine
gleichzeitige Änderung an `mcpOAuth` im selben Augenblick kann verloren gehen. Einträge über etwa 1,9 KB (mehrere
MCP-Logins) schreibt `keychainWriter` wie bisher kurz über die Argumente von `security` statt über stdin — das betrifft
jetzt auch die Erneuerung. Den Namen des Keychain-Eintrags
bildet Claude aus dem unveränderten Wert von `CLAUDE_CONFIG_DIR` (sha256, erste acht Hex-Zeichen), auch mit Leerzeichen
und Umlauten im Pfad (nachgemessen an 2.1.322 über die `security`-Aufrufe der CLI).

## Limit-Zurücksetzungen

Claude verteilt an manche Konten kostenlose Limit-Zurücksetzungen (auf claude.ai unter Einstellungen → Nutzung „Limit wird
zurückgesetzt · 2 verfügbar“). WhisperM8 zeigt sie je Konto an und löst nie selbst eine ein (WM8-161, Entscheidung
01.12.2026: nur anzeigen). Einlösen geht weiter auf claude.ai oder in Claude Code.

**Quelle.** Derselbe Abruf wie die Limit-Balken, `GET api.anthropic.com/api/oauth/usage`, mit dem Zusatz
`?cedar_ember=1&skip_spend=1`. So fragt Claude Code 2.1.333 dieselbe Adresse ab; ohne den Zusatz ist das Feld
`cedar_ember` immer `null`. Es gibt keinen zweiten Request: Drosselung, 401-Verhalten und der Verzicht auf eigene
Token-Erneuerung bleiben wie beim bisherigen Abruf (`ClaudeAccountUsageFetcher`). `skip_spend=1` lässt nur den
`spend`-Block weg, den WhisperM8 nicht liest. Lehnt der Server den Zusatz ab (400 oder 422), fragt der Abruf genau
einmal ohne Zusatz nach: Die Limit-Balken bleiben live, die Zurücksetzungen gelten als nicht abrufbar, der gemerkte
Stand bleibt unberührt. Andere Fehler bekommen keinen zweiten Versuch.

**Kennung.** Der Abruf schickt dieselben Kopfzeilen wie Claude Code an dieser Stelle: `Authorization`, `anthropic-beta:
oauth-2025-04-20`, `Content-Type: application/json` und `User-Agent: claude-cli/<version> (external, cli)`; kein
`anthropic-version`, kein `x-app`. Abgelesen an 2.1.333: Der Usage-Abruf läuft über den allgemeinen API-Client
(`Qt.get` → `Tr`), der `User-Agent` aus `r9()` setzt und für OAuth-Logins `Authorization` plus `anthropic-beta` aus
`KU()` ergänzt. Die Version ist die installierte (`ClaudeCLIVersionProbe`), mindestens 2.1.333. Mit der früheren
Kennung `claude-code/2.1.207` lieferte der Server bei allen Konten `eligible: false, ineligible_reason: "surface"`
(Gegenprobe 01.12.2026), obwohl claude.ai Zurücksetzungen zeigte. Dass die neue Kennung das behebt, ist eine Annahme,
bis die Cache-Dateien `eligible: true` zeigen.

**Format und Parser** (`ClaudeLimitResets`). Der Block trägt `eligible`, `ineligible_reason`, `at_limit`, `grants[]`,
`next_grant_id`, `weekly_resets_at` und `cooldown_until`; jeder Eintrag in `grants` `id`, `label`, `resets_total`,
`resets_left`, `starts_at`, `ends_at`, `type` (`session` · `weekly` · `full`), `clears`, `usable_now`,
`use_requires_limit`, `gives_back_weekly`, `paused`, `unavailable_reason`. Die Schnittstelle ist inoffiziell. Der Parser
folgt den Regeln, nach denen Claude Code den Block liest: Pflicht sind nur `eligible` und je Eintrag `id` und eine ganze
Zahl `resets_left` ≥ 0, alles andere bekommt einen Vorgabewert, unbekannte Gründe werden `unknown` bzw. fallen weg. Ein
kaputter Eintrag fällt einzeln weg, ein kaputter Block ergibt „unbekannt“, die Limit-Balken bleiben in jedem Fall stehen.
Die Art leitet sich wie in Claude Code ab: `gives_back_weekly` = Fable, sonst `type`, sonst aus `clears`, nachdem unbekannte Fenster weggefallen sind (nur das
5-Stunden-Fenster = 5 Stunden, nur andere Fenster = Woche, sonst voll). „Verfügbar“ ist die Summe von `resets_left` über
alle nicht abgelaufenen Einträge, bei `eligible: false` immer 0. Doppelte IDs: der erste Eintrag gilt.

**Ablage.** Das Statuszeilen-Skript ersetzt den TMPDIR-Cache alle 30 Minuten mit einer Antwort ohne den Zusatz, der
Block wäre dort meist weg. Deshalb merkt sich die App den letzten Live-Stand je Konto in
`~/Library/Application Support/WhisperM8/claude-limit-resets.json` (nur die angezeigten Felder in der Form des Server-Blocks plus Zeitpunkt, ohne `event_props` und
unbekannte Felder; 0600, keine Tokens).
Eine Live-Antwort ohne Block oder mit `null` löscht den Eintrag, ein kaputter Block lässt ihn stehen. „Als Hauptkonto
übernehmen“ und „Entfernen“ verwerfen ihn zusammen mit dem Cache, „Umbenennen“ zieht ihn unter den neuen
Namen um. Geschrieben wird über eine Nachbardatei mit 0600 und `rename(2)`, die Datei hat nie Standardrechte. Scheitert der Live-Abruf oder ist der Block kaputt, zeigt die Ansicht den gemerkten Stand mit
„Zurücksetzungen, Stand …“ — auch wenn der TMPDIR-Cache fehlt (nach einem Neustart). Unter einer Minute Abstand zum
Cache gilt als derselbe Abruf. Der Statistik-Sammler liest nur den Cache.

**Anzeige.** In Einstellungen → Konten unter den Limit-Balken (`ClaudeAccountUsageColumn`): eine Kopfzeile
„2 Limit-Zurücksetzungen · erste gilt bis 10. Dez.“, darunter je Eintrag Art, Ablauf und ob er gerade nutzbar ist, sonst
der Grund („erst am Limit“, „pausiert“, „Wartezeit läuft“ …). Ohne Zurücksetzungen steht ein kurzer
Hinweis („Keine Limit-Zurücksetzungen mehr“), aber nur bei `eligible: true`. Bei `eligible: false` fehlt ein aktueller Stand: Das
heißt nicht „keine“, der Grund kann an der Abfrage liegen (`surface`, siehe Kennung), claude.ai zeigt dann trotzdem
welche. Fehlende oder beschädigte Einträge ergeben keine Null. Ist der Login weg (`loginExpired`, `noCredentials`), blendet die Karte
gemerkte Zurücksetzungen aus. Trägt der TMPDIR-Cache einen jüngeren Block als die Ablage, gilt der jüngere.
Snapshot: `make snapshots ONLY=konten-zuruecksetzungen`.

**Im Limit-Vergleich:** Die Zahl am Konto zählt alle nicht verbrauchten und noch nicht abgelaufenen
Extra-Resets. Hervorgehoben wird sie nur, wenn mindestens einer laut aktuellem Stand jetzt nutzbar ist.
Pausierte, noch nicht gestartete und durch Wartezeit gesperrte Einträge zählen nicht als sofort nutzbar.
Aufklappen zeigt je Eintrag Anzahl, Art, Status und das Ablaufdatum mit Uhrzeit, frühester Ablauf zuerst.
Gespeicherte oder nicht mehr frische Reset-Zahlen tragen einen Zeitstand statt einer Zusage. Bei abgelaufener
Anmeldung wird der Vorrat ausgeblendet. Ein fehlender Block ist keine Null. Nur Anzeige, kein Einlösen.
Beispielansichten: `make snapshots ONLY=kontolimits-vergleich`.

**Einstellungen → Konten → Extra-Reset prüfen …** liest das gewählte Profil neu, ohne Login-Ping.
Der Dialog zeigt Auslastung und reguläre Rücksetzung je gemeldetem Fenster sowie Art, Anzahl,
Nutzbarkeit und Ablauf der Extra-Resets. Alte Cache-Werte reichen für die Prüfung nicht. Ändert
sich der Stand bis zur Anleitung, muss die neue Vorschau geprüft werden.

**Manuell einlösen:** Die Nutzungsantwort bestätigt den angemeldeten Account und die Organisation
nicht hinreichend für eine direkte Einlösung. Browser und CLI können ein anderes Konto verwenden.
Prüfe in Claude Code unter `/status` Konto und Organisation, dann unter `/limit-reset` (Version
2.1.353) oder auf claude.ai unter Einstellungen → Nutzung die genaue Wirkung und den Ablauf.
Nur bei eindeutiger Übereinstimmung genau einen Reset dort bestätigen, keine bezahlte Nutzung
aktivieren. Anschließend hier die Limits erneut prüfen. Bei unklarem Ergebnis nie wiederholen.
Für die [Nachkontrolle](gpt-konten.md#extra-resets-prüfen) gelten dieselben Regeln wie bei ChatGPT.


**CLI.** `whisperm8 chats accounts [--json]` listet alle Konten mit letztem Limit-Stand und den Zurücksetzungen
(Schema `wm8.accounts/1`, Felder `limits` und `limitResets` je Konto; `limits` ist `null`, wenn nur der gemerkte Stand
der Zurücksetzungen bekannt ist; `kind` je Eintrag: `session` = 5 Stunden, `weekly`, `fable`, `full`; bei `eligible: false` sind `available` und
`nextExpiresAt` `null`, der Text sagt „nicht abrufbar (<Grund>)“). Die CLI liest nur von Disk (Profile, TMPDIR-Cache,
obige Ablage), ohne Netz und ohne Schlüsselbund. Frischer wird der Stand, sobald die App abruft (Einstellungsseite oder
Limits-Popover öffnen).

**Offen.** Die erste Gegenprobe scheiterte an `surface` (siehe Kennung); die zweite mit neuer Kennung steht aus. Was `blocked_*` als Grund genau bedeutet, ist
nicht gemessen; die Ansicht sagt dort nur „gerade nicht nutzbar (…-Limit)“. Pausierte und noch nicht begonnene Einträge
(`starts_at` in der Zukunft) zählen wie in Claude Code mit — ob claude.ai sie mitzählt, klärt die Gegenprobe.

## Kontoprofile im Speicher

Kontextmenüs, Seitenleiste, Controller und Limits lesen die Claude- und GPT-Profile
aus `AccountProfileStore`, nie von der Platte (WM8-101; vorher lud ein Menü-Cache alle
2 s im Body nach). Neu gelesen wird abseits des Main Threads: bei App-Ereignissen
(Umzug, Rückgängig, Kontowechsel, `reload()` der Konto-Einstellungen nach Login,
Logout, neuem oder gelöschtem Profil), beim Aktivieren der App und alle 30 s für
Änderungen von außen, etwa einen Login im Terminal. Ein Dateiwächter fehlt mit
Absicht: Die Profilordner enthalten die Verläufe, und die `.claude.json` des
Hauptkontos liegt im Home-Ordner. Der Speicher schreibt nichts und fasst den
Schlüsselbund nicht an. Ein unveränderter Stand löst keinen Neuaufbau aus.

## Schlüsselbund und Test-Instanz

Die beiden `security`-Aufrufe der App (`securityRunner` und `keychainWriter` in `ClaudeAccountProfiles`) laufen bewusst mit
dem Environment der App, nicht über `LoginShellEnvironment.processEnvironment()`. Die CLAUDE.md-Regel „nie mit rohem
Environment“ gilt für sie nicht: In der Test-Instanz setzt `LoginShellEnvironment` `HOME` auf das Test-Home, und mit
diesem HOME findet `security` keinen Login-Schlüsselbund. Lesen schlüge still fehl, beim Schreiben erschiene ein
macOS-Dialog. Damit die Test-App dabei nie den echten Login trifft, nimmt sie für `main` einen eigenen Dienstnamen
(`mainKeychainService`, WM8-63). Ein Login aus einem Test-Chat landet dagegen in einer Datei im Test-Home, das beschreibt
[ui-testing.md](../ui-testing.md) unter „Stufe 3: Isolierte Test-Instanz“.

## Betriebswissen aus CLAUDE.md

*Am 19.10.2026 wörtlich aus der Projekt-CLAUDE.md übernommen (LR-DOK-008); dort stehen nur noch die Arbeitsregeln. Beim nächsten Überarbeiten dieser Seite in den Fließtext einarbeiten.*

- **Hauptkonto tauschen** (seit 08.10.2026, ⋯-Menü „Make Main Account…" bzw. „Zum Hauptkonto machen…"): `main` ist kein Zeiger, sondern das Default-Verzeichnis (`~/.claude` bzw. Default-Store des Proxys) — dort laufen Terminal-`claude`, `claude --bg` und alle ungestempelten Chats. Ein totes Konto in main ließ sich bisher weder ersetzen noch entfernen. Der Login des Profils wird nach main **verschoben, nie kopiert** (zwei Stores mit derselben Refresh-Familie entwerten sich beim ersten Refresh gegenseitig), der alte main-Login ist danach weg, das Profil verschwindet. Claude (`ClaudeAccountProfiles+Promote`): Keychain-Secret + `oauthAccount` in `~/.claude.json` (Rest der Datei bleibt), `projects/` und `file-history/` werden in main gemischt (gleichnamige Dateien wie `memory/MEMORY.md` nie überschrieben, sie gehen mit dem Profil-Ordner in den Papierkorb), Stempel → `nil`; gesperrt, solange ein Chat des Profils läuft. GPT (`GPTAccountProfiles.promoteToMain` über `ClaudeCodeProxyManager.replaceMainGrant`): Profil-Instanz und main-Proxy werden vor dem Datei-Tausch beendet (sonst schriebe einer seinen alten Grant zurück), main startet danach neu; ein extern gestarteter main-Proxy blockiert. Laufende Chats mit eingefrorenem Profil-Header leitet der Router per In-Memory-Alias (`GPTPromotedProfiles`) an main.
- **Gemeinsames Claude-Memory** (seit 11.10.2026, Plan `docs/plans/claude-account-switch-ohne-stopp.md`, Slice 1): Claude legt Auto-Memory pro Config-Dir ab — ein Chat unter `ai2` kannte nicht, was einer unter `main` gelernt hatte. Chats von Zusatzprofilen bekommen deshalb in ihrer Session-Settings-Datei (`claude-hooks/<id>.json`, ohnehin per `--settings`) die offizielle Einstellung `autoMemoryDirectory` → `~/.claude/projects/<kodiert>/memory` (`ClaudeSharedMemoryPath`, Fragment über `AgentSessionStatusCoordinator.sharedMemoryFragmentResolver`). **Keine Symlinks, nichts an Claude Code geändert** — Claude liest den Schlüssel aus Flag-Settings ohne Trust-Prüfung und ohne Freigabe-Rückfrage (Prototyp P1). `main` selbst bekommt kein Fragment (dort ist es Claudes Standard; so bleibt main exakt wie vorher, falls die Berechnung je abweicht). Die Pfadregel ist aus Claude Code 2.1.296 nachgebaut: **realpath(3)** des Projektpfads (nicht `resolvingSymlinksInPath`/`standardizingPath` — beide kürzen `/private/…` still), Git-Root, Worktree → Haupt-Repo über `gitdir`/`commondir` (reine Dateizugriffe, kein `git`-Subprozess), Kodierung jede UTF-16-Einheit außer `[A-Za-z0-9]` → `-`, über 200 Zeichen gekürzt plus Java-String-Hash Basis 36. Einmalig beim Start führt `ClaudeMemoryMigration` die Profil-Memorys nach main zusammen: kopieren statt verschieben, Backup nach `Application Support/WhisperM8/memory-migration/<zeit>/`, nie überschreiben (Konflikt → `<name>.<profil>.md`), fehlende `MEMORY.md`-Zeilen anhängen, idempotent (Merker `claudeSharedMemoryMigrationDone`). Kill-Switch: `defaults write com.whisperm8.app claudeSharedMemoryEnabled -bool NO` (wirkt für neu gestartete Chats; jedes Profil nutzt dann wieder sein eigenes, unverändertes Memory).
- **Kontowechsel ohne Stoppen** (seit 11.10.2026, Plan `docs/plans/claude-account-switch-ohne-stopp.md`, Slice 2): „Zu Account verschieben" überspringt laufende Chats nicht mehr. `AccountSwitchPlanner` (pur) teilt auf: läuft nicht → sofort umziehen; läuft und ruht → anhalten, Prozessende abwarten, umziehen, im Tab fortsetzen (`shouldLaunchOnOpen`); arbeitet / Rückfrage offen / Entwurf im Eingabefeld → **vormerken** und nach dem Turn wechseln (`AccountSwitchCoordinator`, prüft per 2-s-Timer nur solange Vormerkungen bestehen, flüchtig, aufhebbar im Kontextmenü). Unbekannter Status zählt als beschäftigt. Alle sofortigen Bewegungen einer Aktion teilen einen Journal-Batch (ein „Rückgängig"). **Trust ist hart:** Hat das Zielkonto den Ordner nie freigegeben (`projects[<realpath>].hasTrustDialogAccepted` in seiner `.claude.json`, auch geerbt von Elternordnern, nur gelesen — `ClaudeAccountPreflight`), wird ein arbeitender Chat nicht vorgemerkt: der unbeobachtete Neustart landete in Claudes Trust-Dialog mit Vorauswahl „No, exit" (Prototyp P3). Die CLI (`chats move-account --stop-and-resume`) hält in diesem Fall ohne `--force` auch einen ruhenden Chat nicht an, weil sie meist unbeobachtet läuft (`stopBlocked: trustMissing`, Details in [agent-chats-cli.md](../agent-chats-cli.md)). Das Sheet nennt außerdem fehlende User-MCP-Server des Ziels und dass Claude den Verlauf im Ziel einmal ohne Cache neu einliest (früheres Thinking bleibt beim alten Konto — Claude zeigt dafür selbst einen Hinweis). Kill-Switch: `defaults write com.whisperm8.app accountSwitchAfterTurnEnabled -bool NO` (laufende Chats werden wieder übersprungen).
- **MCP-Angleich über Konten** (seit 11.10.2026, `ClaudeMCPSync`, Sektion „MCP Servers" auf der Konten-Seite): Claude speichert User-MCP-Server pro `CLAUDE_CONFIG_DIR` (`mcpServers` in der jeweiligen `.claude.json`) — ein neu eingerichteter Server landet nur im Konto des Chats. Die Sektion zeigt je Server, in welchen Konten er fehlt; „Copy" trägt ihn per **`claude mcp add-json -s user`** nach (Profile mit `CLAUDE_CONFIG_DIR`, main ohne). Nur ergänzen, nie löschen; verschiedene Definitionen unter einem Namen werden nie verteilt (Konflikt); Ausnahmen pro Server (`mcpSyncExcludedServers`); Definitionen (Header-Tokens) nie im Log. Auto-Angleich beim Start: `defaults write com.whisperm8.app mcpAutoSyncEnabled -bool YES` (Default aus). **Bewusst nicht** `managedMcpServers` in `/Library/Application Support/ClaudeCode/managed-settings.json`: maschinenweit, Admin-Rechte, kollidiert mit Firmen-MDM und nur http/https. OAuth-Logins bleiben pro Konto (`/mcp`).
- **Keychain-Zugriff immer mit Account** (seit 22.10.2026, `ClaudeAccountProfiles.readKeychainSecret`/`deleteKeychainSecret`): Claude Code liest und schreibt seinen Login mit `security … -a <account> -s <service>`, `account` = `$USER`, sonst Login-Name, bei ungültigen Zeichen `claude-code-user` (`claudeKeychainAccount`, nachgebaut nach v2.1.308). WhisperM8 und die Statusline lasen früher nur mit `-s` — bei zwei Items mit gleichem Service-Namen liefert `security` dann ein beliebiges. Vorfall 22.10.2026: ein fremdes Item `Claude Code-credentials`/Account `unknown` (nur `mcpOAuth`, angelegt 18.10.) verdeckte den echten main-Login, das Usage-Popover zeigte für das aktive Konto „Keine Daten“, und „Zum Hauptkonto machen“ hätte beim Rücklesen das fremde Item erwischt und per Rollback den echten Login überschrieben. Fehlt einem Profil mit `oauthAccount` der Token (z. B. von der CLI geleert, nachdem der Refresh-Token abgelehnt wurde: leere Tokens, `expiresAt` 0), meldet der Usage-Abruf `noCredentials` statt nichts. Das Popover sagt dann „neu anmelden“.
