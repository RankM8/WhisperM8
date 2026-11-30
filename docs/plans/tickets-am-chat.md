---
status: Bau freigegeben (30.11.2026), alle sechs Pakete nacheinander; Schritt 0 gemessen, Paket 1 in main, Paket 2 gebaut
stand: 2026-11-30
feature: Tickets am Chat — Reiter in der rechten Spalte, verlässliches Verknüpfen, Einrichtung per Befehl
branch: feat/WM8-145-tickets-am-chat
---

# Tickets am Chat: Plan

Ticket `WM8-145`. Klick-Entwurf: [`../design/tickets-am-chat.html`](../design/tickets-am-chat.html).
Ist-Zustand des Ticket-Systems: [`../features/tickets.md`](../features/tickets.md).
Alle Zeilenangaben beziehen sich auf `92de20d4`. Beispiele verwenden erfundene Tickets (`ABC-12`).

## Kurz

1. **Das Verknüpfen klappt meist, man sieht es nur nicht.** Ein Reiter „Tickets“ und eine Marke am Chat zeigen es,
   auch im Raster.
2. **Die Verknüpfung kommt zu spät,** in einer Messung 21 Sekunden nach dem Start. Künftig gehört sie dazu:
   `chats new --ticket ABC-12`, mehrfach möglich. Falsche Tickets verhindern den Start, ein Ausfall von Linear nicht.
3. **Ein Chat-Wechsel kostet bei Linear nichts.** Ein gemeinsames Verzeichnis je Workspace liefert Verknüpfungen und
   Ticket-Text. Das Board füllt es mit. Ob es sich so günstig laden lässt, wird **vor** Paket 1 gemessen.
4. **Zwei Arten:** „Arbeitet daran“ ist die heutige Verknüpfung in Linear. „Zur Ansicht“ (`tickets present`) steht nur
   in der App und ändert nichts in Linear (E9).
5. **Schreiben aus der App** (hinzufügen, lösen) bricht die Regel „Die App liest nur“ und braucht eine Entscheidung
   (E1). Es kommt als letztes Paket.
6. **Der Key läuft nie durch den Chat.** Der Chat schaltet ein, öffnet die vorhandene Einstellungsseite und prüft
   danach das Ergebnis. Der Zwischenablage-Verlauf nimmt Linear-Keys nicht mehr auf.

## Teil 1: Ist-Stand

### Rechte Spalte und Chat-Kopf

| Was | Wo |
|---|---|
| Die Spalte kennt nur das gewählte **Projekt**, keinen Chat | `Views/ProjectDetailPanel.swift:16`, eingebaut in `Views/AgentChatsView.swift:546-550` |
| Das gewählte Projekt kann kurz vom Projekt des gewählten Chats abweichen | `AgentChatsView.swift:464-470` |
| Ab Werk zu; der Zustand übersteht einen Neustart vermutlich nicht | `AgentChatsView.swift:247` (`@SceneStorage`), `AgentChatsWindowAccessor.swift:53` |
| 292 pt breit, mindestens 260 pt; die Mindestbreite geht vor den 480 pt für den Inhalt | `Views/InspectorWidthResolver.swift:10-21` |
| Git-Wächter nur bei sichtbarem Panel; eingeklappte Ordner in `@State`; freie Fläche im Kopf verschiebt das Fenster | `ProjectDetailPanel.swift` |
| Einzelansicht: Kopf mit vielen Knöpfen, Projektpfad wird gekürzt | `AgentChatsView.swift:2068-2115`, `:2365` |
| Raster: eine Workspace-Zeile **ersetzt** diesen Kopf, jede Kachel hat einen eigenen, 28 pt hoch | `AgentChatsView+TabStrip.swift:473`, `AgentChatsView+Grid.swift:369`, `:860`, `:895` |

### Verknüpfung und Einrichtung

| Was | Wo |
|---|---|
| Ein Anhang je Chat und Ticket; nur „arbeitet …“ gilt als laufend | `Services/Tickets/TicketChatLinkFormat.swift`, `docs/features/tickets.md:286` |
| `link` verknüpft und setzt ein nicht begonnenes Ticket auf „in Arbeit“ (außer `--no-status`) | `CLI/TicketsCLIRunner.swift:176` |
| `done` beendet (Spur bleibt), `unlink` löscht | `TicketsCLIRunner.swift:199`, `:322` |
| Schreibschutz zwischen Workspaces | `TicketsCLIRunner.swift:80` (`guardChat`) |
| `chats new` kennt keine Tickets | `CLI/ChatsLiveCommands.swift:499`, `:613`; `AgentControlRequestHandler+SessionNew.swift:96` |
| `tickets(linkedTo:)` nutzt nur `tickets mine` | `LinearTicketSource.swift:178`, `TicketsCLIRunner.swift:172` |
| Das Board holt offene Tickets samt Text und bis zu acht Verknüpfungen; den Filter auf die Adresse des Anhangs nutzt es schon, bei erledigten Tickets | `LinearTicketSource.swift:35`, `:54-58` |
| Einschalten geht nur in Einstellungen › Tickets. Dort gibt es auch Key-Feld, Prüfung bei Linear und Ablage im Schlüsselbund | `TicketsSettingsPage.swift:10`, `:118`, `TicketsSettingsModel.swift:220` |
| Der Skill empfiehlt für den Key `pbpaste \| …` | `whisperm8-tickets-skill.md:161` |

## Teil 2: Befunde

1. **Lücke nach dem Start (ein Messwert, 30.11.2026).** Start 17:48:38 UTC, um 17:48:57 meldete `tickets mine` noch
   „kein Ticket“, um 17:48:59 änderte Linear das Ticket. Der Skill lässt genau in dieser Lücke nachsehen (`:35`).
2. **Titel und Verknüpfung vergleicht niemand.** Ein Chat mit `ABC-12` im Titel, der an `ABC-40` hängt, gilt im Board
   als ordentlich verknüpft.
3. **„Entfernen“ hat zwei Bedeutungen.** Löscht die App nach getaner Arbeit die Verknüpfung, fehlt die Spur
   „abgegeben von …“ (`TicketBoardModel.swift`, `isHandedOver`).
4. **Der Skill allein reicht nicht.** Er wird nur geladen, wenn das Modell ihn für passend hält. In der Skill-Liste
   einer Sitzung stand er ohne Beschreibung. Codex und Antigravity laden das Plugin nicht.
5. **Die Pause nach „Rate limited“ gilt nur je Fenster** (`TicketBoardStore.swift:53`, `TicketBoardScreen.swift:104`),
   das Budget aber je Key.
6. **Ein kopierter Linear-Key landet im Klartext im Zwischenablage-Verlauf,** wenn die Quelle ihn nicht als
   vertraulich markiert. Maskiert wird nur die Ausgabe der Kommandozeile (`ClipboardCLICommand.swift:136`, `:390`).
   Aus dem Code gelesen. Ob Linear beim Kopieren markiert, ist nicht geprüft.
7. **Die Logik von `link` steckt in der Kommandozeile.** Vor einer Nutzung in der App gehört sie in einen Dienst.
8. **Für „bespricht nur“ gibt es nichts.** `link --no-status` lässt den Status stehen, der Chat steht trotzdem als
   Bearbeiter am Ticket. Ein Linear-Anhang mit anderem Text gälte als beendet, also als „abgegeben“.
9. **Wer nur bespricht, gilt als Lücke.** Nach `whisperm8-tickets-skill.md:96` und `whisperm8-jarvis-skill.md:667-670`
   verknüpft oder stoppt ein Supervisor solche Chats.
10. **Nach einem Neustart ist die Spalte vermutlich zu.** `@SceneStorage` hängt laut Kommentar
    (`AgentChatsView.swift:258-261`) an der Wiederherstellung durch macOS, und die ist aus. Nicht mit einem Neustart
    geprüft.
11. **Hintergrund-Agents können sich nicht ausweisen.** Die App erkennt einen Chat nur an, wenn dessen Terminal in der
    Prozesskette des Aufrufers steht (`AgentControlServer+CallerIdentity.swift`). Claudes Daemon gehört nicht dazu.

## Teil 3: Zielbild

### Reiter

- Zwei Reiter: **„Changes“** (deutsch „Änderungen“, sonst wie heute mit Projekt, Branch und vier Knöpfen) und
  **„Tickets“** mit der Gesamtzahl. „Aktualisieren“ steht unten im Ticket-Reiter. So bleiben oben auch bei 260 pt
  mindestens 40 pt frei, um das Fenster zu verschieben.
