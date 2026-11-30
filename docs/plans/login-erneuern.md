---
status: Klick-Entwurf abgenommen, E1 bis E5 entschieden (30.11.2026); Paket 1 freigegeben, Pakete 0, 2 und 3 je mit eigenem Go
stand: 2026-11-30
feature: Claude-Logins erneuern, Anmeldung im passenden Browser-Profil
branch: fix/WM8-149-erneuern-dialog
---

# Claude-Logins erneuern

Ticket `WM8-149`, Meldung aus dem Betrieb vom 30.11.2026: Das Erneuern der Claude-Logins über Einstellungen › Konten ›
„Erneuern…“ klappt nicht verlässlich. Ein sechsstelliger Code aus der Anmeldung verschwand nach der Eingabe, und
nichts geschah. Wunsch: je Konto ein Browser-Profil hinterlegen, in dem die Anmeldung aufgeht.

Freigegeben ist seit dem 30.11.2026 Paket 1 (Dialog reparieren). Die übrigen Pakete brauchen je ein eigenes Go.
Klick-Entwurf, abgenommen am 30.11.2026:
[`../design/login-erneuern.html`](../design/login-erneuern.html). Ist-Zustand:
[`../features/agent-chats/claude-konten.md`](../features/agent-chats/claude-konten.md).

## Kurz

1. **Der verschwundene Code ist ein Fehler unseres Dialogs.** Der sechsstellige Code stammt von claude.ai und gehört in
   den Browser-Tab, in dem die Anmeldung begann. Unser Dialog bietet ein Feld „Code aus dem Browser“ an, nimmt dort
   alles an, leert das Feld und reicht die Eingabe an die Claude-CLI weiter. Die CLI erkennt den Code als falsche Art
   und antwortet mit einem Hinweis. Diesen Hinweis zeigt der Dialog nicht. Er wartet stumm weiter, bis zu zehn Minuten.
2. **Der Code entsteht, weil der Link aus der Mail in einem anderen Browser-Fenster geöffnet wird** als die Anmeldung.
   Anthropic beschreibt das für ein anderes Gerät, ein privates Fenster oder ein anderes Chrome-Profil wirkt genauso.
   Mit mehreren Chrome-Profilen passiert das leicht, weil unsere App nicht steuert, in welchem Profil die Anmeldung
   aufgeht.
3. **Ein Browser-Profil je Konto ist machbar.** Die Claude-CLI öffnet den Browser über ein Programm, das sich von außen
   vorgeben lässt. Die App kann damit die Anmeldung gezielt in einem Chrome-Profil öffnen. Ist das Konto dort bei
   claude.ai angemeldet, bleibt je Konto höchstens ein Klick auf „Autorisieren“: keine Mail, kein Code. Drei andere
   Werkzeuge nutzen denselben Hebel, eines davon mit einem Browser-Profil je Konto.
4. **Einen offiziellen, länger gültigen Login mit vollem Umfang gibt es nicht.** Das Jahres-Token (`claude setup-token`)
   kann nur Modell-Anfragen. Remote Control und die Connectoren von claude.ai fehlen, und es läge als
   Umgebungsvariable in jedem Chat offen. Empfehlung: nicht bauen.
5. **Empfehlung:** erst den Dialog reparieren (klein, behebt den Hänger), dann das Browser-Profil je Konto. Der Schutz
   gegen das falsche Konto bleibt, wie er ist.

## Teil 1: Befunde

Gelesen, nichts gestartet: der Code der App, die Feature-Doku, der Programmtext der installierten Claude-CLI 2.1.332
und die offizielle Doku von Claude Code. Es wurde keine Anmeldung ausgelöst und kein Schlüsselbund-Eintrag gelesen.
Was davon gemessen ist und was abgeleitet, steht jeweils dabei.

### A. So läuft das Erneuern heute

Einstieg ist der Knopf „Erneuern…“ auf der Konten-Seite (alle Konten mit bekannter Adresse, vorgewählt alle außer den
gerade erst erneuerten) oder „⋯ › Login erneuern…“ an einem Konto (nur dieses vorgewählt). Beides öffnet denselben
Dialog (`ClaudeLoginRenewalSheet`). Den Ablauf steuert die `ClaudeLoginRenewalSession`, immer ein Konto zur Zeit.

Je Konto (`ClaudeLoginRenewer.renew`):

1. Die App liest aus der `.claude.json` des Profils, welches Konto erwartet wird: Adresse, Konto-ID, Organisation.
   Fehlen diese Daten, gibt es nichts zum Abgleichen. Dann bleibt nur der erste Login über das Terminal.
2. Sie legt einen leeren Zwischenordner an (`Application Support/WhisperM8/claude-login-staging/<id>/`) und startet dort
   `claude auth login --claudeai --email <adresse>` ohne Terminal (`ClaudeLoginProcessRunner`). Der Zwischenordner hat
   einen eigenen Schlüsselbund-Eintrag.
3. Die CLI öffnet den Browser selbst, über den Befehl `open` von macOS. Die Seite landet also im Standard-Browser, und
   dort im zuletzt benutzten Fenster. Welches Chrome-Profil das ist, bestimmt die App nicht.