- **Der Ticket-Reiter hängt am gewählten Chat,** nicht am gewählten Projekt. Team und Workspace folgen aus
  `selectedSession.projectID`. Arbeitsordner neben dem Projekt zählen zum Haupt-Projekt
  (`AgentProjectDisplay.displayProjectID`). „Changes“ bleibt am gewählten Projekt. Jede Antwort und jede Aktion trägt
  die Chat-ID. Passt sie nicht mehr, ändert sie die Ansicht nicht. Eine Aktion gilt weiter für den Chat vom Klick.
- **Automatische Wahl:** Hat der Chat ein Ticket (gleich welcher Art), zeigt die Spalte „Tickets“, sonst „Changes“. Die
  Wahl des Nutzers gilt je Chat bis zum Neustart der App. Ein neues Ticket hebt sie nicht auf.
- **Die App merkt sich, ob die Spalte offen ist** (Befund 10), bei jeder Antwort auf E2. Der letzte vom Nutzer gesetzte
  Zustand ist der Startwert für jedes Fenster, schon vor dem ersten Layout. Danach führt jedes Fenster seinen eigenen.
- **Inhalt:** bei mehreren Tickets oder einem Ticket zur Ansicht oben eine Liste mit Nummer **und Titel**. Sie scrollt
  ab etwa sechs Zeilen für sich. Darunter das gewählte Ticket mit Status, Priorität, Person, Kästchen (`1/3`), Labels
  und Text (`TicketTextDocument`), bei mehreren dazu „‹ 1 von 3 ›“. Den **Verlauf lädt erst ein Klick** auf „Verlauf laden“.
- **Knöpfe:** „In Linear öffnen“, „Link kopieren“, dazu je nach Art „Lösen…“ oder „Daran arbeiten…“ (beide Paket 6).
  „In Linear öffnen“ ruft `LinearLinkOpener.openInLinear` auf: Linear-App, oder Browser, wenn in den Einstellungen so
  gewählt oder ohne Linear-App. Es springt **nie** ins Board. Das täte nur der Weg für ⌘-Klicks im Chat (`.chatClick`),
  weil `linearLinkTarget` ab Werk auf `.board` steht.
- **Sonderfälle:** Im Ticket-Modus gibt es nur „Changes“. Terminal-Tabs haben keinen Ticket-Reiter. Supervisor-Chats
  (Titel beginnt mit „Jarvis“) brauchen kein Ticket, und der Reiter sagt das. Beendete Verknüpfungen lädt „Frühere
  Tickets anzeigen“ erst nach dem Klick.

### Marken am Chat

- **Einzelansicht** (`activeChatStatusRow`) und **Raster** (`gridPaneHeader`, in jeder Kachel) zeigen dieselbe Marke:
  `ABC-12` oder `ABC-12 +2` für Arbeit, dazu ein **Auge mit Zahl** (`3`) für Tickets zur Ansicht. Mehr Text passt dort
  nicht. Bedienungshilfe und Hinweistext nennen alles ausgeschrieben, im Reiter steht es in Worten.
- **Ein Klick** wählt den Chat (im Raster zuerst die Kachel), öffnet die Spalte in **diesem** Fenster und zeigt
  „Tickets“. Nötig ist dafür kein Überfahren.
- **Enge Kacheln** (unter 340 pt, abzüglich Zusätzen im Kopf) zeigen nur ein Ticket-Symbol mit der Gesamtzahl, bei weniger Platz gar keine Marke
  (Prüfung von Paket 2: Sonst würde der Kopf abgeschnitten). Status-Punkt und Start-Knopf
  bleiben. Gekürzt wird zuerst der Titel.
- Weichen Titel und Verknüpfung ab, bekommt die Marke ein Ausrufezeichen, auch im Raster.
- **„+ Ticket“** steht nur in der Einzelansicht und ab Paket 5: in Projekten mit Team, bei frischem Stand und wenn der
  Chat kein Ticket hat. Nicht bei Supervisor-Chats und Terminal-Tabs, nicht in Kacheln.
- Je Chat ein eigener Wert, nach dem Vorbild von `AgentChatTasksStore`. Eine Änderung zeichnet nur diese Marke und den
  offenen Reiter neu, nie Seitenleiste, Tab-Leiste oder das ganze Raster.

### Spalte beim Chat-Wechsel (E2)

- **A (Empfehlung):** Die Spalte bleibt, wie der Nutzer sie lässt. Einmal geöffnet bleibt sie offen, auch nach einem
  Neustart.
- **B:** Wechselt der Nutzer zu einem Chat mit einem schon bekannten Ticket, öffnet sie sich und bleibt offen. Sie
  bleibt zu,
  - wenn er sie in diesem Chat geschlossen oder dort „Changes“ gewählt hat (bis zum Neustart der App),
  - im Raster und im Ticket-Modus,
  - wenn dem Terminal weniger als 480 pt blieben,
  - beim App-Start, beim bloßen Nachrücken der Auswahl und bei `tickets present`,
  - wenn Linear erst nach dem Wechsel antwortet.

  Automatisches Öffnen ändert den gespeicherten Startwert nicht.

### Verzeichnis: ein Chat-Wechsel kostet null Anfragen

**Feste Regel:** Chat-, Kachel- und Reiterwechsel, das Blättern und das Öffnen der Spalte lösen **keine** Anfrage bei
Linear aus. Text und Verknüpfungen kommen aus dem Verzeichnis. Nur der gemeinsame Takt, Meldungen nach einer
Änderung, ausdrückliche Klicks und Befehle fragen nach.

`TicketLinkIndex` (neu) gibt es einmal je App, aufgeteilt nach Workspace, nur im Speicher.

- **Abfrage:** offene Tickets mit einem WhisperM8-Anhang, mit den Feldern des Boards (`boardFields`, also samt Text
  sowie laufenden **und** beendeten Verknüpfungen). So ist ohne Nachfrage zu erkennen, dass ein Chat abgegeben hat.
  Seiten zu 100, höchstens fünf. Ist danach noch etwas übrig, gilt der Stand als unvollständig.
- **Takt:** beim ersten sichtbaren Agent-Chats-Fenster, danach alle fünf Minuten, solange eines sichtbar und die
  Ticket-Ansicht an ist. Nie ausgelöst durch einen Wechsel.
- **Teilt sich die Abfragen mit dem Board:** Jeder vollständige Board-Abruf ersetzt im Verzeichnis den Stand seines
  Teams. Haben alle eingerichteten Teams des Workspaces einen Stand, der jünger als fünf Minuten ist, entfällt der
  Takt. Ein eigener Abruf bleibt nötig, solange noch keiner gelungen ist, im Takt bei Tickets aus nicht
  eingerichteten Teams und sonst alle 30 Minuten: Solche Tickets sieht kein Board (Befund aus der Prüfung von Paket 1). Wartet für denselben Workspace schon ein Board-Abruf, beginnt der Takt erst danach und prüft dann neu. Je
  Workspace läuft höchstens ein Abruf des Verzeichnisses. Es zählt der **Beginn** eines Abrufs: Eine alte Antwort
  überschreibt keine neuere. Ein unvollständiger Board-Abruf (500-Ticket-Grenze) ersetzt nichts, ein
  unvollständiger eigener Abruf erst einen überholten Stand (Teil 5).
- **Nach einer Änderung:** `link`, `unlink`, `done` und `status` melden sich über den Socket (`tickets.linksChanged`, nur mit dem
  Workspace), ebenso das Verknüpfen aus `chats new --ticket`. Die App fasst zwei Sekunden lang zusammen und lädt
  höchstens alle zehn Sekunden neu, mit einer Obergrenze je Stunde (Teil 5). Es zählt, was Linear
  antwortet. Für diesen Abruf genügt kein älterer Board-Stand.
- **Gemeinsame Pause:** `LinearRateGate` (neu) hält sie je Workspace für Verzeichnis, Board, Verlauf und `present`.
- **Schalter aus:** kein Netz und kein Schlüsselbund, laufende Antworten werden verworfen.

### Abgleich von Titel und Verknüpfung

Eine pure Regel (`TicketTitleCheck`) für Reiter, Marke und `tickets board`. Sie prüft nur eine Nummer am Titelanfang,
deren Team eingerichtet ist („UTF-8“ zählt also nicht). Tickets „zur Ansicht“ zählen nie als Verknüpfung.

| Titel nennt `ABC-12` und … | Ergebnis |
|---|---|
| `ABC-12` ist verknüpft, auch beendet bei offenem Ticket (abgegeben) | passt |
| nichts ist verknüpft | „ABC-12 steht im Titel, ist aber nicht verknüpft“ |
| nur `ABC-40` ist verknüpft | „Im Titel steht ABC-12, verknüpft ist ABC-40“ |
| `ABC-12` ist erledigt (nur wenn der Board-Stand es zeigt) | „ABC-12 im Titel ist erledigt“ |

- **Im Zweifel kein Hinweis:** bei einem Stand älter als 10 Minuten oder einem unvollständigen Stand, oder wenn das
  Ticket im Verzeichnis fehlt (es kann erledigt sein oder keinen WhisperM8-Anhang haben) und kein vollständiger
  Board-Stand des Teams das klärt. Bei mindestens acht geladenen Anhängen (auch fremden) kann der gesuchte fehlen, dann
  gibt es auch keinen Hinweis. Nachgefragt wird dafür nie.
- **Reiter:** „So lassen“ blendet den Hinweis für diesen Titel bis zum Neustart aus, „Verknüpfen…“ kommt mit Paket 6.
- **Board:** Der Abschnitt „Titel und Verknüpfung“ (`--json`: `linkIssues`) nennt zusätzlich laufende Chats, die noch an
  einem erledigten Ticket hängen. Er nutzt nur den ohnehin geladenen Board-Stand. Mehrere Chats am selben Ticket sind
  kein Fehler.

### Verknüpfen beim Start

`chats new … --ticket ABC-12 --ticket ABC-40` (höchstens zehn, doppelte zählen einmal, `--no-status` wie bei `link`):

1. Argumente, Projektordner und Workspace prüfen (ohne Netz), dann die Tickets lesen, insgesamt höchstens 25 Sekunden.
   Den ermittelten Ordner bekommt auch `session.new`. Terminal-Tabs lehnen `--ticket` ab.
2. **Sicher falsch** (Ticket gibt es nicht, Team unbekannt oder nicht eindeutig, falscher Workspace): **kein** Chat,
   Exit 3 oder 4. Das gilt auch, wenn gleichzeitig Linear ausfällt.
3. **Gerade nicht prüfbar** (Netz, „Rate limited“, Key fehlt oder abgelehnt, unklare Antwort): Der Chat startet
   **ohne** Verknüpfung, ohne späteren Schreibversuch.
4. Sonst: `session.new`, dann je Ticket verknüpfen und bei Bedarf auf „in Arbeit“ setzen. Was gelungen ist, bleibt.
5. Das Ergebnis nennt jedes Ticket (`--json`: `tickets: [{key, checked, linked, error}]`). Fehlt eine Verknüpfung,
   endet der Befehl mit einem **eigenen Exit-Code**, nennt den fertigen `tickets link`-Befehl und warnt davor,
   `chats new` zu wiederholen.
6. Antwortet die App auf `session.new` nicht (Exit 5), wird nichts verknüpft: erst nachsehen, nicht wiederholen.

`tickets link ABC-12 ABC-40` nimmt mehrere Tickets: erst alle prüfen, dann einzeln schreiben. Kommandozeile und App
nutzen `TicketLinkService` (neu) mit Schreibschutz, Verknüpfen, Beenden, Löschen und Statuswechsel.

### „Zur Ansicht“ (E9)

| | Arbeitet daran | Zur Ansicht |
|---|---|---|
| Befehl | `tickets link`, `chats new --ticket` | `tickets present` |
| Steht in | Linear, für alle sichtbar | nur auf diesem Mac |
| Status | „in Arbeit“, wenn noch nicht begonnen (in der App nur mit Häkchen) | bleibt immer gleich |
| Board, `mine`, „Mit Agent“, Titel-Abgleich | zählt | zählt nie; das Board ergänzt nur „zeigt 3 Tickets“ |
| Endet | `done` oder `unlink`, in der App „Lösen…“ | mit einem Klick auf × oder von selbst |

- **Befehl:** `tickets present ABC-12 ABC-40` legt dazu, `--replace` ersetzt, `--remove` und `--clear` nehmen weg,
  `--list` zeigt die Liste. Alles oder nichts, beim Wiederholen kommt dasselbe heraus. Wegnehmen und `--list` gehen
  ohne Netz. Andere Workspaces sind erlaubt, weil nur gelesen wird; die Zeile nennt den Workspace.
- **Wer darf:** jeder Chat in seiner eigenen Spalte, mit geprüftem Token wie beim Jarvis-Board. **Mit `--chat <ID>` nur
  der Supervisor:** geprüftes Token, sein in der App gespeicherter Titel beginnt mit „Jarvis“, und der Zielchat gehört
  zum selben Projekt und ist nicht archiviert. Es steht im Audit. Alle anderen lehnt die App ab.
- **Hintergrund-Agents** (`claude --bg`, Befund 11) können nicht selbst zeigen, auch nicht im Tab mit `claude attach`.
  Der Befehl erklärt das, sie nennen Tickets dann im Text. Der Supervisor kann ihnen Tickets hinlegen. Die
  Identitätsprüfung wird dafür nicht gelockert. Das Token endet mit dem Prozess (`AgentTerminalView.swift:1072`).
- **Stört nicht:** kein Wechsel von App, Chat, Fokus oder Diktat-Ziel, die Spalte bleibt, wie sie ist. Ein vom Nutzer
  gewähltes Ticket bleibt offen. Zum Schreiben nach Linear fehlt dem Dienst dahinter jede Möglichkeit.
- **Höchstens 10 Tickets** je Chat. Mehr lehnt die App ab, die alte Liste bleibt.
- **Dauer:** sieben Tage nach dem letzten Zeigen. Archivieren oder Löschen des Chats entfernt sie sofort, × geht
  jederzeit. Stoppen, Fortsetzen und Neustart ändern nichts.
- **Kein eigener Takt:** `present` prüft die Tickets bei Linear und lädt dabei Titel, Status und Text. Danach
  aktualisieren nur „Aktualisieren“ und, ohne Mehrkosten, Verzeichnis und Board. Öffnen oder Wechseln lädt nichts.
  Nach einem App-Start lädt die App fehlende Titel **einmal gesammelt**, unabhängig vom gewählten Chat, mit höchstens
  20 Anfragen. Für den Rest steht „Titel laden“ neben der Nummer.
- **Speicher:** `chat-shown-tickets.json` enthält nur Chat-ID, Nummer und Zeitpunkt. Nur die App schreibt, abseits des
  Main Threads, atomar und nacheinander. Angezeigt wird erst nach dem Speichern. Eine unlesbare Datei überschreibt sie
  nicht. Aufgeräumt wird beim Laden und Schreiben, nie mit einem leeren oder noch nicht geladenen Workspace. Weil es
  eine Datei ist, muss nichts ins Übergabe-Manifest.
- **Regel dazu:** „Wer an einem Ticket arbeitet, steht nur in Linear. Die App merkt sich zusätzlich nur, welche Tickets
  ein Chat zeigt.“ Nicht infrage kamen ein Linear-Anhang (Befund 8), ein Feld im Workspace (jede Änderung löst in jedem
  Fenster Arbeit über alle Chats aus) und nur der Arbeitsspeicher (nach jedem Neustart leer).
- **Zeigen und Arbeiten:** Bei beiden Arten steht das Ticket nur unter „Arbeitet daran“. Bestätigt ein frischer Stand
  die laufende Verknüpfung, fällt der Eintrag „zur Ansicht“ weg. Nach `done` kommt er nicht zurück.
- **Skills außerhalb dieses Repos** bekommen nur den neutralen Baustein aus Teil 7, und zwar dort, wo sie liegen. Namen
  und Inhalte anderer Projekte kommen nie hierher. Kennt eine ältere Version `present` nicht (Exit 1), nennt der Chat
  die Tickets im Text und weicht nie auf `link` oder `open` aus.
- **Codex und Antigravity** laden das Plugin nicht. Der Befehl funktioniert in ihren Terminal-Chats, sie erfahren davon
  aber nur aus dem Auftrag und aus `tickets --help`. Für die Einrichtung gilt dasselbe. Eigene Skills für sie gehören
  nicht zu diesem Ticket.

### Hinzufügen und lösen in der App

- **Feld:** Nummer, Linear-Adresse oder Wörter. Wörter suchen im Speicher. Ist der Board-Stand älter als zwei Minuten,
  lädt ihn der Klick auf „Ticket hinzufügen“ einmal nach. Beim Tippen gibt es keine Anfrage, eine Nummer oder Adresse
  kostet nach Enter höchstens eine. Das Feld liegt in der Spalte, nicht in einem eigenen Fenster.
- **Zwei Knöpfe, keiner vorausgewählt:** **„Nur ansehen“** (Paket 5) und **„Chat arbeitet daran“** (Paket 6, braucht
  E1). Nur zum zweiten gehört „Auf ‚in Arbeit‘ setzen“. Das Kästchen erscheint nur bei nicht begonnenen Tickets und ist
  **nicht vorausgewählt**: Ein Statuswechsel, den das ganze Team sieht, soll ein bewusster Klick sein. `tickets link`
  bleibt, wie es ist. Das Feld zeigt den genauen Namen des Anhangs („Chat: …“). Andere Workspaces gehen nur zum Ansehen.