4. Die CLI wartet auf die Rückleitung des Browsers an einen lokalen Port. Zusätzlich druckt sie eine zweite Adresse
   („If the browser didn't open, visit: …“). Die merkt sich der Dialog für „Anmeldeseite erneut öffnen“. Wer diese
   zweite Adresse benutzt, bekommt am Ende einen langen Code angezeigt, der in die CLI gehört.
5. Die Standardeingabe der CLI bleibt als Leitung offen. Was der Nutzer im Feld „Code aus dem Browser, falls er einen
   anzeigt“ einträgt, schreibt der Dialog unverändert hinein und leert das Feld.
6. Nach dem Ende der CLI prüft die App, wer im Zwischenordner angemeldet ist. Passen Konto oder Organisation nicht,
   wird der Zwischen-Login verworfen, das Profil bleibt unverändert, und der Sammel-Lauf hält an.
7. Passt alles, ersetzt der neue Login das `claudeAiOauth` im Schlüsselbund-Eintrag des Profils. Vorher wird das Konto
   des Profils noch einmal abgeglichen. Nach anderthalb Sekunden wird nachgeprüft, ob der neue Login noch dort steht.
8. Zwischenordner und Zwischen-Eintrag werden gelöscht. Der Login ist verschoben, nicht kopiert.

Fristen und Abbruch: Ein Login wartet höchstens zehn Minuten. „Dieses Konto überspringen“ beendet nur das laufende
Konto, „Stoppen“ den ganzen Lauf. Schließen des Dialogs, Verlassen der Konten-Seite und Beenden der App beenden den
laufenden Login ebenfalls. Liegengebliebene Zwischenordner räumt der App-Start weg.

### Wo es hängen bleibt, ohne dass man es merkt

| Nr. | Stelle | Was passiert | Was der Nutzer sieht |
|---|---|---|---|
| H1 | Falsche Art von Code im Feld | Die CLI lehnt ab und schreibt einen Hinweis. Der Dialog zeigt ihn nicht. | Feld ist leer, „Wartet auf deinen Browser“ bleibt stehen |
| H2 | Anmeldung geht im falschen Chrome-Profil auf | Dort ist ein anderes Konto oder gar keines angemeldet. | Erst nach der Bestätigung: „Im Browser war … angemeldet“ |
| H3 | Mail-Link in anderem Fenster geöffnet | claude.ai zeigt einen sechsstelligen Code für den ursprünglichen Tab. | Eine Code-Seite ohne Bezug zu WhisperM8 |
| H4 | Zehn Minuten vorbei | Die CLI wird beendet, der Browser-Tab läuft ins Leere. | Im Dialog „Keine Bestätigung innerhalb von 10 Minuten“, im Browser eine Fehlerseite |
| H5 | Dialog geschlossen oder Seite gewechselt | Der Login endet sofort, ohne Rückfrage. | Nichts. Der offene Browser-Tab funktioniert nicht mehr |
| H6 | Zweiter Versuch nach Überspringen | Die neue Anmeldung hat eine neue Kennung. Der alte Tab gehört zur alten. | Bestätigen im alten Tab bewirkt nichts |
| H7 | „Anmeldeseite erneut öffnen“ | Öffnet die zweite Adresse. Sie endet mit einem langen Code statt mit der Rückleitung. | Zwei Tabs mit verschiedenem Ende, ohne Erklärung |
| H8 | Sammel-Lauf mit einem Profil je Konto | Die nächste Anmeldung geht im Fenster des vorigen Kontos auf. Der Dialog rät „Auf claude.ai abmelden“. | Der Rat zerstört genau die Ordnung, die der Nutzer sich mit den Profilen gebaut hat |
| H9 | Team-Konto, falsche Organisation gewählt | Der Abgleich schlägt an, zu Recht. | Derselbe Text wie bei falschem Konto, mit dem Rat abzumelden |

H1 bis H3 zusammen sind der gemeldete Fall. H8 erklärt, warum die Sammel-Erneuerung für jemanden mit einem
Chrome-Profil je Konto mehr Arbeit macht als einzelne Anmeldungen.

### B. Der hängende Code

**Woher der Code kommt.** Anthropic beschreibt es im Hilfe-Artikel zur Anmeldung: Wird der Link aus der Mail auf einem
anderen Gerät geöffnet als die begonnene Anmeldung, zeigt die Seite einen Bestätigungscode. Der gehört auf das
ursprüngliche Gerät, also in den Tab, in dem die Mail angefordert wurde
(<https://support.claude.com/en/articles/13189465-logging-in-to-your-claude-account>). Den Fall „anderes Fenster auf
demselben Rechner“ nennt der Artikel nicht. Die gemeldete Seite passt aber dazu: Sie bat darum, den Code dort
einzugeben, wo die Anmeldung begonnen wurde. Ein Fenster ohne gemeinsame Sitzung mit dem ursprünglichen Tab (privat,
anderes Chrome-Profil) zählt für claude.ai offenbar wie ein anderes Gerät. Die Vermutung aus dem Ticket stimmt also.

**Warum er verschwand.** Unser Feld heißt „Code aus dem Browser, falls er einen anzeigt“. Das lädt dazu ein, genau
diesen Code dort einzutragen. Die CLI 2.1.332 prüft jede Zeile, die sie bekommt. Eine reine Zahl mit vier bis zehn
Stellen ordnet sie als Bestätigungscode ein und antwortet sinngemäß: „Das sieht nach einem Bestätigungscode aus. Gib
ihn im Browser auf der Seite ein, die danach fragt. Zeigt eine Seite danach einen längeren Code, füge den hier ein.“
Erwartet wird in der CLI der lange Code mit einem `#` in der Mitte, den die letzte Seite der zweiten Adresse anzeigt.
Die Antwort der CLI sammelt die App zwar, zeigt sie aber nicht, solange der Lauf wartet. Nur wenn die CLI mit einem
Fehler endet, erscheint ihre letzte Zeile. Hier endet sie nicht, sie wartet weiter. Das ist gelesen im Programmtext der
CLI und im Code der App, nicht nachgestellt.

**Was unser Ablauf dabei falsch macht:**

- Das Feld nimmt jede Eingabe an und prüft nichts (`ClaudeLoginRenewalSheet.submitCode`).
- Es leert sich ohne Rückmeldung.
- Die Hinweise der CLI kommen nicht in den Dialog (`ClaudeLoginProcessRunner` sammelt sie nur).
- Der Dialog sagt nicht, dass es zwei Arten von Code gibt und wohin welcher gehört.
- Die App steuert nicht, in welchem Browser-Fenster die Anmeldung aufgeht (H2). Erst das macht die Mail und damit den
  Code wahrscheinlich.

**Was nicht die Ursache war:** Ein zweiter Start ersetzt den ersten nur, wenn man im Dialog überspringt oder stoppt
(H6). Die Frist von zehn Minuten (H4) meldet der Dialog sichtbar. Beides kann den Fall verschlimmern, erklärt ihn
aber nicht.

**Nicht geprüft:** ob claude.ai den Code im ursprünglichen Tab angenommen hätte. Das ließe sich nur mit einer echten
Anmeldung nachstellen.

### C. Browser-Profil je Konto

**Die Anmeldung in ein bestimmtes Profil lenken.** Die CLI 2.1.332 öffnet den Browser so: Ist die Umgebungsvariable
`BROWSER` gesetzt, ruft sie dieses Programm mit der Adresse als einzigem Argument auf, sonst `open`. Die App startet
die CLI ohnehin mit eigener Umgebung. Sie kann `BROWSER` auf ein kleines eigenes Hilfsprogramm setzen, das die Adresse
im gewählten Profil öffnet. Der Vorteil gegenüber jedem anderen Weg: Das Hilfsprogramm bekommt die Adresse mit der
automatischen Rückleitung. Nach „Autorisieren“ ist der Login ohne weiteren Handgriff fertig.

Einschränkung: Für macOS ist `BROWSER` nicht dokumentiert, nur für WSL2
(<https://code.claude.com/docs/en/troubleshoot-install.md>). Es steht im Programmtext, und mindestens drei andere
Werkzeuge verlassen sich auf macOS darauf (siehe Vergleich). Zugesichert ist es nicht. Deshalb gehört eine
Rückfallstufe dazu. Dokumentiert ist der Weg „gedruckte Adresse selbst öffnen, den langen Code
einfügen“. Greift `BROWSER` in einer künftigen CLI-Version nicht mehr, öffnet die App die gedruckte Adresse selbst im
Profil. Das kostet je Konto einmal Kopieren und Einfügen des langen Codes.

**Ein Chrome-Profil gezielt öffnen.** Chrome kennt den Schalter `--profile-directory=<Ordnername>`. Gemeint ist der
Name des Ordners, nicht der angezeigte Profilname. Der Aufruf lautet
`open -na "Google Chrome" --args --profile-directory="Profile 2" "<Adresse>"`. Läuft Chrome schon, reicht der neu
gestartete Prozess seine Befehlszeile an das laufende Chrome weiter, und die Adresse geht in einem Fenster des
genannten Profils auf. So beschreiben es die Tests im Chromium-Quelltext. Ohne `-n` ignoriert macOS die Schalter bei
laufendem Browser. Auf diesem Rechner ist das nicht gemessen. Zu prüfen im Vorversuch (Paket 0): mit laufendem und
beendetem Chrome, mit dem Profil-Fenster offen und geschlossen, und ob dabei kein zweites Chrome stehen bleibt.

Zwei Fallen aus dem Chromium-Quelltext: Gibt es den genannten Ordner nicht, legt Chrome ein neues, leeres Profil an.
Findet Chrome kein Profil, nimmt es das zuletzt benutzte. Die App muss deshalb vor jedem Aufruf prüfen, ob der Ordner
noch in der Profilliste steht.

**Welche Profile es gibt.** Chrome führt die Liste in `~/Library/Application Support/Google/Chrome/Local State`
(JSON, Abschnitt `profile.info_cache`). Je Profil steht dort der Ordnername (`Default`, `Profile 1` …), der
Anzeigename und, falls das Profil mit einem Google-Konto verbunden ist, dessen Adresse. Brave, Edge, Vivaldi und
Chromium benutzen denselben Aufbau unter ihrem eigenen Ordner. Geprüft am Aufbau einer Chromium-Installation auf
diesem Rechner, ohne Werte auszugeben. Die Datei ist kein zugesichertes Format. Lässt sie sich nicht lesen, bietet die
Auswahl nur „Standard-Browser“ an. Ob die App die Datei ohne Rückfrage von macOS lesen darf, gehört in den Vorversuch.

**Vorschlag statt Rätselraten.** Stimmt die Adresse des Claude-Kontos mit dem Google-Konto eines Chrome-Profils
überein, schlägt die Auswahl dieses Profil vor. Mehr als ein Vorschlag ist es nicht: Ob bei claude.ai in dem Profil
wirklich dieses Konto angemeldet ist, steht in keiner Datei, die wir lesen sollten. Das zeigt erst die Anmeldung, und
dafür bleibt der Abgleich.

**Andere Browser.** Brave, Edge, Vivaldi: dieselben Schalter wie Chrome. Safari hat seit Version 17 Profile, aber
keinen Befehl, kein AppleScript und kein Adress-Schema, das eine Adresse in einem bestimmten Profil öffnet. Firefox
kann ein Profil per Befehl wählen (`-P`), öffnet Links bei laufendem Firefox aber oft im falschen Profil
(<https://bugzilla.mozilla.org/show_bug.cgi?id=1987335>). Arc bindet Profile an Spaces und hat keinen solchen
Schalter. Für diese drei bleibt in der ersten Fassung „Standard-Browser“, dazu ein Knopf „Link kopieren“, mit dem man
die Adresse selbst ins richtige Fenster holt.

**Wo die Wahl gespeichert wird.** In den Einstellungen der App, je Konto: Browser (Bundle-ID), Ordnername des Profils,
zuletzt gesehener Anzeigename. Nichts davon liegt unter `~/.claude*`, und in den Daten des Browsers wird nichts
geändert. Beim Umbenennen eines Kontos wandert die Wahl mit, beim Löschen verschwindet sie. Der Schlüssel ist eine
Nutzer-Einstellung mit Bedienweg auf der Konten-Seite.

**Wie die Konten-Seite damit aussieht.** Siehe Klick-Entwurf. Unter jedem Konto steht ein kleines Feld „öffnet in
Chrome · <Profilname>“. Ein Klick öffnet die Auswahl. Ohne Wahl steht dort „Kein Browser-Profil hinterlegt · Profil
wählen…“. Ein Konto ohne Wahl verhält sich wie heute.

**Wenn das Profil fehlt.** Vor dem Start prüft die App, ob es den Ordner in der Profilliste noch gibt. Fehlt er, oder
ist der Browser deinstalliert, startet die Anmeldung für dieses Konto nicht. Der Dialog sagt das und bietet die
Auswahl an. Stilles Ausweichen auf den Standard-Browser wäre wieder die alte Falle (Entscheidung E4).

**Wenn im Profil ein anderes Konto angemeldet ist.** Der Schutz bleibt unverändert: Zwischenordner, Abgleich von Konto
und Organisation, erneuter Abgleich vor dem Schreiben. Neu ist nur der Text. Statt „Melde dich dort ab“ nennt der
Dialog das Profil und das dort angemeldete Konto und bietet „Anderes Profil wählen…“ und „Nochmal versuchen“ an. Bei
gleichem Konto mit falscher Organisation sagt er genau das.

**Was sich am Sammel-Lauf ändert.** Heute hält der Lauf nach einem falschen Konto an, weil das nächste Konto dieselbe
Browser-Sitzung träfe. Hat jedes Konto sein eigenes Profil, gilt das nicht mehr. Der Lauf kann beim nächsten Konto
weitermachen und das Konto mit dem Fehler am Ende noch einmal anbieten (Entscheidung E3).

### D. Bessere Wege

**D1. Gibt es einen offiziellen, länger gültigen Login?** Nachgelesen in der Doku von Claude Code am 30.11.2026.

| Weg | Gültig | Geht | Geht nicht | Quelle |
|---|---|---|---|---|
| Browser-Login (`/login`, `claude auth login`) | festes Ende, Benutzung verlängert nicht | alles | ohne Browser-Schritt nicht erneuerbar | [authentication](https://code.claude.com/docs/en/authentication.md) |
| Jahres-Token (`claude setup-token`, dann `CLAUDE_CODE_OAUTH_TOKEN`) | ein Jahr, danach derselbe Browser-Schritt | Modell-Anfragen, auch im Terminal, auch Team und Enterprise | Remote Control, Connectoren von claude.ai; ein neues Token braucht einen Neustart der Sitzung | [authentication](https://code.claude.com/docs/en/authentication.md), [remote-control](https://code.claude.com/docs/en/remote-control.md), [mcp](https://code.claude.com/docs/en/mcp.md), [env-vars](https://code.claude.com/docs/en/env-vars.md) |
| API-Schlüssel, `apiKeyHelper` | unbegrenzt | Abrechnung nach Verbrauch | kein Abo-Kontingent | [authentication](https://code.claude.com/docs/en/authentication.md) |

- Das feste Ende ist dokumentiert, die Zahl 30 Tage nicht. Die Doku sagt: „Using Claude Code doesn't extend the login.“
  Eine Einstellung zum Verlängern gibt es weder für Nutzer noch für Admins. Admins können die Dauer nur verkürzen
  (<https://support.claude.com/en/articles/13163631-configuring-session-security-settings>). Die 30 Tage sind in
  offenen Meldungen bei Anthropic gemessen (<https://github.com/anthropics/claude-code/issues/108586>,
  <https://github.com/anthropics/claude-code/issues/92127>). Dort steht auch: Ein Login, der ohne Browser aus einem
  noch gültigen Token getauscht wird, behält das alte Ende. Das Ende hängt am Server.
- Das Jahres-Token wird laut Doku nirgends gespeichert. Man muss es selbst als Umgebungsvariable setzen. Die CLI nennt
  es in ihren eigenen Meldungen „inference-only“. Die Nutzungsanzeige (Limits je Konto) geht damit nicht: Dem Token
  fehlt das Recht, das Profil zu lesen. Die Meldung dazu hat Anthropic als „nicht geplant“ geschlossen
  (<https://github.com/anthropics/claude-code/issues/81015>). Eine verwandte Meldung, in der Anthropic die Ursache
  bestätigt, ist noch offen (<https://github.com/anthropics/claude-code/issues/79360>).
- Für WhisperM8 hieße das Jahres-Token: Die App müsste es je Konto aufbewahren und jedem Chat als Umgebungsvariable
  mitgeben. Jeder Befehl in diesem Chat könnte es lesen. Ein Schlüssel, der ein Jahr gilt, läge damit offener als der
  heutige Login im Schlüsselbund. Das Ticket schließt Wege aus, bei denen ein Schlüssel durch einen Chat läuft. Dazu
  kämen fehlende Limits auf der Konten-Seite und kein Remote Control. Deshalb: nicht empfohlen.
- `--email` füllt nur das Adressfeld vor. Ist im Browser schon ein anderes Konto bei claude.ai angemeldet, schließt
  die Anmeldung als dieses Konto ab. Der Wunsch, die Kontoauswahl zu erzwingen, ist bei Anthropic als „nicht geplant“
  geschlossen (<https://github.com/anthropics/claude-code/issues/87922>). Der Abgleich nach der Anmeldung bleibt also
  nötig, egal welcher Weg gewählt wird.
- Gute Nachricht für den Alltag: Laufende Chats übernehmen einen erneuerten Login von selbst. Dokumentiert für macOS
  ab 2.1.286 ([errors](https://code.claude.com/docs/en/errors.md)): Eine Sitzung mit demselben Konfigurationsordner
  „starts using that login on its own“. Im Programmtext der 2.1.332 liest ein Prozess vor jeder Token-Erneuerung den
  Schlüsselbund neu und nimmt einen dort liegenden neueren Login. Er schreibt seinen eigenen Stand nur zurück, wenn im
  Schlüsselbund noch sein alter Login liegt. An der echten App ist das nicht gemessen.
- Die Doku nennt einen Befehl, der das Ende eines Logins ausgibt (`claude auth status`, Feld `loginExpiresAt`, ab
  2.1.318). Damit ließe sich die Frist anzeigen, ohne dass die App den Schlüsselbund liest. Kein Teil dieses
  Vorschlags, aber ein sauberer nächster Schritt.

**D2. Was die Regeln von Anthropic dazu sagen.** Die Seite „Legal and compliance“ der Doku
(<https://code.claude.com/docs/en/legal-and-compliance.md>) erlaubt ausdrücklich, dass sich ein Nutzer mit seinem
eigenen Abo an der unveränderten Claude-CLI anmeldet, auch wenn eine Plattform die CLI hostet. Sie untersagt
Entwicklern, eine eigene claude.ai-Anmeldung anzubieten oder Anmeldedaten und Sitzungs-Tokens zu sammeln, zu speichern
oder zu vermitteln. Die Anmeldung muss über Anthropics eigenen Ablauf laufen. Folgen für diesen Vorschlag:

- Ein eigenes Anmeldefenster in der App (eingebettete Webseite je Konto) scheidet aus.
- Der empfohlene Weg ändert nichts am Umgang mit Tokens. Er lenkt nur, in welchem Browser-Fenster Anthropics eigene
  Anmeldeseite aufgeht.
- Wie der bestehende Weg über den Zwischenordner zu diesen Regeln steht, wird am Ticket geführt.

**D3. Wie vergleichbare Werkzeuge das lösen.** Siehe Abschnitt „Vergleich“ weiter unten.

### E. „Login beendet“ und „kein Login im Schlüsselbund“

Beide Zeilen beschreiben meist denselben Fall in zwei Stufen:

| Anzeige | Quelle im Code | Bedeutung |
|---|---|---|
| „Login beendet. Bitte erneuern“ (rot) | `ClaudeLoginExpiry.status` über den `ClaudeLoginExpiryStore` | Das Enddatum ist überschritten, oder der Eintrag trägt kein Refresh-Token mehr |
| „Kein Login-Token im Schlüsselbund. Erneuere ihn über ⋯ → Login erneuern…“ (gelb) | `ClaudeUsageFetchProblem.noCredentials` aus dem Abruf der Limits | Der Eintrag fehlt, oder er trägt kein Access-Token |
| „Login abgelaufen. Erneuere ihn über ⋯ → Login erneuern…“ (gelb) | `ClaudeUsageFetchProblem.loginExpired` | Der letzte Ping über die CLI meldete, dass eine Anmeldung nötig ist |

Der Weg dorthin: Erst läuft das Datum ab. Die Tokens stehen dann noch im Eintrag, und die Seite zeigt nur die rote
Zeile. Startet danach ein Claude-Prozess dieses Kontos und scheitert an der Erneuerung, leert die CLI beide Tokens und
vermerkt den Grund. Ab dann kommt die gelbe Zeile dazu, weil dem Abruf der Limits das Token fehlt. Zwei Konten mit
beiden Zeilen und eines nur mit der roten sind also derselbe Fall, einmal mit und einmal ohne geleerte Tokens.

Führt die Seite zum richtigen Schritt? Im Ergebnis ja, der Weg ist aber unnötig schwer:

- In beiden Stufen hilft derselbe Handgriff, „Login erneuern…“. Der Erneuerer kommt auch mit einem leeren oder
  fehlenden Eintrag zurecht, solange das Profil seine Kontodaten noch hat.
- Die rote Zeile sagt „Bitte erneuern“, nennt aber keinen Knopf. Die gelbe nennt den Weg über „⋯“. Der große Knopf
  „Erneuern…“ steht weiter unten in einem anderen Abschnitt.
- Zwei Zeilen in zwei Farben für eine Ursache lesen sich wie zwei Probleme.
- Der Unterschied, der wirklich zählt, ist ein anderer: Hat das Profil noch Kontodaten (erneuerbar über den Dialog)
  oder nicht (nur „Anmelden…“ über das Terminal)? Den zeigt die Seite heute nur im Menü.

Vorschlag: eine Zeile je Konto und ein Knopf in der Zeile. Mit Kontodaten: „Login beendet“ und „Erneuern“. Ohne
Kontodaten: „Kein Login“ und „Anmelden…“. Die gelbe Zeile entfällt, wenn die rote schon dasselbe sagt.

### Vergleich mit anderen Werkzeugen

Gelesen am 30.11.2026 in den öffentlichen Repos und ihrer Doku. Kein Werkzeug umgeht das feste Ende.

| Werkzeug | Anmeldung | Erneuern | Browser |
|---|---|---|---|
| [T3 Code](https://github.com/pingdotgg/t3code) | installierte CLI, `claude auth login` in einem eingebetteten Terminal | nur eine Fehlermeldung „run `claude auth login`“, kein Ablaufdatum | keine Wahl |
| [Orca](https://github.com/stablyai/orca) | `claude auth login --claudeai` im Hintergrund, direkt im Kontoordner | „Sign in again“ je Konto, kein Ablaufdatum vorab | fängt die Adresse über `BROWSER` ab und bietet „Copy sign-in link“ an, mit dem Rat, sie in einem privaten Fenster zu öffnen |
| [cc-switch](https://github.com/farion1231/cc-switch) | `claude auth login --claudeai` je Kontoordner | Ablaufanzeige ab sieben Tagen, kein gezieltes Erneuern | fängt die Adresse über `BROWSER` ab, „Link kopieren“ und Feld für den Code |
| [claude-swap](https://github.com/realiti4/claude-swap) | Zwischenordner, danach Abgleich von Adresse und Organisation | Befehl je Konto, Warnung ab sieben Tagen | setzt `BROWSER` so, dass kein Browser aufgeht, und zeigt nur die Adresse |
| [caam](https://github.com/Dicklesworthstone/coding_agent_account_manager) | `claude` mit `/login` | nur von Hand | **Browser-Profil je Konto**, öffnet Chrome mit `--profile-directory`, Firefox mit `-P` |
| Conductor, Claude Squad, ccmanager, opcode, Vibe Kanban | übernehmen den Login, der auf dem Rechner liegt | nicht gefunden | nicht gefunden |

Was daraus folgt:

- **T3 Code löst es nicht.** Es schickt den Nutzer ins Terminal und zeigt kein Ablaufdatum. Unser Dialog mit Frist,
  Vorwarnung und Schutz gegen das falsche Konto ist schon weiter.
- **`BROWSER` ist der übliche Hebel.** Orca, cc-switch und claude-swap verlassen sich auf macOS darauf. Das stützt
  den Befund aus dem Programmtext der CLI.
- **Ein Browser-Profil je Konto gibt es schon einmal**, bei caam, mit demselben Chrome-Schalter. Die Verbindung aus
  beidem (Adresse mit automatischer Rückleitung abfangen und im Profil des Kontos öffnen) hat keines der Werkzeuge.
- **Den Zwischenordner mit Abgleich** hat außer uns nur claude-swap. Orca meldet direkt im Kontoordner an und prüft
  nur, ob das Konto schon unter einer anderen Zeile geführt wird.
- **„Link kopieren“** bieten Orca und cc-switch als einzigen Weg. Als Ausweg für Safari, Firefox und Sonderfälle ist
  das auch für uns sinnvoll.

Die ältere Übersicht `wettbewerb-orca-t3code/vergleich.md` führt „Ablauf des Claude-Logins anzeigen und erneuern“ bei
Orca als „nicht gefunden“. Inzwischen hat Orca ein „Sign in again“, aber weiter keine Ablaufanzeige.

## Teil 2: Vorschlag

### Drei Wege

| | Weg 1: Dialog reparieren und Browser-Profil je Konto | Weg 2: nur Dialog reparieren | Weg 3: Jahres-Token je Konto |
|---|---|---|---|
| Behebt den verschwundenen Code | ja | ja | entfällt |
| Anmeldung geht im richtigen Profil auf | ja | nein, weiter von Hand | nur einmal im Jahr nötig |
| Handgriffe bei mehreren Konten | je Konto höchstens ein Klick auf „Autorisieren“ | wie heute, nur ohne Sackgasse | einmal im Jahr je Konto, dazu Token einrichten |
| Limits, Remote Control, Connectoren | unverändert | unverändert | Remote Control, Connectoren und die Limit-Anzeige fehlen |
| Sicherheit | unverändert | unverändert | schwächer: Jahres-Schlüssel in der Umgebung jedes Chats |
| Abhängigkeit | `BROWSER` ist für macOS nicht dokumentiert, Rückfall vorhanden | keine neue | Regeln von Anthropic zu Tokens in Werkzeugen Dritter ungeklärt |
| Aufwand | etwa 4 Tage in vier Paketen | etwa 1 Tag | etwa 4 Tage, dazu Messung und Klärung |
| Empfehlung | **ja** | als erster Schritt von Weg 1 | nein |

Verworfen, ohne eigenen Weg: ein Anmeldefenster in der App (Regeln von Anthropic, siehe D2) und jedes Ablesen von
Browser-Sitzungen, um festzustellen, welches Konto wo angemeldet ist.

### Weg 1 in Paketen

**Paket 0: Vorversuch (halber Tag, kein App-Code).** Mit einer harmlosen Adresse, ohne Anmeldung: Chrome-Profil per
Befehl öffnen in den Fällen aus Abschnitt C. Profilliste aus der App heraus lesen. Dann einmal mit einem echten
Erneuern, das ohnehin fällig ist: Greift `BROWSER`, und kommt die Rückleitung an? Ergebnis in diese Datei.

**Paket 1: Dialog reparieren (etwa 1 Tag).** Unabhängig von Paket 0 baubar. Gebaut am 30.11.2026 auf dem Branch
`fix/WM8-149-erneuern-dialog`; beschrieben in [`../features/agent-chats/claude-konten.md`](../features/agent-chats/claude-konten.md).

- Das Code-Feld prüft vor dem Senden: Eine reine Zahl wird nicht gesendet und nicht gelöscht. Der Dialog erklärt, dass
  sie in den Browser gehört. Dasselbe für eine eingefügte Adresse und einen Code ohne `#`.
- Hinweise der CLI erscheinen in der Zeile des Kontos, sobald sie kommen. Adressen werden dabei nie angezeigt oder
  geloggt.
- Ein fester Hinweis erklärt den Fall mit der Mail: Link im selben Fenster öffnen, sechsstelliger Code gehört in den
  Browser.
- Die Restzeit der zehn Minuten ist sichtbar. Nach Ablauf, Überspringen oder Stoppen steht in der Zeile, dass der
  offene Tab nicht mehr gilt.
- Schließen des Dialogs während einer laufenden Anmeldung fragt nach.
- „Link kopieren“ neben „Anmeldeseite erneut öffnen“, für alle, die die Adresse selbst in ein Fenster holen wollen.
  Die Kopie zählt als eigener Schreibvorgang auf der Zwischenablage und landet nicht im Verlauf.
- Falsche Organisation bekommt einen eigenen Text.
- Tests: die Prüfregeln des Feldes als pure Funktion, das Durchreichen der Hinweise über den vorhandenen
  `ClaudeLoginProcessRunning`-Spy, Snapshot-Fixtures für die neuen Zustände.

**Paket 2: Browser-Profil je Konto (etwa 2 Tage, nach Paket 0).**

- Profilliste lesen (Chrome, Brave, Edge, Vivaldi, Chromium), abseits des Main Threads, nur beim Öffnen der Auswahl
  und vor einem Start.
- Auswahl mit Vorschlag, Speicherung je Konto, Mitnahme beim Umbenennen, Löschen mit dem Konto.
- Hilfsprogramm im Zwischenordner, `BROWSER` in der Umgebung der CLI, Erkennung „Hilfsprogramm wurde nicht
  aufgerufen“ mit Rückfall auf die gedruckte Adresse. Das Hilfsprogramm öffnet nur Adressen von claude.ai und
  claude.com und startet den Browser über `open`, nicht als eigenen Kindprozess.
- Prüfung vor dem Start, ob Profil und Browser noch da sind.
- Sammel-Lauf: weiter beim nächsten Konto, wenn es ein eigenes Profil hat.
- Neue Texte bei falschem Konto.
- Tests: Profilliste aus Beispiel-Dateien, Aufbau des Hilfsprogramms, Entscheidung „weiter oder anhalten“ als pure
  Funktion.

**Paket 3: Konten-Seite (halber bis ganzer Tag).** Eine Zustandszeile, Knopf „Erneuern“ in der Zeile, Feld für das
Browser-Profil. Snapshot-Fixtures hell und dunkel.

Danach: Feature-Doku `claude-konten.md` nachziehen. In die `CLAUDE.md` kommt ein Satz zum Lesen der Profilliste
fremder Browser (nur lesen, nur die Liste).

### Grenze von Paket 1: Die Regeln des Code-Felds hängen an der CLI

Das Code-Feld prüft mit den Regeln der Claude-CLI 2.1.332 (langer Code mit `#`, keine Adresse, keine reine Zahl).
Ändert eine spätere CLI das Format des langen Codes, lehnt der Dialog einen gültigen Code ab, und es gibt keinen Weg,
ihn trotzdem zu senden. Vorschlag, noch nicht gebaut:

- Nach der Ablehnung „nicht der ganze Code“ bietet der Dialog klein „Trotzdem senden“ an. Reine Zahlen und Adressen
  bleiben gesperrt: Die nimmt auch die CLI nicht, und genau sie waren der gemeldete Fall.
- Die Stelle steht als eigener Punkt in der Liste, die bei einem Sprung der CLI-Version durchgesehen wird: Regeln in
  `ClaudeLoginCodeInput`, feste Zeilen in `ClaudeLoginProcessRunner.readableLines`, Text „Login successful“.

### Sicherheitsregeln, die bleiben

- Ein Login wird nie direkt im Profil erneuert, immer über den Zwischenordner mit Abgleich von Konto und Organisation.
- Logins werden verschoben, nie kopiert.
- Die App liest von einem Browser nur die Profilliste. Keine Cookies, keine Sitzungen, kein Verlauf.
- In den Daten eines Browsers wird nichts geschrieben.
- Adressen der Anmeldung, Codes und Tokens erscheinen weder im Log noch im Dialog.
- Namen und Adressen aus der Profilliste werden nicht geloggt. Gespeichert wird nur die getroffene Wahl.
- Es läuft nie mehr als eine Anmeldung, und nie eine ohne sichtbaren Dialog.

### Offen und zu messen

- Greift `BROWSER` auf macOS in der Praxis, und bleibt die Rückleitung erhalten? (Paket 0)
- Öffnet Chrome die Adresse verlässlich im genannten Profil, auch wenn es läuft? (Paket 0)
- Darf die App die Profilliste ohne Rückfrage von macOS lesen? (Paket 0)
- Laufen Chats nach dem Erneuern ohne Neustart weiter? So dokumentiert und so programmiert, an der App nicht gemessen.
- Wie lange gilt die Anmeldung bei claude.ai im Browser selbst? Laut Hilfe-Artikel 28 Tage, mit Verlängerung bei
  Benutzung (<https://support.claude.com/en/articles/10310342-how-do-i-log-out-of-all-active-sessions>). Wer ein Chrome-Profil nur fürs Erneuern benutzt, bekommt dort wahrscheinlich jedes Mal die Mail. Dann
  hilft Paket 2 trotzdem, weil der Mail-Link im zuletzt benutzten Fenster aufgeht, und das ist dann das richtige.

## Entscheidungen des Nutzers

Entschieden am 30.11.2026, in allen fünf Punkten die Empfehlung:

| | Gewählt |
|---|---|
| E1 | A: Dialog reparieren und Browser-Profil je Konto |
| E2 | A: Profilliste mit Namen und Google-Adresse lesen, nur zum Vorschlagen |
| E3 | A: Sammel-Lauf macht beim nächsten Konto weiter und bietet das hakende am Ende noch einmal an |
| E4 | A: Fehlt das hinterlegte Profil, startet die Anmeldung nicht, der Dialog bittet um eine neue Wahl |
| E5 | A: Erst Paket 1 bauen und ausliefern, danach Vorversuch und Profile |

Die Möglichkeiten im Wortlaut:

**E1. Welcher Weg?**
- A: Dialog reparieren und Browser-Profil je Konto (empfohlen). Im Alltag: „Erneuern“ klicken, je Konto einmal
  „Autorisieren“ im richtigen Chrome-Profil, fertig.
- B: Nur den Dialog reparieren. Im Alltag: Der Code-Hänger ist weg, das richtige Profil holst du weiter von Hand nach
  vorn.
- C: Zusätzlich das Jahres-Token untersuchen. Im Alltag: seltener anmelden, aber ohne Remote Control, ohne
  Connectoren und mit einem Schlüssel, den jeder Chat lesen kann.

**E2. Darf die App die Profilliste deiner Browser lesen, um das passende Profil vorzuschlagen?**
- A: Ja, mit Namen und Google-Adresse der Profile, nur zum Vorschlagen (empfohlen). Im Alltag: Die Auswahl markiert
  meist schon das richtige Profil.
- B: Nur die Namen der Profile, keine Adressen. Im Alltag: Du suchst das Profil selbst aus der Liste.
- C: Gar nichts lesen. Im Alltag: Du trägst den Ordnernamen des Profils von Hand ein.

**E3. Wie soll die Sammel-Erneuerung laufen, wenn ein Konto hakt?**
- A: Weiter mit dem nächsten Konto, das hakende am Ende noch einmal anbieten (empfohlen, sobald jedes Konto sein
  Profil hat). Im Alltag: Ein Problem bei einem Konto hält die anderen fünf nicht auf.
- B: Wie heute anhalten, bis du entschieden hast. Im Alltag: mehr Kontrolle, mehr Wartezeit.

**E4. Was passiert, wenn das hinterlegte Browser-Profil nicht mehr existiert?**
- A: Die Anmeldung für dieses Konto startet nicht, der Dialog bittet um eine neue Wahl (empfohlen). Im Alltag: Du
  landest nie unbemerkt im falschen Fenster.
- B: Im Standard-Browser öffnen wie heute, mit Hinweis. Im Alltag: Es geht sofort weiter, mit der alten Gefahr.

**E5. In welcher Reihenfolge?**
- A: Erst Paket 1 (Dialog) allein bauen und ausliefern, dann Vorversuch und Profile (empfohlen). Im Alltag: Der
  Code-Hänger ist in ein bis zwei Tagen behoben, die Profile kommen danach.
- B: Alles zusammen. Im Alltag: eine Umstellung statt zwei, aber der Hänger bleibt einige Tage länger.

## Belege

- Code der App: `WhisperM8/Services/AgentChats/ClaudeLoginRenewer.swift`, `ClaudeLoginRenewalSession.swift`,
  `ClaudeLoginProcess.swift`, `ClaudeLoginExpiry.swift`, `ClaudeLoginExpiryStore.swift`,
  `ClaudeAccountUsageFetcher.swift`; `WhisperM8/Views/Settings/Pages/ClaudeLoginRenewalSheet.swift`,
  `AgentChatsClaudeAccountsTab.swift`.
- Claude-CLI 2.1.332, installiert am 25.11.2026: Hilfetext von `claude auth login` und der eingebettete Programmtext
  (Prüfung eingefügter Codes, Öffnen des Browsers, Aufbau der Anmelde-Adressen, Token-Erneuerung). Nur gelesen.
- Doku von Claude Code und Hilfe-Artikel von Anthropic, abgerufen am 30.11.2026, Adressen im Text.