- **„Lösen…“** fragt nach: „Fertig mit diesem Ticket“ (Spur bleibt) oder „Falsch verknüpft“ (wird gelöscht). Der Status
  bleibt. Es gibt keinen Abschluss-Kommentar. Wer gebaut hat, gibt weiter mit `tickets done --built …` ab.
- **Neue Schreibregel (nur mit E1 A):** Die App schreibt nur Verknüpfungen und, mit Häkchen, den Wechsel auf „in
  Arbeit“. Das geschieht nur nach einem Klick, mit dem Schreibschutz der Kommandozeile und abseits des Main Threads.

### Einrichtung per Befehl

| Befehl | Was er tut |
|---|---|
| `tickets setup --check [--json]` | Stand und **nächster Schritt**: Ansicht, Keys je Workspace (nur ob vorhanden), sichtbare Teams, Team dieses Ordners. (`--status` ist bei `setup` schon vergeben.) |
| `tickets setup --enable` / `--disable` | Schaltet über den Socket (`tickets.setEnabled`), mit Audit. Nur die App schreibt. Läuft sie nicht: Exit 5. |
| `tickets setup --open-settings` | Öffnet Einstellungen › Tickets und setzt den Cursor ins Key-Feld, antwortet sofort, ohne Warteschleife. Ist die Ansicht aus, lehnt der Befehl ab und nennt `--enable`. |
| `tickets setup --team ABC --project .`, `tickets doctor` | wie heute |

- **Kein eigenes Fenster:** Die Seite prüft den Key schon bei Linear und legt ihn ab. Für einen einmaligen Schritt
  lohnt sich kein zweites Fenster mit Warteschleife. Niemand muss die Seite suchen, der Chat öffnet sie.
- **Key-Feld:** Der Knopf zum Anzeigen entfällt auf dieser Seite. So steht der Key auf keinem Bildschirmfoto, und eine
  falsche Eingabe meldet die Prüfung. `FocusableTextField` kann den Cursor noch nicht gezielt ins Feld setzen. Das
  kommt als einmaliger Wunsch dazu, nicht bei jedem Neuzeichnen.
- **Der Chat** bittet den Nutzer um ein „fertig“ und ruft dann `--check` auf. Er bekommt nie den Key, auch nicht
  gekürzt. `--key-stdin` bleibt für Skripte, `pbpaste | …` wird nicht mehr empfohlen.
- **Zwischenablage-Verlauf, gleich mit dabei:** Ist der kopierte Text (ohne Leerraum am Rand) als Ganzes ein
  Linear-Key, wird der gesamte Eintrag nicht gespeichert, auch nicht als RTF oder HTML. Die Regel ist die vorhandene
  `linear-key` (`ClipboardSecretMasker.swift:46`), als eigene pure Prüfung auf den ganzen Text. Sie sitzt in
  `ClipboardMonitor.startRead` **nach dem Lesen und vor `store.add`** (`:286`). `ClipboardHistoryCore.decide` kennt den
  Text noch nicht. Längere Texte mit einem Key darin und andere Schlüssel-Arten bleiben wie heute.
- **Nach dem Speichern:** Steht genau dieser Key noch in der Zwischenablage, leert die App sie und meldet den eigenen
  Schreibvorgang an (`ClipboardInternalWrites.claim`). Ältere Verlaufseinträge mit genau diesem Text löscht sie, auch
  angeheftete. Andere Verlaufs-Werkzeuge, andere Geräte und Backups erreicht sie nicht.

## Teil 4: Userflow

- **Der Supervisor startet:** `chats new … --ticket ABC-12`. Der Befehl prüft, startet und verknüpft. Kurz darauf steht
  die Marke am Chat, auch in der Kachel. `tickets board` zeigt in jeder Runde Abweichungen.
- **Der Nutzer startet selbst:** Ab Paket 5 steht „+ Ticket“ im Kopf. Er sucht ein Ticket und wählt „Nur ansehen“ oder
  (Paket 6) „Chat arbeitet daran“. Er kann auch den Chat bitten, sich mit `tickets link` zu verknüpfen.
- **Lesen:** Ein Klick auf die Marke öffnet die Spalte. Er geht die Tickets durch, lädt bei Bedarf den Verlauf oder
  öffnet das Ticket in Linear.
- **Besprechen:** Der Produkt-Chat ruft `tickets present --replace …` auf, die Tickets stehen unter „Zur Ansicht“. Beim
  nächsten Thema ersetzt er sie, am Ende leert er die Liste. Soll gebaut werden, bekommt der bauende Chat das Ticket.
- **Lösen (Paket 6):** „Lösen…“, dann „Fertig“ oder „Falsch verknüpft“. Bei einem Fehler zeigt die App den echten Stand
  und den Grund.
- **Einrichten:** Der Entwickler sagt „Richte die Linear-Tickets ein“. Der Chat prüft (`--check`), schaltet ein
  (`--enable`) und öffnet bei Bedarf die Einstellungen (`--open-settings`). Der Entwickler trägt dort den Key ein und
  meldet sich. Dann fragt der Chat nach dem Team, wenn mehrere passen, ordnet den Ordner zu und prüft mit `doctor`.

## Teil 5: Kosten bei Linear, Ausfälle

Grenze je Key und Stunde: 2.500 Anfragen und 3.000.000 Punkte. Nach der ersten Anfrage nannte Linear 2.499 als Rest.
Gemessen am 30.11.2026: Tickets eines Chats **1 Anfrage, 80 Punkte** je Workspace, ein Ticket **1 Anfrage, 150 Punkte**,
ein Board-Abruf laut `doctor` 2 Anfragen und 142 Punkte (mehr offene Tickets kosten mehr).

| Auslöser | Anfragen |
|---|---|
| Chat-, Kachel- oder Reiterwechsel, Blättern, Spalte öffnen, Suchwörter tippen | **0** |
| Verzeichnis | höchstens 12 je Stunde, Key und Seite; 2, wenn das Board alle Teams frisch hält und es keine Tickets aus nicht eingerichteten Teams gibt |
| Nach Änderungen | 1 je Seite und Bündel, mit Obergrenze (unten) |
| „Aktualisieren“ | Verzeichnis (1 je Seite, höchstens alle zehn Sekunden), dazu nur der geladene Verlauf und Tickets zur Ansicht, die sonst fehlen |
| „Verlauf laden“ | 1 |
| „Frühere Tickets anzeigen“ | 1 je Workspace |
| `present`, bis zu 10 Tickets | 1 je Workspace, wenn eine Sammelabfrage geht, sonst 1 je Ticket |
| „Ticket hinzufügen“ öffnen | 0, sonst ein Board-Abruf |
| Start mit einem Ticket | 1 zum Prüfen, 1 zum Verknüpfen, 1 für den Status |

**Schritt 0, live messen, vor der ersten Zeile von Paket 1.** Nur lesend, mit dem vorhandenen Key im Schlüsselbund, der
nie ausgegeben wird. Über die Kopfzeilen der Antworten, für jeden eingerichteten Workspace. Im Repo stehen nur die
Ergebnisse dieses Projekts.

| | Variante 1 (bevorzugt) | Variante 2 |
|---|---|---|
| Filter | offen **und** Adresse des Anhangs beginnt mit `whisperm8://chat/` | dazu Untertitel beginnt mit „arbeitet“, beides **am selben Anhang** |
| Vorteil | liefert auch beendete Verknüpfungen | vielleicht weniger Seiten |
| Zu klären | Nimmt Linear den Filter ohne Team an? Seiten, Punkte, Dauer | Nimmt Linear den Filter an, und prüft es beides am selben Anhang? Seiten, Punkte, Dauer |

Variante 1 ist zugleich der Rückfall, falls Linear den Untertitel nicht filtert. Erledigte Tickets zählen nicht mit,
eine lange Historie allein macht sie also nicht teurer. Viele **offene** Tickets mit altem Anhang aber schon.

1. Variante 1 mit höchstens zwei Seiten je Workspace: Takt fünf Minuten (unter 1 % der Anfragen).
2. Drei oder vier Seiten: Takt zehn Minuten. Hinweise auf Abweichungen gelten dann bis zu 15 Minuten nach dem Abruf.
3. Sonst Variante 2 mit denselben Grenzen. Die App behauptet dann nie „nicht verknüpft“, das tut nur das Board.
4. **Passt nichts davon, beginnt Paket 1 nicht,** und der Plan geht zurück in die Beratung. Das gilt auch, wenn der Takt
   mehr als 1 % der Punkte kostet.

**Ergebnis (30.11.2026, zwei Workspaces): Regel 1 erfüllt, es gilt Variante 1 mit Takt fünf Minuten.** Linear nimmt
beide Filter an. Beide brauchen je Workspace eine Seite und 36 Punkte. Der Takt kostet je Key 12 Anfragen je Stunde
(0,48 %) und 432 Punkte (0,014 %). Variante 2 fand genau die laufenden Verknüpfungen aus Variante 1 und wäre nicht
billiger. Ob Linear beide Bedingungen am selben Anhang prüft, ließ sich nur in einem der beiden Workspaces testen,
dort ja. An der Grenze von acht geladenen Anhängen lag kein Ticket.

Änderungen und Klicks kommen zum Takt dazu. Gemessen wird im Alltag zusätzlich, wie oft sie neu laden.

**Schlechtester Fall je Stunde und Key (Nacharbeit zu Paket 1).** Zehn Sekunden Abstand allein ließen bei Dauerfeuer
360 Abrufe zu. Deshalb zählt `TicketLoadBrake` jeden Abruf des Verzeichnisses. Haben in der letzten Stunde 24
begonnen, gilt bis zum Freiwerden ein größerer Abstand: fünf Minuten für Takt und Änderungen, eine Minute für Klicks.
So beginnen in jeder Stunde höchstens 24 + 11 = 35 Abrufe, mit ständigen Klicks höchstens 24 + 59 = 83. Der Zähler
übersteht Verdecken, Aus- und Einschalten und einen kurz fehlenden Workspace, aber keinen Neustart der App. Er läuft
auf einer eigenen Uhr, die auch im Ruhezustand weiterzählt. Eine vor- oder zurückgestellte Uhrzeit ändert nichts daran.

| Verzeichnis, Anfragen je Stunde und Key | 1 Seite (heute) | 5 Seiten (Höchstzahl) |
|---|---|---|
| nur der Takt | 12 (0,5 %) | 60 (2,4 %) |
| Dauerfeuer an Meldungen, **vorher** | 360 (14,4 %) | 1.800 (72 %) |
| Dauerfeuer an Meldungen, **jetzt** (samt Takt) | 35 (1,4 %) | 175 (7 %) |
| dazu eine Stunde lang ständige Klicks | 83 (3,3 %) | 415 (16,6 %) |

Bei einer Seite sind das 1.260 Punkte (0,04 %), mit Klicks 2.988 (0,1 %). Bei fünf Seiten sind die Punkte nicht
gemessen. Dazu kommen rund 96 Anfragen (3,8 %) je Fenster mit offenem Board (je weitere 100 offene
Tickets rund 30 mehr), Klicks im Board und die
`tickets`-Befehle der Chats. Sie laufen nicht durch diese Bremse. Meldet Linear „Rate limited“, ruht das Verzeichnis
wie bisher 15 Minuten.

**Auch „Aktualisieren“ im Reiter wartet die Pause ab (Nacharbeit, ersetzt „fragt einmal je Druck“).** Jedes weitere
„Rate limited“ beginnt die 15 Minuten von vorn, ein Klick verlängerte sie also meist nur. Außerdem teilen sich alle
Chats das Budget. Der Reiter zeigt weiter den letzten Stand mit Uhrzeit und nennt die Pause als Grund
(`error(workspace:)`), auch wenn sie von einem Board kommt. Im Ticket-Board bleibt es beim bisherigen Verhalten: Dort
fragt der Knopf auch in der Pause, und ein Erfolg beendet sie für alle.

| Lage | Verhalten |
|---|---|
| Schalter aus | kein Reiter, keine Marke, kein Netz, kein Schlüsselbund, Spalte wie heute; `present` lehnt ab, die Datei wird nicht gelesen |
| Projekt ohne Team oder kein Key | Grund und Knopf zu den Einstellungen; Tickets zur Ansicht als Nummern, wegnehmen geht |
| Erster Abruf läuft oder scheitert | „Lädt…“ oder der Grund mit „Erneut versuchen“, nie „kein Ticket“; Tickets zur Ansicht wie ohne Key |
| Netz fällt später aus | letzter Stand mit Uhrzeit; keine Hinweise bei altem Stand; hinzufügen und lösen aus, wegnehmen geht |
| „Rate limited“ | gemeinsame Pause von 15 Minuten; „Aktualisieren“ im Reiter ist so lange gesperrt, Grund und Uhrzeit stehen da; im Board fragt der Knopf trotzdem |
| Eigener Abruf unvollständig | ein vollständiger Stand bleibt, solange er nach der letzten Änderung begann und höchstens 30 Minuten alt ist, sonst gilt die neuere unvollständige Antwort (Paket 2); der Reiter sagt, dass Tickets fehlen können |
| Ein anderer Workspace fehlt | eine Zeile sagt es, die Ansicht gilt nicht als vollständig |
| Gezeigtes Ticket nicht gefunden | Nummer mit „nicht gefunden“ und ×; nicht bei einem Netzfehler |

## Teil 6: Pakete

Jedes Paket hat einen eigenen Branch, wird gegengelesen und lässt sich einzeln mergen. **Skill-Texte (Teil 7),
Feature-Doku, CLI-Hilfe und Übersetzungen gehören in dasselbe Paket wie die Funktion.** Kein Skill nennt einen Befehl,
den es noch nicht gibt. Für jedes Paket gelten die Wächter für Dateigröße, Schriftgröße (ab 11 pt), Lokalisierung,
Einstellungen und Doku.

### Paket 1: Verzeichnis und Abgleich

**Fertig, wenn**

- [x] **Schritt 0 ist erledigt:** Beide Filter sind live gemessen, die Variante ist nach den Regeln oben gewählt und
      festgehalten. Erst danach entsteht Code.
- [x] `TicketLinkIndex`, `LinearRateGate`, `TicketTitleCheck` und `tickets.linksChanged` stehen. Getestet sind Takt,
      Bündeln, mehrere Seiten, unvollständiger Stand, überholte Antworten, Schalter aus und mehrere Workspaces.
- [x] Ein Board-Abruf füllt das Verzeichnis. Sind alle Teams frisch, lädt das Verzeichnis
      nur alle 30 Minuten selbst. Alte und unvollständige
      Antworten überschreiben nichts. Zwei Fenster lösen nur einen Abruf des Verzeichnisses aus.
- [x] Eine Pause nach „Rate limited“ gilt fürs Verzeichnis und alle Boards desselben Keys.
- [x] Wechsel zwischen Chats lösen null Anfragen aus (Test mit zählender Quelle).
- [x] `tickets board` meldet `linkIssues` ohne zusätzliche Anfrage. „Abgegeben“, mindestens acht Anhänge und alte
      Stände sind getestet. Der Jarvis-Skill erklärt den Abschnitt.

### Paket 2: Reiter und Marken (nur lesen)

Neuer Rahmen `ChatSidePanel` in eigener Datei. Er merkt sich auch die eingeklappten Ordner.

**Fertig, wenn**

- [x] Befund 10 wird nicht an einer Test-Instanz geprüft (Entscheidung des Supervisors, 30.11.2026): Die alte
      Speicherung ist ersetzt, das Ergebnis änderte am Code nichts. Den neuen Zustand prüft ein Handtest nach dem
      Neustart.
- [ ] Der Zustand der Spalte übersteht den Neustart ohne Sprung, andere Fenster ändern sich nicht (Handtest).
- [x] Der Schlüssel steht in `PreferenceBedienweg`.
- [x] E2 ist wie entschieden gebaut (A). Bei B hat jede Ausnahme einen Test.
- [ ] Die Marke steht in der Einzelansicht und in jeder Kachel. Ein Klick in der Kachel zeigt den richtigen Chat. Bilder
      von Einzelansicht, breiter und schmaler Kachel (unter 340 pt), hell und dunkel. *(Gebaut, Bilder angesehen; die
      Köpfe darin sind nachgebaut. Der Klick fehlt noch als Handtest.)*
- [x] Weichen gewähltes Projekt und Chat-Projekt ab, zeigt der Reiter Team und Tickets des Chats. Getestet auch mit
      Arbeitsordnern neben dem Projekt, schnellem Wechsel und später Antwort.
- [x] „In Linear öffnen“ springt bei keiner Einstellung ins Board (Test mit `.board`, `.app`, `.browser`).
- [x] Das Modell kennt beide Arten (`ChatTicketRelation`), ein Bild zeigt sie. Bis Paket 5 liefert die App nur Arbeit.
- [x] „Noch kein Stand“ ist von „kein Ticket“ zu unterscheiden, auch wenn Bremse oder Pause den ersten Abruf
      aufhalten. Kann ein Klick auf „Aktualisieren“ noch nichts bewirken, ist das am Knopf zu sehen.
- [x] Der Verlauf lädt nur nach einem Klick. Chat- und Reiterwechsel kosten null Anfragen (Test).
- [x] Bei 260 pt bleiben in beiden Sprachen mindestens 40 pt zum Verschieben. Im Ticket-Reiter läuft kein Git.
- [x] Ein Statuswechsel eines Chats zeichnet weder Reiter noch Marke neu. Eine geänderte Marke zeichnet weder
      Seitenleiste noch andere Kacheln neu (`PerformanceCounters`). *(Mit einem nachgebauten Fenster getestet. Beim
      ersten Auswerten zeichnet SwiftUI die Spalte einmal neu.)*
- [ ] Vergleich an der echten App (`make dev-release`, startet der Supervisor): Chat- und Rasterwechsel sind nicht
      messbar langsamer.

### Paket 3: Verknüpfen beim Start

**Fertig, wenn**

- [ ] `TicketLinkService` ist herausgelöst, die vorhandenen `TicketsCLITests` laufen unverändert.
- [ ] Sicher falsch heißt kein Chat, auch wenn zugleich Linear ausfällt. Bei einem Ausfall startet genau ein Chat,
      spätestens nach 25 Sekunden Prüfung, ohne Schreibversuch. Eigener Exit-Code und Befehl zum Nachholen.
- [ ] Bei drei Tickets und einem Fehler beim Schreiben bleiben zwei verknüpft, das Ergebnis nennt alle drei.
- [ ] Die Zeit bis zur Verknüpfung ist gemessen (Vergleich: 21 s). Claude, Codex und Antigravity gehen, Terminal-Tabs
      lehnen ab.
- [ ] Ticket-Skill und Jarvis-Skill beschreiben `--ticket`.

### Paket 4: Einrichtung und Schutz des Verlaufs

**Fertig, wenn**

- [ ] An einer Test-Instanz richtet ein Chat alles ein, ohne dass jemand die Seite suchen muss. Den Test-Key gibt ein
      Mensch ein. `--check`, `--enable`, `--disable` und `--open-settings` lassen sich beliebig oft wiederholen.
- [ ] `--open-settings` setzt den Cursor einmal ins Key-Feld, auch wenn die Seite schon offen ist. Späteres Neuzeichnen
      nimmt anderen Feldern den Cursor nicht weg. Es gibt keinen Knopf zum Anzeigen des Keys.
- [ ] Der Verlauf nimmt einen reinen Linear-Key nicht auf, auch mit Leerraum, RTF oder HTML und wenn der Nutzer nichts
      speichert. Längere Texte und andere Inhalte bleiben.
- [ ] Nach dem Speichern sind genau dieser Key in der Zwischenablage und alte Verlaufseinträge damit weg, auch
      angeheftete. Hat der Nutzer inzwischen etwas anderes kopiert, bleibt das.
- [ ] Ein erfundener Key taucht weder in Antworten, Ausgaben, Log und Audit noch in Argumenten auf (Test).
- [ ] Der Ticket-Skill beschreibt die Einrichtung und empfiehlt `pbpaste` nicht mehr.

### Paket 5: Zur Ansicht (nur mit E9 A)

Braucht Paket 1 und 2, schreibt nichts nach Linear und hängt nicht an E1. Deshalb kommt es vor Paket 6. Zuerst wird
gemessen, ob Linear mehrere Nummern in einer Abfrage annimmt und was sie kostet. Sonst gilt eine Anfrage je Ticket.

**Fertig, wenn**

- [ ] `present` und „Nur ansehen“ ändern in Linear nichts (Test: Jeder Schreibaufruf ist ein Fehler).
- [ ] Getestet: eigener Chat, Supervisor mit `--chat`, Supervisor eines anderen Projekts, normaler Chat mit `--chat`,
      Terminal, falsches Token, Hintergrund-Agent. Probe mit Claude, Codex, Antigravity und `claude --bg`.
- [ ] Ein elftes Ticket oder ein unbekanntes ändert nichts. Wiederholen, gleichzeitige Befehle, Ablauf, Archivieren,
      Löschen, beide Arten von Neustart, kaputte Datei und Fehler beim Speichern sind getestet.
- [ ] Die Datei enthält nur Chat-ID, Nummer und Zeitpunkt und steht in `CLAUDE.md` unter „Eigene Daten“.
- [ ] Es gibt keinen eigenen Takt. Öffnen und Wechseln kosten null Anfragen. Das einmalige Laden nach dem App-Start
      bleibt bei höchstens 20 Anfragen und wartet auf die gemeinsame Pause.
- [ ] Fokus, Chat, Diktat-Ziel, Spalte und die eigene Wahl bleiben. `mine` und „Mit Agent“ bleiben gleich.
- [ ] Wird ein gezeigtes Ticket verknüpft, fällt der Eintrag „zur Ansicht“ weg und kommt nach `done` nicht zurück.
- [ ] Auge mit Zahl in Einzelansicht und Kachel, × je Zeile ohne Rückfrage, „+ Ticket“ mit „Nur ansehen“.
- [ ] Skill-Texte sind übernommen. Ein neutraler Test-Skill außerhalb des Repos nutzt den Baustein, auch mit einer
      Version ohne `present`.

### Paket 6: Arbeit hinzufügen und lösen (nur mit E1 A)

Ohne Paket 5 bringt dieses Paket das Hinzufügen-Feld und „+ Ticket“ selbst mit, dann nur mit „Chat arbeitet daran“.

**Fertig, wenn**

- [ ] „Chat arbeitet daran“, beide Arten zu lösen, „Daran arbeiten…“ und „Verknüpfen…“ beim Abweichungs-Hinweis gehen.
      Der Schreibschutz läuft durch dieselben Tests wie die Kommandozeile.
- [ ] Das Kästchen „Auf ‚in Arbeit‘ setzen“ ist nie vorausgewählt. Ohne Häkchen bleibt der Status (Test).
- [ ] Außer Verknüpfung und diesem Statuswechsel schreibt die App nichts (Test).
- [ ] Ein Doppelklick schreibt nur einmal. Nach einem Fehler zeigt die App den echten Stand. Wechselt der Nutzer den
      Chat, gilt die Aktion weiter für den Chat vom Klick.
- [ ] Tippen löst keine Anfrage aus (Test).
- [ ] `CLAUDE.md`, Feature-Doku und Einstellungstext nennen die neue Schreibregel.

**Reihenfolge:** 1 → 2 → 3 → 4 → 5 → 6. Paket 3 und 4 hängen nicht voneinander ab, ändern aber beide die
Ticket-Kommandozeile und laufen deshalb nacheinander.

## Teil 7: Skill-Texte

Vorschläge, noch nicht in den Ressourcen. In Klammern steht das Paket, mit dem der Text kommt.

### Ticket-Skill

Statt „Meist hat dich der Supervisor …“ (Paket 3):

> - Meist hängst du schon am Ticket, weil der Supervisor es beim Start mitgegeben hat. Direkt nach dem Start kann
>   `tickets mine` noch leer sein. Sollst du an einem Ticket arbeiten und es fehlt, häng dich mit `tickets link ABC-12`
>   selbst an. Doppelt schadet nicht. Wird ein Ticket nur erwähnt, verknüpfst du dich nicht. Bist du unsicher, frag.
> - Wechselt deine Arbeit: erst das neue Ticket verknüpfen, dann das alte mit `done` abgeben. `unlink` nur, wenn die
>   Verknüpfung nie richtig war.

Statt „Einrichtung …“ (Paket 4):

> - **Einrichten, nur auf Wunsch des Nutzers:** `tickets setup --check --json` nennt den nächsten Schritt. Dann
>   `--enable`, bei fehlendem Key `--open-settings`. Der Nutzer trägt ihn dort ein und sagt dir, wenn er fertig ist.
>   Dann noch einmal `--check`, bei mehreren Teams frag, welches passt, danach `--team ABC --project .` und
>   `tickets doctor`.
> - **Der Key läuft nie durch dich.** Sag dem Nutzer vorher, dass er ihn nur in WhisperM8 einträgt und nie in den Chat.
>   Lies ihn nicht aus Zwischenablage, Schlüsselbund, Dateien oder Bildschirmfotos. Solange der Nutzer ihn eingibt,
>   machst du keine Bildschirmfotos. Steht ein Key doch im Chat, wiederhole ihn nicht und rate, ihn in Linear zu
>   widerrufen.

Neuer Abschnitt „Tickets zeigen, ohne daran zu arbeiten“, auch in der Beschreibung des Skills genannt (Paket 5):

> - Besprichst oder zeigst du Tickets: `tickets present --replace ABC-12 ABC-40`, höchstens zehn, die wichtigsten
>   zuerst. Nenn sie trotzdem mit Nummer und Inhalt im Text. Das ändert nichts in Linear.
> - `link` nur für echte Arbeit. `tickets open` nur auf ausdrücklichen Wunsch.
> - Neues Thema: `--replace`. Fertig: `--clear`. Nimmt der Nutzer ein Ticket weg, leg es nicht ungefragt wieder hin.
> - Soll ein anderer Chat bauen, geht das über den Supervisor.
> - Klappt `present` nicht, etwa in einem Hintergrund-Agent, nenn die Tickets nur im Text.

Zusatz bei „noch nie verknüpft“ (Paket 5):

> Steht „zeigt N Tickets“ dabei, sieh zuerst in den Auftrag. Wer nur bespricht, braucht keine Verknüpfung und wird
> deswegen nicht gestoppt. Wer baut, braucht eine.

### Jarvis-Skill

Abschnitt 11, „Jede Runde `tickets board`“ (Paket 1):

> - Was unter **„Titel und Verknüpfung“** steht, klärst du in derselben Runde. Maßgeblich ist der Auftrag, nicht der
>   Titel. Fehlt eine Verknüpfung: `link`. Stimmt der Titel nicht oder ist das Ticket darin erledigt: `chats rename`.
>   Hängt ein Chat noch an einem erledigten Ticket: `tickets done <Ticket> --no-summary --chat <ID>`. `unlink` nur bei
>   einer falschen Verknüpfung. Kennst du den Auftrag nicht, frag. Chats, die der User selbst führt, änderst du nicht,
>   du nennst ihm die Abweichung.
> - Ein leerer Abschnitt heißt nur, dass das Board nichts gefunden hat. Chats ohne Ticket stehen weiter unten.

Abschnitte 3 und 11, statt „Du hängst ihn selbst an …“ (Paket 3):

> - **Tickets gehören zum Start:** `chats new … --ticket ABC-12`, bei mehreren je einmal. Ist eines falsch, entsteht kein
>   Chat. Fällt Linear aus, startet er ohne Verknüpfung. Meldet der Befehl, dass eine Verknüpfung fehlt, führ den
>   genannten `tickets link`-Befehl aus, sobald Linear geht, und wiederhole `chats new` **nicht**. Einen laufenden Chat
>   verknüpfst du **vor** dem neuen Auftrag.

Abschnitt 11, nach „Lücken schließt du sofort“ (Paket 5):

> - **Keine Lücke ist ein Chat, der Tickets nur bespricht oder plant** (oft „zeigt N Tickets“). Verknüpf oder stopp ihn
>   nicht deswegen. Wer baut, braucht eine Verknüpfung, auch wenn er nebenbei Tickets zeigt.
> - **Gehst du Tickets mit dem User durch oder legst ihm eine Entscheidung dazu vor, zeig sie mit `tickets present`.** Die
>   Frage nennt trotzdem Nummer, Inhalt und Empfehlung. Mit `--chat <ID>` legst du sie einem Chat deines Projekts hin,
>   auch einem Hintergrund-Agent. Du ersetzt dabei nichts, was der Chat selbst zeigt, außer der User will es.
> - Codex- und Antigravity-Chats kennen den Skill nicht. Nenn ihnen die nötigen `tickets`-Befehle im Auftrag.

### Baustein für Skills außerhalb dieses Repos (Paket 5)

> Wenn du Tickets mit dem Nutzer besprichst oder ihm zeigst und `WHISPERM8_SESSION_ID` gesetzt ist, lade den Skill
> `whisperm8:tickets` und folge „Tickets zeigen, ohne daran zu arbeiten“. Geht das nicht, nutze
> `whisperm8 tickets present --replace <Nummern>` (höchstens zehn), am Ende `--clear`. Klappt der Befehl nicht, nenn die
> Tickets mit Nummer und Titel im Text. Nutze dafür nie `tickets link` oder `tickets open`.

## Teil 8: Grenzen und Handtest

- Eine falsche Nummer, die in Titel **und** Verknüpfung steht, findet kein Abgleich. Geprüft wird nur der Titelanfang.
- Den Chat-Titel am Anhang sieht der ganze Workspace. Nach einer Umbenennung steht dort der alte, bis neu verknüpft wird.
- Was jemand direkt in Linear ändert, erscheint erst mit dem nächsten Abruf oder nach „Aktualisieren“.
- „Zur Ansicht“ gilt nur auf diesem Mac und zeigt nur, was ein Chat oder der Nutzer hingelegt hat.
- Das Token schützt vor Verwechslungen, nicht vor einem Programm mit den Rechten des Nutzers.
- **Nicht dabei:** Tickets im Reiter bearbeiten, „Neuer Chat zum Ticket“ aus dem Board (später ein eigenes Ticket),
  Verknüpfen aus Titel oder Branch, Linears Agent-Sitzungen ([`linear-agent-sessions.md`](linear-agent-sessions.md)),
  Controller und Tastatur-Insel.

**Von Hand, nach dem Bau:**

- [ ] Schnell zwischen Chats mit und ohne Ticket wechseln, auch aus verschiedenen Projekten.
- [ ] Raster mit breiten und schmalen Kacheln: Ein Klick auf jede Marke zeigt den richtigen Chat.
- [ ] Zwei Fenster, Neustart mit offener und geschlossener Spalte, Schalter aus bei offenem Reiter, Netz aus und an.
- [ ] Ein Chat legt Tickets hin, während der Nutzer in einem anderen tippt oder diktiert: Text und Diktat landen weiter
      dort.
- [ ] Der Nutzer trägt seinen echten Key ein und prüft danach den Zwischenablage-Verlauf.

## Teil 9: Entscheidungen

**Entschieden vom Nutzer am 30.11.2026, nachdem er den Klick-Entwurf angesehen hatte: bei E1, E2, E9 und E12
jeweils A.** Für E1 gilt: nur der Eintrag „Chat arbeitet am Ticket“ und das Lösen, nur nach einem Klick, „in Arbeit“
nur mit gesetztem Häkchen. Die Punkte unter „Erledigt durch Einigkeit“ gelten wie beschrieben.

**E1. Darf WhisperM8 auf deinen Klick hin in Linear eintragen, dass ein Chat an einem Ticket arbeitet, und das wieder
lösen?** Bisher liest die App in Linear nur. Einträge machen nur die Befehle, die Chats ausführen. Am 15.11.2026 hast
du entschieden, dass das Ticket-Board nichts nach Linear schreibt.

- **A (Empfehlung):** Ja, aber nur diesen Eintrag. Setzt du beim Hinzufügen ein Häkchen, wechselt das Ticket auch auf
  „in Arbeit“. Alles nur nach einem Klick.
- B: Nein. Für solche Einträge bittest du weiter einen Chat.

*Im Alltag:* Mit A gibst du einem selbst gestarteten Chat mit zwei, drei Klicks ein Ticket und nimmst es ihm genauso
wieder. Mit B sagst du es jedes Mal dem Chat.

**E2. Soll die rechte Spalte von selbst aufgehen, wenn du zu einem Chat mit Ticket wechselst?** Du wolltest den Reiter
„Tickets“ standardmäßig offen. Geht die Spalte beim Wechsel auf, wird das Terminal schmaler, und sein Text bricht neu
um. Nach einem Neustart ist die Spalte heute vermutlich immer zu. Das wird in jedem Fall behoben.

- **A (Empfehlung):** Nein. Die Spalte bleibt, wie du sie lässt, auch nach einem Neustart. Ist sie offen, zeigt sie bei
  Chats mit Ticket von selbst „Tickets“. Ist sie zu, steht die Ticket-Nummer oben am Chat, auch im Raster. Ein Klick
  darauf öffnet die Spalte.
- B: Ja, in der Einzelansicht, wenn genug Platz ist. Schließt du sie, bleibt sie für diesen Chat zu und geht beim
  nächsten anderen Chat mit Ticket wieder auf.

*Im Alltag:* Mit A öffnest du sie einmal, danach ist sie einfach da, und beim Wechseln springt nichts. Mit B geht sie
von selbst auf, dafür springt jedes Mal der Text.

**E9. Soll ein Chat dir Tickets rechts auch nur zeigen können, ohne daran zu arbeiten?** Zum Beispiel, wenn du mit
deinem Produkt-Chat Tickets durchgehst. Die heutige Verknüpfung passt dafür nicht: Sie trägt den Chat in Linear für
alle sichtbar als Bearbeiter ein.

- **A (Empfehlung):** Ja, getrennt als „Zur Ansicht“, nur auf deinem Mac. In Linear ändert sich nichts. Höchstens zehn
  je Chat. Sie verschwinden nach sieben Tagen, wenn der Chat sie nicht noch einmal zeigt. Mit einem Klick nimmst du sie
  früher weg. Die App merkt sich nur Chat, Ticket-Nummer und Zeitpunkt.
- B: Nein. Chats nennen besprochene Tickets nur im Text.

*Im Alltag:* Mit A liegen die Tickets, über die ihr sprecht, lesbar neben dem Chat, und keines rutscht aus Versehen
auf „in Arbeit“. Mit B suchst du sie dir selbst heraus.

**E12. Was darf jetzt gebaut werden?** Geplant sind sechs Teile. 1: verlässliche Daten im Hintergrund, zuerst mit einer
Messung bei Linear. 2: Reiter und Ticket-Nummer am Chat. 3: Ticket gleich beim Start. 4: Einrichtung per Chat und
Schutz des Linear-Schlüssels. 5: Tickets nur zeigen. 6: in der App hinzufügen und lösen. Ergibt die Messung, dass der
Weg bei Linear zu teuer ist, fängt der Bau nicht an, und wir beraten neu.

- **A (Empfehlung):** Alle Teile nacheinander, jeder wird vorher geprüft. Teil 5 nur mit Ja bei „Tickets nur zeigen“
  (E9), Teil 6 nur mit Ja bei „in Linear eintragen“ (E1).
- B: Erst nur Teil 1 und 2. Du siehst dir den Reiter an und entscheidest dann über den Rest.
- C: Noch nichts bauen.

*Im Alltag:* Mit A musst du zwischen den Teilen nichts mehr freigeben. Mit B siehst du den Reiter zuerst, musst danach
aber noch einmal entscheiden, und „Ticket beim Start“ kommt später. Mit C bleibt alles wie heute.

### Erledigt durch Einigkeit

Plan, Zweitmeinung und Supervisor sind sich einig. Der Nutzer kann jeden Punkt noch ändern.

| Frage | Ergebnis |
|---|---|
| E3: in der App auf „in Arbeit“ setzen? | Kästchen, **nicht** vorausgewählt, nur bei „Chat arbeitet daran“ |
| E4: Was tut „Lösen…“? | fragt nach „Fertig“ (Spur bleibt) oder „Falsch verknüpft“ (wird gelöscht); der Status bleibt |
| E5: Spalte bei ausgeschalteter Ticket-Ansicht? | wie heute, kein Ticket-Reiter |
| E6: Wo gibt man den Key ein? | in den vorhandenen Einstellungen, die der Chat öffnet; kein eigenes Fenster |
| E7: Linear-Keys im Zwischenablage-Verlauf? | werden nicht aufgenommen, gleich in Paket 4 |
| E8: Hinweis durch das Plugin? | gestrichen: kein passendes Ereignis im heutigen Plugin, nur für Claude, doppelt zum Reiter |
| E10: Wie lange bleiben Tickets „zur Ansicht“? | sieben Tage nach dem letzten Zeigen; weg beim Archivieren oder Löschen des Chats und mit × |
| E11: Wie viele Tickets „zur Ansicht“? | 10 je Chat |

E10 und E11 gelten nur mit E9 A, E3 und E4 nur mit E1 A.

## Teil 10: Zweitmeinung

Es gab zwei Runden: eine unabhängige Recherche, erst gelesen, als der Plan stand, und danach eine Kritik am Plan. Was
andere Werkzeuge können, ist nicht nachgeprüft (die Quellen waren Such-Zusammenfassungen). Darauf stützt sich keine
Entscheidung.

**Recherche.** Beide schlugen unabhängig vor: `--ticket` beim Start, nie automatisch verknüpfen, einen gemeinsamen
Zwischenspeicher, eine Meldung nach Änderungen und eine Marke im Kopf, aber kein automatisches Aufklappen. Übernommen:
Start auch bei einem Ausfall, Hinweis auf Chats an erledigten Tickets, „+ Ticket“, „Changes“, „Link kopieren“,
Kästchen-Stand und der genaue Name des Anhangs. Verworfen: eine Leiste nur mit Nummern (ohne Titel unklar), „Lösen“
immer als `unlink` (Befund 3), jede Titel-Nummer ohne laufende Verknüpfung melden (Fehlalarm nach der Abgabe), mehrere
Chats am selben Ticket melden (bei Bauer und Prüfer normal), dieselbe Liste auch in `doctor`, der Git-Branch als
Zeichen (Chats teilen sich Branches), die Wahl des Reiters bei neuen Tickets aufheben, den Schalter bei geschlossener
App direkt schreiben (zweiter Schreiber) und gar keine lokale Datei (der Wunsch „zur Ansicht“ kam erst danach).

**Kritik: die fünf belegten Punkte, nachgeprüft**

| Punkt | Urteil | Beleg und Folge |
|---|---|---|
| Im Raster fehlt die Marke | **stimmt** | `AgentChatsView+TabStrip.swift:473` zeigt dort `gridWorkspaceStatusRow` (`+Grid.swift:369`). Die Marke kommt auch in `gridPaneHeader` (`:895`). |
| Die Token-Prüfung schließt Hintergrund-Agents aus | **stimmt** | `AgentControlServer+CallerIdentity.swift` verwirft die Identität ohne das Terminal in der Prozesskette. Die Grenze steht jetzt im Plan, gelockert wird sie nicht. Der Supervisor kann Tickets mit `--chat` hinlegen. |
| „In Linear öffnen“ spränge ins Board | **stimmt teilweise** | Der alte Satz war missverständlich. Nur `.chatClick` folgt der Werkseinstellung `.board` (`LinearLink.swift:82`). Der vorhandene Weg `openInLinear` (`LinearLinkOpener.swift:72`) öffnet nie das Board. Er ist jetzt festgeschrieben und wird getestet. |
| Der Reiter muss am Projekt des Chats hängen | **stimmt** | `AgentChatsView.swift:464-470` beschreibt die Abweichung. Dazu kommt die Zuordnung von Arbeitsordnern zum Haupt-Projekt. |
| Der Klick-Entwurf ist veraltet | **stimmt nicht mehr** | Es galt für `8eccf0ef`. Seit `a80a315a` zeigt er beide Arten, seit `54f3d630` beide Wege zu E2. Jetzt auch das Raster. |

**Kritik: Vorschläge**

| Vorschlag | Entscheidung |
|---|---|
| Key über die vorhandene Seite | **Übernommen.** Weniger zu bauen, und niemand muss suchen. Der Cursor im Key-Feld ist neu zu bauen, der Knopf zum Anzeigen entfällt. |
| Schutz des Verlaufs sofort | **Übernommen, an anderer Stelle:** nach dem Lesen, vor `store.add`. In `decide` fehlt der Text. |
| Plugin-Hinweis streichen | **Übernommen.** |
| Skills und Doku je Paket | **Übernommen,** das Sammelpaket entfällt. |
| „Zur Ansicht“ vor dem Schreiben aus der App | **Übernommen,** unabhängig von E1. |
| Kein eigener Takt für gezeigte Tickets | **Übernommen und verschärft:** Auch das Öffnen des Reiters lädt nichts. Ausnahme: einmal gesammelt nach dem App-Start, damit dort keine Nummern ohne Titel stehen. |
| Verzeichnis und Board teilen sich Abfragen | **Übernommen,** mit Regeln für alte und unvollständige Antworten. |
| Keine Abfrage beim Chat-Wechsel | **Übernommen.** Zwei Stellen im alten Plan verstießen dagegen: die Nachfrage vor dem Hinweis und das Laden von Text und Verlauf. |
| Vorab live messen | **Übernommen** als Schritt 0. Geschlossene Tickets zählen im Rückfall nicht mit, offene mit altem Anhang schon. |
| Höchstens 10 Tickets | **Übernommen.** |
| `--chat` bei „zur Ansicht“ | **Teilweise:** nur für den Supervisor, nur im eigenen Projekt. Nicht für alle, sonst legt jeder Chat anderen etwas in die Spalte. `chats new --show` ist unnötig, ein zweiter Befehl genügt. |
| Auge mit Zahl statt Text | **Übernommen,** in Einzelansicht und Kachel. |
| Mindestfläche zum Verschieben | **Übernommen:** 40 pt, „Aktualisieren“ steht dafür unten. |
| Codex und Antigravity | **Geklärt:** Befehle gehen, Wissen kommt aus Auftrag und Hilfe. Eigene Skills gehören nicht dazu. |
| „Neuer Chat zum Ticket“ aus dem Board | **Abgegrenzt,** später ein eigenes Ticket. |
