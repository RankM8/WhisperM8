---
status: Vorschlag, Entscheidungen offen; Bau nicht freigegeben
stand: 2026-11-30
feature: Tickets am Chat — Reiter in der rechten Spalte, verlässliches Verknüpfen, Einrichtung per Befehl
branch: feat/WM8-145-tickets-am-chat
---

# Tickets am Chat: Plan

Ticket `WM8-145`. Klick-Entwurf: [`../design/tickets-am-chat.html`](../design/tickets-am-chat.html).
Ist-Zustand des Ticket-Systems: [`../features/tickets.md`](../features/tickets.md).
Alle Zeilenangaben beziehen sich auf `92de20d4`. Beispiele verwenden erfundene Tickets (`ABC-12`).

## Kurz

1. **Das Verknüpfen funktioniert meist, man sieht es nur nicht.** Die App zeigt die Verknüpfung am Ticket-Board,
   aber nicht am Chat. Der Reiter „Tickets“ und eine kleine Marke im Chat-Kopf schließen diese Lücke.
2. **Die Verknüpfung kommt zu spät.** Sie ist ein zweiter Befehl nach dem Start. In einer Messung hing sie erst
   21 Sekunden nach dem Start am Ticket. Empfehlung: `chats new --ticket ABC-12`, mehrfach möglich. Die Tickets
   werden geprüft, bevor der Chat entsteht.
3. **Ein gemeinsames Verzeichnis statt einer Abfrage je Chat:** Eine Anfrage je Workspace liefert alle laufenden
   Verknüpfungen. Daraus entstehen Reiter, Marke und Abgleich mit dem Titel. Wer zwischen Chats wechselt, löst
   dafür keine Anfrage aus.
4. **Hinzufügen und Lösen in der App schreibt nach Linear.** Das widerspricht der heutigen Regel „Die App liest
   nur“ und braucht eine ausdrückliche Entscheidung (E1). Empfehlung: eine eng begrenzte Ausnahme, nur für
   Verknüpfung und Wechsel auf „in Arbeit“.
5. **Der Key geht nur in ein Eingabefeld der App.** Der Chat öffnet es per Befehl und erfährt nur das Ergebnis.
   Der heutige Weg `pbpaste | …` lässt den Key im Zwischenablage-Verlauf zurück (Befund 6).

## Teil 1: Ist-Stand

### Rechte Spalte

| Was | Wo |
|---|---|
| Die Spalte kennt nur das gewählte **Projekt**, keinen Chat | `Views/ProjectDetailPanel.swift:16-18`, eingebaut in `Views/AgentChatsView.swift:546-550` |
| Sie ist ab Werk zu; ob sie offen ist, merkt sich jedes Fenster | `AgentChatsView.swift:247` (`@SceneStorage`), Knopf `AgentChatsView+TabStrip.swift:446` |
| Breite 292 pt, mindestens 260 pt, höchstens das halbe Fenster; für den Inhalt bleiben 480 pt | `Views/InspectorWidthResolver.swift:10-21` |
| Dateiliste und Git-Wächter leben nur, solange das Panel sichtbar ist | `ProjectDetailPanel.swift`, Kopfkommentar, `onAppear`/`onDisappear` |
| Welche Ordner eingeklappt sind, steht in `@State` und geht verloren, wenn die Ansicht verschwindet | `ProjectDetailPanel.swift`, `collapsedIDs` |
| Auch im Ticket-Modus (Board) bleibt die Spalte stehen; der gewählte Chat liegt dann unsichtbar dahinter | `AgentChatsView.swift:546`, `AgentChatsView+Tickets.swift` |
| Der gewählte Chat steht im Fenster bereit (`selectedSession`), im Raster ist es die Kachel mit dem Fokus | `AgentChatsView.swift:459` |
| Knöpfe im Chat-Kopf | `AgentChatsView.swift:2365` (`selectedSessionHeaderControls`) |

Der Kopf der Spalte ist zugleich Griff zum Verschieben des Fensters (`windowDragArea`). Das muss mit Reitern so
bleiben.

### Verknüpfung

| Was | Wo |
|---|---|
| Ein Anhang je Chat und Ticket; Quelle der Wahrheit ist Linear, die App führt keine eigene Zuordnung | `Services/Tickets/TicketChatLinkFormat.swift`, `docs/features/tickets.md:286` |
| Mehrere Tickets je Chat gehen schon: `link` mehrfach, `mine` zeigt alle | `CLI/TicketsCLIRunner.swift:176`, `:165` |
| `link` verknüpft und setzt ein noch nicht begonnenes Ticket auf „in Arbeit“ (außer mit `--no-status`) | `TicketsCLIRunner.swift:176-197` |
| `done` beendet die Verknüpfung (sie bleibt als Spur am Ticket), `unlink` löscht sie | `TicketsCLIRunner.swift:199`, `:322` |
| Schreibschutz zwischen Workspaces, auch für den Chat selbst | `TicketsCLIRunner.swift:80` (`guardChat`) |
| `link --chat` wartet bis zu 10 s, bis die App einen neuen Chat gespeichert hat | `TicketsCLIRunner.swift:496` |
| `chats new` kennt keine Tickets | `CLI/ChatsLiveCommands.swift:499-513`, `:613`; Gegenstück `AgentControlRequestHandler+SessionNew.swift:96` |
| Abfrage „Tickets eines Chats“ gibt es in der Quelle schon; in der App nutzt sie niemand | `Services/Tickets/LinearTicketSource.swift:178` |
| Das Board liest neue Verknüpfungen erst beim nächsten Abruf, spätestens nach 120 s | `TicketBoardStore.swift:41`, `docs/features/tickets.md`, „Abruf“ |
| Supervisor ist, wessen Titel mit „Jarvis“ beginnt | `TicketBoardModel.swift:133` |

### Einrichtung

| Was | Wo |
|---|---|
| Key, Team, Ordner, Regeln und `doctor` gehen per Befehl | `TicketsCLIRunner.swift:562` |
| Einschalten geht nur in Einstellungen › Tickets (`ticketBoardEnabled`) | `Views/Settings/Pages/TicketsSettingsPage.swift:10` |
| Die Seite prüft den Key bei Linear und legt ihn ab; Eingabe in ein Sicherheitsfeld | `TicketsSettingsModel.swift:220`, `TicketsSettingsPage.swift:118` |
| Key-Eingabe per Befehl nur über stdin; der Skill empfiehlt `pbpaste \| …` | `TicketsCLICommand.swift` (`readStdin`), `whisperm8-tickets-skill.md:161` |
| Über den Socket erreicht die Kommandozeile bei Tickets nur `tickets.open` | `AgentControlRequestHandler+Tickets.swift:10`, `+Routing.swift` |

## Teil 2: Befunde

1. **Lücke zwischen Start und Verknüpfung (gemessen am 30.11.2026).** Der Chat startete um 17:48:38 UTC. Um
   17:48:57 meldete `tickets mine` noch „kein Ticket“. Um 17:48:59 hat Linear das Ticket zuletzt geändert, danach
   stand der Anhang da. Kein Befehl ist gescheitert, der zweite kam nur spät. Der Skill verlangt, gleich zu Beginn
   mit `tickets mine` zu prüfen (`whisperm8-tickets-skill.md:35`). Genau in dieser Lücke kommt eine falsche
   Antwort. Ein einzelner Messwert, aber der Ablauf gilt für jeden Start.
2. **Titel und Verknüpfung vergleicht niemand.** `tickets board` zeigt laufende Chats ohne offenes Ticket. Einen
   Chat, dessen Titel `ABC-12` nennt, der aber an `ABC-40` hängt, zeigt es als ordentlich verknüpft. Laut Ticket
   ist genau dieser Fall am 30.11.2026 einmal vorgekommen.
3. **Einfaches „Entfernen“ wäre falsch.** Löscht die App die Verknüpfung nach getaner Arbeit, fehlt die Spur
   „abgegeben von …“. Ein Ticket, das auf den Merge wartet, sähe dann aus wie eines ohne Chat
   (`TicketBoardModel.swift`, `isHandedOver`). Die Oberfläche muss zwischen „fertig“ und „falsch verknüpft“
   unterscheiden.
4. **Der Skill allein reicht nicht.** Er wird geladen, wenn das Modell ihn für passend hält. In der Skill-Liste
   dieser Sitzung stand `whisperm8:tickets` ohne Beschreibung, nur mit Namen. Ein Chat, den der Nutzer selbst
   startet, hat dann keinen Anlass, ihn zu laden. Codex- und Antigravity-Chats laden das Claude-Plugin gar nicht.
5. **Die Pause nach „Rate limited“ gilt nur je Fenster.** `pausedUntil` gehört zum `TicketBoardStore`
   (`:53`), und jedes Fenster hat eigene Stores (`TicketBoardScreen.swift:104`). Das Budget gehört aber dem Key.
   Ein weiterer Abrufer muss diese Pause mit den anderen teilen.
6. **Ein kopierter Key landet im Zwischenablage-Verlauf.** `ClipboardHistoryCore.decide` (`:36`) prüft
   Markierungen, App und Schalter, nicht den Text. Die Regel `linear-key` (`ClipboardSecretMasker.swift:46`)
   maskiert nur, was die Kommandozeile ausgibt (`ClipboardCLICommand.swift:136`, `:390`). Im Verlauf selbst steht
   der Key im Klartext, wenn die Quelle ihn nicht als vertraulich markiert. Ob Linear beim Kopieren eine solche
   Markierung setzt, ist nicht geprüft. Der Befund gilt schon heute, auch für die Einstellungsseite.
7. **Zwei Wege, dieselbe Regel.** Die Logik von `link` steckt als privater Fall im Kommandozeilen-Code. Baut die
   App sie nach, laufen Schreibschutz und Statuswechsel auseinander. Sie muss vorher in einen gemeinsamen Dienst.

## Teil 3: Geprüfte Vermutungen

| Vermutung | Ergebnis |
|---|---|
| Verknüpfen als Teil des Starts ist am robustesten | **Ja, mit einer Ergänzung.** Erst alle Tickets prüfen (gibt es sie, richtiger Workspace), dann den Chat anlegen, dann verknüpfen. Eine kurze Lücke bleibt, weil es die Chat-ID erst nach dem Anlegen gibt. Scheitert der letzte Schritt, läuft der Chat weiter, und der Befehl nennt genau das, was nachzuholen ist. |
| Die App soll Abweichungen selbst anzeigen | **Ja.** Im Reiter für den Nutzer, in `tickets board` für den Supervisor. Beide nutzen dieselbe pure Regel. Nicht in der Seitenleiste: Das brächte einen weiteren Auslöser für das Neuzeichnen. |
| Das Plugin gibt beim Start einen Hinweis | **Nur gezielt.** Ein Hinweis bei jedem Start kostet in jedem Chat Kontext, auch ohne Tickets. Besser ein Hinweis, wenn der Nutzer ein bekanntes Ticket nennt und der Chat an keinem hängt. Die Plugin-Datei nutzt heute kein Ereignis, das die Eingabe des Nutzers liefert (`register.tsx`: `session.start`, `skill.prompt`, `tool.call` und andere). Ob es eines gibt, muss Paket 5 zuerst klären. Es gilt ohnehin nur für Claude. |
| Ein Knopf „Ticket hinzufügen“ im Reiter | **Ja.** Das ist der einzige Weg, der für Claude, Codex und Antigravity gleich geht. |
| Regeln gehören in Skills und App, nicht in eine globale CLAUDE.md | **Ja.** Was verlässlich sein muss, erledigt die App oder die Kommandozeile. Der Skill erklärt, wie man es nutzt. |
| Der Key geht in ein Eingabefeld der App, der Chat löst nur aus | **Ja.** Zusätzlich räumt die App nach dem Speichern den kopierten Key auf (Befund 6). |

**Verworfen:**

- **Ein Ticket aus dem Titel automatisch verknüpfen.** Ein Titel ist keine Zusage. Ein Prüfer nennt ein Ticket
  auch, ohne daran zu bauen, und „in Arbeit“ wäre dann falsch. Die App schlägt die Verknüpfung nur vor.
- **Eine eigene Zuordnung in der App.** Dann gäbe es zwei Wahrheiten. Das Verzeichnis unten ist nur ein
  Zwischenspeicher, der jederzeit neu geladen werden kann.
- **Die App ruft zum Schreiben ihre eigene Kommandozeile auf.** Das hielte die Regel dem Wortlaut nach ein,
  bringt aber einen Kindprozess und deutsche Fehlertexte, die die Oberfläche auseinandernehmen müsste.
- **Verknüpfen in der App, bevor der Chat startet** (im Handler von `session.new`). Der Start hinge dann am Netz,
  und der Handler hat nur 10 Sekunden.

## Teil 4: Zielbild

### Reiter

- Oben in der Spalte stehen zwei Reiter: **Files** und **Tickets**, mit der Zahl der offenen Verknüpfungen.
- **Automatische Wahl:** Hängt der gewählte Chat an mindestens einem Ticket, zeigt die Spalte „Tickets“, sonst
  „Files“. Wählt der Nutzer selbst einen Reiter, gilt das für diesen Chat bis zum Neustart der App. Trifft die
  Antwort von Linear erst später ein, wechselt der Reiter nur, solange der Nutzer in diesem Chat noch nichts
  gewählt hat.
- **Die Spalte öffnet sich nicht selbst** (E2). Beim Auf- und Zuklappen ändert sich die Breite jedes sichtbaren
  Terminals. Wer zwischen Chats mit und ohne Ticket wechselt, sähe bei jedem Wechsel einen Sprung, und jede CLI
  zeichnete neu. Stattdessen steht im Chat-Kopf eine Marke (`ABC-12`, bei mehreren `ABC-12 +2`). Ein Klick
  öffnet die Spalte mit den Tickets. Sie ist ohne Überfahren sichtbar.
- **Ein Ticket:** Nummer, Titel, Status und Text direkt. **Mehrere:** oben eine kurze Liste, darunter das gewählte
  Ticket, dazu „‹ 1 von 3 ›“. Den Text setzt `TicketTextDocument` wie in der Triage: ein `NSTextView`, nur
  sichere Links, keine Bilder.
- **Knöpfe:** „In Linear öffnen“ (folgt der Einstellung `linearLinkTarget`), „Ticket hinzufügen“, „Lösen…“ und
  „Aktualisieren“. Status, Text und Kommentare lassen sich hier nicht ändern.
- **Frühere Tickets:** „Frühere Tickets anzeigen“ lädt beendete Verknüpfungen erst nach dem Klick.
- **Im Ticket-Modus** (Board) zeigt die Spalte nur „Files“. Ihr Ticket-Reiter zeigte sonst die Tickets eines
  Chats, der hinter dem Board liegt.
- **Raster:** Es gilt die Kachel mit dem Fokus. **Terminal-Tabs** haben keinen Ticket-Reiter.
- **Supervisor-Chats** (Titel beginnt mit „Jarvis“) brauchen kein Ticket. Der Reiter sagt das, statt eine Lücke
  zu melden.

### Abweichung zwischen Titel und Verknüpfung

Eine pure Funktion (`TicketTitleCheck`) nutzen Reiter und `tickets board` gemeinsam. Verglichen wird nur eine
Nummer **am Anfang** des Titels, und nur wenn ihr Team in `tickets.json` steht. „UTF-8“ oder „GPT-6“ sind damit
keine Tickets. Die Kommandozeile prüft je Aufruf nur das Team des Boards.

| Titel | Verknüpfungen | Ergebnis |
|---|---|---|
| `ABC-12 …` | `ABC-12` läuft, weitere sind egal | passt |
| `ABC-12 …` | `ABC-12` beendet, Ticket noch offen | passt: abgegeben, wartet etwa auf den Merge |
| `ABC-12 …` | keine | „ABC-12 steht im Titel, ist aber nicht verknüpft“, Knopf „Verknüpfen“ |
| `ABC-12 …` | nur `ABC-40` | „Titel nennt ABC-12, verknüpft ist ABC-40“; Knöpfe „ABC-12 verknüpfen“ und „So lassen“ |
| `ABC-12 …` | beliebig, `ABC-12` ist erledigt oder verworfen | „ABC-12 im Titel ist erledigt“, kein Knopf; der Supervisor passt den Titel an |
| ohne Nummer | beliebig | kein Hinweis: Selbst gestartete Chats müssen keine Nummer tragen |
| beliebig | Stand fehlt oder ist veraltet (siehe unten) | kein Hinweis: Ohne frischen Stand wird nichts behauptet |

Das Verzeichnis kennt nur laufende Verknüpfungen. Bevor die App eine fehlende Verknüpfung meldet, fragt sie
einmal nach den Tickets dieses Chats. So wird ein abgegebener Chat nicht zur Abweichung. Sie fragt je Chat und
Titel höchstens alle zehn Minuten. „So lassen“ gilt für diesen Titel, bis die App neu startet.

### Verzeichnis der Verknüpfungen

`TicketLinkIndex` (neu) hält je Workspace, welcher Chat an welchen offenen Tickets hängt, mit Nummer, Titel,
Status, Adresse und Änderungszeit, aber ohne Beschreibung. Es gibt **eines je App**, nicht je Fenster. Es liegt
nur im Speicher.

- **Abfrage:** Tickets mit mindestens einem Anhang, dessen Adresse mit `whisperm8://chat/` und dessen Untertitel
  mit „arbeitet“ beginnt; Seiten zu 100, höchstens fünf. Die Marke `source: whisperm8` wird wie bisher geprüft.
  Beim Lesen zählt jeder Anhang einzeln.
- **Vor dem Bau zu prüfen:** ob Linear den Filter auf Untertitel in der Schnittstelle annimmt und was die Abfrage
  kostet. Lehnt Linear ihn ab, filtert die Abfrage nur nach Adresse und offenem Status, die App sortiert die
  beendeten Verknüpfungen aus. Das kostet vermutlich mehr und wird vor der Wahl gemessen.
- **Wann:** beim ersten Bedarf, danach alle fünf Minuten, solange ein Agent-Chats-Fenster sichtbar und der
  Schalter an ist. Außerdem mit „Aktualisieren“ und nach einer Änderung.
- **Nach einer Änderung:** Ändern `link`, `unlink` oder `done` in der Kommandozeile etwas, melden sie der App
  danach über den Socket `tickets.linksChanged` mit dem Workspace. Die App wartet zwei Sekunden, fasst Meldungen
  zusammen und lädt das Verzeichnis neu, höchstens alle zehn Sekunden. Es zählt weiter Linear, nicht der Inhalt
  der Meldung. Läuft die App nicht, ist das kein Fehler.
- **Gemeinsame Pause:** `LinearRateGate` (neu) hält die Pause von 15 Minuten je Workspace. Verzeichnis, Ticket-Text
  und Board nutzen sie gemeinsam (Befund 5).
- **Beobachtung:** Nur Reiter und Marke lesen das Verzeichnis, jeweils für ihren Chat. Seitenleiste, Tab-Leiste und
  Fenster-Wurzel beobachten es nie. Die Spalte ist `.equatable()` und bekommt nur Werte.

### Verknüpfen und lösen

- **`chats new … --ticket ABC-12 --ticket ABC-40`** (höchstens zehn, doppelte zählen einmal), mit `--no-status`
  wie bei `link`:
  1. Argumente prüfen. Terminal-Tabs lehnen `--ticket` ab. Das Projekt muss ein Pfad oder ein eindeutiger Name
     sein. Die Kommandozeile bestimmt den Ordner **vor** dem Start, weil `guardChat` ihn braucht, und schickt genau
     diesen Pfad an `session.new`.
  2. Alle Tickets lesen und den Workspace prüfen. Scheitert eines, entsteht **kein** Chat (Exit 3, 4 oder 5). Ein
     erledigtes Ticket gibt nur einen Hinweis, wie bei `link`.
  3. `session.new` anlegen. ID, Titel und Projekt kommen aus der Antwort, deshalb muss die Kommandozeile nicht
     warten, bis die App gespeichert hat.
  4. Verknüpfen und bei Bedarf den Status setzen, je Ticket einzeln. Was gelungen ist, bleibt.
  5. Ergebnis je Ticket ausgeben, mit `--json` als `tickets: [{key, linked, error}]`. Fehlt eine Verknüpfung,
     endet der Befehl mit einem **eigenen Exit-Code**. Die Meldung sagt, dass der Chat läuft, nennt den fertigen
     `tickets link`-Befehl und warnt davor, `chats new` zu wiederholen.
  6. Bleibt die Antwort auf `session.new` aus (Exit 5), wird nichts verknüpft. Dann gilt die vorhandene Regel: erst
     nachsehen, nicht wiederholen.
- **`tickets link ABC-12 ABC-40 [--chat …]`** nimmt mehrere Tickets, nach derselben Regel: erst alle prüfen, dann
  einzeln schreiben, Ergebnis je Ticket.
- **Hinzufügen in der App:** Das Feld nimmt eine Nummer, eine Linear-Adresse oder Suchwörter.
  - Suchwörter durchsuchen die offenen Tickets des Teams **im Speicher**, aus dem Stand des Boards, wenn er
    höchstens zwei Minuten alt ist. Sonst lädt die App ihn einmal beim Öffnen. Tippen löst nie eine Anfrage aus.
  - Eine Nummer oder Adresse kostet nach Enter eine Anfrage.
  - Nennt der Titel ein Ticket, steht es als Vorschlag oben.
  - „Auf ‚in Arbeit‘ setzen“ erscheint nur bei einem noch nicht begonnenen Ticket und ist vorausgewählt (E3).
  - Tickets aus einem anderen Workspace lehnt die App ab. `--other-workspace` gibt es nur in der Kommandozeile.
- **Lösen in der App** fragt immer, was gemeint ist, und ändert nie den Status (E4):
  - **Fertig mit diesem Ticket:** beendet die Verknüpfung, die Spur bleibt am Ticket. Ein Abschluss-Kommentar
    entsteht nicht. Wer gebaut hat, gibt weiter mit `tickets done --built …` ab.
  - **Falsch verknüpft:** löscht die Verknüpfung.
- **Gemeinsamer Dienst:** `TicketLinkService` (neu) enthält Schreibschutz, `link`, Beenden und `unlink` samt
  Statuswechsel. Kommandozeile und App nutzen ihn gemeinsam, das Protokoll `TicketSource` bleibt unverändert.
  Der Dienst liefert Ergebnisse als Werte. Die Kommandozeile macht daraus ihre heutigen deutschen Texte, die App
  übersetzte.
- **Neue Regel für Schreibzugriffe (nur mit E1):** „Die App schreibt nach Linear nur die Verknüpfung zwischen Chat
  und Ticket und dabei, wenn der Nutzer es will, den Wechsel auf ‚in Arbeit‘. Nur nach einem Klick und nur bei
  eingeschalteter Ticket-Ansicht.“ Das ändert `CLAUDE.md`, `docs/features/tickets.md` und den Hinweistext der
  Einstellungsseite („WhisperM8 never changes tickets from here“).

### Einrichtung per Befehl

| Befehl | Was er tut |
|---|---|
| `tickets setup --check [--json]` | Zeigt den Stand und **den nächsten Schritt**: Ansicht an oder aus, je Workspace Key vorhanden, sichtbare Teams, Zuordnung dieses Ordners. Nie den Key. |
| `tickets setup --enable` / `--disable` | Schaltet die Ticket-Ansicht über den Socket (`tickets.setEnabled`). Die App schreibt den Schalter selbst, damit alle Fenster sofort reagieren. Ohne laufende App Exit 5. Steht im Audit. |
| `tickets setup --ask-key [--wait SEK]` | Öffnet in der App ein Fenster für den Key und wartet bis zu 100 s (unter den üblichen 2 Minuten eines Bash-Aufrufs). |
| `tickets setup --team ABC --project .` | wie heute |
| `tickets doctor` | wie heute, zum Schluss |

Der Befehl heißt `--check`, weil `setup --status NAME=BEDEUTUNG` schon die Regel eines Teams setzt.

**Key-Fenster** (`--ask-key`):

1. Ist die Ticket-Ansicht aus, lehnt der Befehl ab und nennt `--enable`. So gilt weiter: Schalter aus, kein
   Schlüsselbund.
2. Die App zeigt ein eigenes kleines Fenster: wer gefragt hat („Angefragt von: <Chat-Titel>“), wo man den Key in
   Linear anlegt (Knopf „Linear öffnen“), ein Sicherheitsfeld **ohne** Knopf zum Anzeigen, „Prüfen und speichern“
   und „Abbrechen“. Es gibt höchstens ein solches Fenster. Ein zweiter Aufruf holt es nach vorn.
3. Gespeichert wird mit derselben Logik wie auf der Einstellungsseite (`TicketsSettingsModel.saveKey`): Linear
   prüft den Key, der Workspace ergibt sich daraus. Ein abgelehnter Key wird nicht gespeichert.
4. Die Antwort enthält nur: gespeichert (mit Workspace), abgebrochen oder noch offen. Nie den Key, auch nicht
   gekürzt. Auch in Log, Audit und Fehlertexten steht er nicht.
5. Das Warten läuft über kurze Statusabfragen am Socket, nicht über eine lange offene Anfrage. Bei „noch offen“
   bleibt das Fenster stehen, und der Chat bittet den Nutzer, sich zu melden.
6. **Nach dem Speichern aufräumen:** Steht genau dieser Key noch in der Zwischenablage, leert die App sie und
   beansprucht den Schreibvorgang mit `ClipboardInternalWrites.claim`. Einträge im Zwischenablage-Verlauf mit genau
   diesem Text löscht sie, auch angeheftete. `ClipboardHistoryStore.delete` schreibt die Liste sofort. Das gilt
   auch für die Einstellungsseite. Was außerhalb von WhisperM8 liegt, kann die App nicht aufräumen: andere
   Verlaufs-Werkzeuge, die gemeinsame Zwischenablage anderer Geräte, Backups. Bricht der Nutzer ab, bleibt der Key
   wie heute im Verlauf. Ob der Verlauf erkannte Schlüssel gar nicht erst aufnimmt, ist E7.

**Grenze:** Jeder Prozess des Nutzers, der den Socket erreicht, kann das Fenster öffnen. Es nennt deshalb den
anfragenden Chat nur, wenn dessen Identität mit dem Sitzungs-Token geprüft ist, sonst „Angefragt über die
Kommandozeile“. Der Key geht nur an Linear und in den Schlüsselbund, nie an den Anfragenden. Dass ein Programm des
Nutzers danach selbst den Schlüsselbund liest, verhindert das nicht. Das ist heute auch so.

**Ohne Oberfläche (SSH):** `tickets setup --key-stdin` bleibt, für Skripte aus einem Passwort-Manager. Der Skill
empfiehlt `pbpaste | …` nicht mehr. Eine verdeckte Eingabe im Terminal (`--key-prompt`) kommt nur auf Wunsch (E6).

## Teil 5: Userflow

### A. Der Supervisor startet einen Chat

1. `whisperm8 chats new --project … --title "ABC-12 Ole · Export: Fehler beheben" --ticket ABC-12 --prompt "…"`
2. Die Kommandozeile prüft `ABC-12`, startet den Chat, verknüpft ihn und setzt das Ticket auf „in Arbeit“.
3. Nach wenigen Sekunden steht die Marke `ABC-12` im Chat-Kopf. Ist die rechte Spalte offen, zeigt sie „Tickets“.
4. In jeder Runde zeigt `tickets board` unter „Titel und Verknüpfung“, was nicht passt. Der Supervisor behebt es
   sofort.

### B. Der Nutzer startet selbst einen Chat

1. Neuer Chat wie gewohnt. Die Spalte zeigt „Files“, im Reiter „Tickets“ steht „Dieser Chat hängt an keinem Ticket“.
2. „Ticket hinzufügen“, dann Nummer oder ein paar Wörter, Ticket wählen, „Hinzufügen“.
3. Das Ticket erscheint im Reiter und als Marke im Kopf. Weitere Tickets kommen genauso dazu.
4. Sagt der Nutzer dem Chat „arbeite an ABC-12“, kann auch der Chat `tickets link ABC-12` aufrufen. Das Ergebnis ist
   dasselbe.

### C. Tickets lesen

1. Klick auf die Marke im Kopf. Die Spalte öffnet sich mit „Tickets“.
2. Mit einem Klick auf eine Zeile oder mit „‹ ›“ durch die Tickets gehen.
3. „In Linear öffnen“ führt zum Ticket.

### D. Ticket lösen

1. „Lösen…“ am Ticket. Die App fragt: „Fertig mit diesem Ticket“ oder „Falsch verknüpft“.
2. Die App schreibt, lädt das Verzeichnis neu und zeigt das Ergebnis. Scheitert es, bleibt das Ticket stehen, mit
   Grund und „Erneut versuchen“.

### E. Ein Entwickler richtet Linear ein

1. Der Entwickler schreibt seinem Chat: „Richte die Linear-Tickets für dieses Projekt ein.“
2. Der Chat ruft `tickets setup --check --json` auf, erklärt kurz, was passiert, und schaltet mit `--enable` ein.
   Die Anfrage des Nutzers ist die Freigabe dafür.
3. Fehlt der Key, ruft der Chat `--ask-key` auf. Der Entwickler gibt den Key im WhisperM8-Fenster ein. Der Chat
   erfährt nur: „gespeichert für Workspace …“.
4. Der Chat zeigt die sichtbaren Teams und fragt, welches zu diesem Ordner gehört. Bei mehreren rät er nicht. Dann
   `--team ABC --project .` und zum Schluss `tickets doctor`.
5. Was ein Status bedeutet (`--status NAME=…`), fragt der Chat den Nutzer oder lässt es weg.

## Teil 6: Was es bei Linear kostet

Linear erlaubt je Key 2.500 Anfragen und 3.000.000 Punkte je Stunde. Knapp sind die Anfragen. Gemessen am
30.11.2026 über `linear_cost`: „Tickets eines Chats“ kostet **1 Anfrage und 80 Punkte je Workspace**, ein einzelnes
Ticket **1 Anfrage und 150 Punkte**, ein Abruf des Boards laut `doctor` 2 Anfragen und 142 Punkte. Die Kosten des
Verzeichnisses sind **noch nicht gemessen**.

| Wann | Anfragen | Punkte |
|---|---|---|
| Verzeichnis, alle 5 Minuten bei sichtbarem Fenster | 12 je Stunde und Key (0,5 % des Budgets) bei einer Seite | messen |
| Nach einer Änderung, gebündelt, höchstens alle 10 s | 1 je Workspace und Bündel | messen |
| Ticket im Reiter lesen | 1 fürs Ticket, 1 für die Kommentare; nach 300 ms Ruhe, dann im Zwischenspeicher | 150 fürs Ticket, Kommentare nicht gemessen |
| Dasselbe Ticket noch einmal, in jedem Fenster | 0, solange sich die Änderungszeit im Verzeichnis nicht ändert; Kommentare gelten höchstens 2 Minuten | 0 |
| Nachfragen vor dem Hinweis „nicht verknüpft“ | höchstens 1 je Chat und Titel in 10 Minuten | 80 |
| Frühere Tickets anzeigen | 1 je Workspace, erst nach Klick | 80 |
| „Ticket hinzufügen“ öffnen | 0 oder 1 Board-Abruf (2 Anfragen, bei über 100 offenen Tickets mehr) | 142 |
| Je Tastendruck in der Suche | 0 | 0 |
| Chat mit einem Ticket starten (`--ticket`) | 1 zum Prüfen, 1 zum Verknüpfen, 1 für den Status | 150 plus Schreiben |

Zum Vergleich: Mit einer Abfrage je Chatwechsel kosten 100 Wechsel in einer Stunde 100 Anfragen je Workspace (4 %).
Mit dem Verzeichnis bleiben es 12. Grenzwert für die Abnahme: Das Verzeichnis kostet je Key höchstens 1 % der
Anfragen. Mehr Seiten oder Tickets heißen: Takt verlängern.

### Ohne Netz, ohne Key, Schalter aus

| Lage | Verhalten |
|---|---|
| Schalter aus | Kein Reiter, keine Marke, kein Netz, kein Griff in den Schlüsselbund; die Spalte sieht aus wie heute (E5). Läuft gerade ein Abruf, wird er abgebrochen und sein Ergebnis verworfen. War „Tickets“ offen, zeigt die Spalte „Files“. |
| Projekt ohne Team | „Dieses Projekt ist mit keinem Team verknüpft“, Knopf zu den Einstellungen und der Befehl für einen Chat. |
| Kein Key | „Für diesen Workspace fehlt der Key“, Knopf „Key eingeben…“ (dasselbe Fenster). |
| Erster Abruf scheitert | „Tickets konnten nicht geladen werden“ mit Grund und „Erneut versuchen“. Nicht „kein Ticket“: Das weiß die App nicht. |
| Netz fällt später aus | Der letzte Stand bleibt mit Uhrzeit stehen. Hinweise auf Abweichungen gibt es nur bei einem Stand, der höchstens 10 Minuten alt ist. Hinzufügen und Lösen sind aus, mit Grund. |
| „Rate limited“ | Gemeinsame Pause von 15 Minuten, der letzte Stand bleibt. „Aktualisieren“ fragt wie im Board einmal je Druck. |
| Eines von mehreren Workspaces geht nicht | Es zählt der Workspace des Chat-Projekts. Fehlt ein anderer, steht eine Zeile dabei, und die Ansicht behauptet nicht, vollständig zu sein. |
| App-Neustart | Das Verzeichnis ist leer und wird geladen. Bis dahin steht „Lädt…“, nicht „kein Ticket“. |

## Teil 7: Pakete

Jedes Paket hat einen eigenen Branch, wird gegengelesen und lässt sich einzeln mergen. Paket 1 und 2 schreiben nicht
nach Linear. Sie bringen den sichtbaren Nutzen und hängen nicht an E1.

### Paket 1: Verzeichnis und Abgleich (ohne Oberfläche)

`TicketLinkIndex`, `LinearRateGate`, `TicketTitleCheck`, `tickets.linksChanged` und der Abschnitt „Titel und
Verknüpfung“ in `tickets board`. Zuerst den Filter auf Untertitel prüfen und die Abfrage messen.

**Fertig, wenn**

- [ ] Die Kosten sind gemessen und stehen in `docs/features/tickets.md`; höchstens 1 % der Anfragen je Key.
- [ ] Zwei Fenster rufen das Verzeichnis nur einmal ab, und die Pause nach „Rate limited“ gilt auch fürs Board.
- [ ] Nach `link`, `unlink` und `done` ist das Verzeichnis nach wenigen Sekunden neu. Läuft die App nicht, klappen
      die Befehle trotzdem.
- [ ] `tickets board` nennt jede Abweichung aus der Tabelle oben, mit `--json` als Feld `titleMismatches`. Dafür
      gibt es keine weitere Anfrage. Wo das Board die Daten nicht hat (etwa ältere erledigte Tickets), meldet es
      nichts.
- [ ] Schalter aus: Ein Test belegt, dass weder Netz noch Schlüsselbund angefasst werden.

### Paket 2: Reiter zum Lesen und Marke im Kopf

Neue Datei `ChatSidePanel.swift` mit den Reitern. `ProjectDetailPanel` wird der Inhalt von „Files“. Welche Ordner
eingeklappt sind, merkt sich jetzt der Rahmen. Dazu Ticket-Reiter und Marke im Chat-Kopf. Neue Teile kommen in
eigene Dateien (`SourceSizeGuardTests`).

**Fertig, wenn**

- [ ] Ein, drei und kein Ticket, Supervisor, Terminal-Tab und jeder Zustand aus Teil 6 haben Bilder in hell und
      dunkel (`make snapshots`), bei 260 und 292 pt. Informationstragender Text hat mindestens 11 pt.
- [ ] Automatische Wahl und Wahl des Nutzers sind als pure Regel getestet, auch mit später Antwort und nach einem
      Chatwechsel. Eine überholte Antwort landet nie beim falschen Chat.
- [ ] Im Reiter „Tickets“ laufen weder Git-Wächter noch Git-Aufruf. Zurück in „Files“ ist der Baum wie vorher.
- [ ] Ein Statuswechsel eines Chats zeichnet weder Reiter noch Marke neu, eine Änderung im Verzeichnis weder
      Seitenleiste noch Tab-Leiste (`PerformanceCounters`).
- [ ] Das Fenster lässt sich weiter am Kopf der Spalte verschieben.
- [ ] Englische Texte mit deutscher Übersetzung.

### Paket 3: Verknüpfen beim Start

`TicketLinkService` herauslösen (gleiche Ausgaben und Exit-Codes wie heute), danach `chats new --ticket` und
`tickets link` mit mehreren Tickets.

**Fertig, wenn**

- [ ] Die vorhandenen `TicketsCLITests` laufen unverändert.
- [ ] Ist ein Ticket ungültig oder im falschen Workspace, entsteht kein Chat (Test: `session.new` wird nie gerufen).
- [ ] Scheitert das Verknüpfen nach dem Start, gibt es einen eigenen Exit-Code, der Chat wird genau einmal angelegt,
      und der fertige Befehl zum Nachholen steht in der Meldung.
- [ ] Bei drei Tickets und einem Fehler bleiben die zwei gelungenen verknüpft, und das Ergebnis nennt alle drei.
- [ ] Gemessen: Zeit zwischen Start und Verknüpfung, als Vergleich zu den 21 s aus Befund 1.
- [ ] Es geht mit Claude, Codex und Antigravity; Terminal-Tabs lehnen `--ticket` ab.

### Paket 4: Einrichtung per Befehl und Key-Fenster

**Fertig, wenn**

- [ ] Auf einer Test-Instanz (eigener Schlüsselbund-Eintrag) richtet ein Chat alles ein, ohne dass jemand die
      Einstellungen öffnet.
- [ ] Ein Test mit einem erfundenen Key belegt: Er steht weder in Antwort, stdout, stderr, Log, Audit noch in
      Argumenten.
- [ ] Nach dem Speichern steht der Key nicht mehr in Zwischenablage und Verlauf; anderer Inhalt bleibt unverändert.
- [ ] Abbrechen, Zeitablauf, zweiter Aufruf, abgelehnter Key und fehlende App haben je einen Test. Das Fenster hat
      Bilder in hell und dunkel.
- [ ] Alle neuen Befehle lassen sich beliebig oft wiederholen.

### Paket 5: Hinzufügen und Lösen in der App, Hinweis im Chat

Nur mit E1. Der Plugin-Hinweis ist ein eigener Teil und braucht zuerst eine Prüfung, ob das Plugin die Eingabe des
Nutzers sehen kann. Geht das nicht, entfällt er. Der Reiter und der Skill-Text gelten weiter.

**Fertig, wenn**

- [ ] Hinzufügen und beide Arten zu lösen gehen; der Schreibschutz ist derselbe Test wie für die Kommandozeile.
- [ ] Ein Doppelklick schreibt nur einmal. Nach einem Fehler steht der echte Stand aus Linear da.
- [ ] Wechselt der Nutzer während des Schreibens den Chat, gilt die Änderung weiter für den Chat vom Klick.
- [ ] Außer Verknüpfung und „in Arbeit“ schreibt die App nichts (Test über eine Quelle, die jeden anderen Aufruf
      als Fehler zählt).
- [ ] Tippen löst keine Anfrage aus (Test).
- [ ] `CLAUDE.md`, Feature-Doku und Einstellungstext nennen die neue Regel.
- [ ] Falls gebaut: Der Hinweis kommt höchstens einmal je Chat und Ticket, nur bei bekanntem Team und nur ohne
      Verknüpfung. Er löst kein `link` aus.

### Paket 6: Skills und Doku

Die Texte aus Teil 8 übernehmen, sobald die Befehle in `main` sind, nicht vorher. Sonst ruft ein Chat Befehle auf,
die es noch nicht gibt.

**Fertig, wenn**

- [ ] Jeder Befehl in den Skills existiert in `--help`, und `pbpaste` ist kein empfohlener Weg mehr.
- [ ] `docs/features/tickets.md` und die CLI-Doku sind nachgezogen.
- [ ] Probe: Ein Supervisor startet einen Chat mit zwei Tickets, erkennt eine absichtlich falsche Nummer im Titel
      und behebt sie.

**Reihenfolge:** 1 → 2 → 3 → 4 → 5 → 6. Paket 3 und 4 hängen nicht voneinander ab. Beide ändern die
Ticket-Kommandozeile, deshalb nacheinander.

## Teil 8: Vorschläge für die Skill-Texte

Noch nicht in den Ressourcen geändert. Wortlaut gilt nach den Paketen 1, 3 und 4.

### Ticket-Skill (`whisperm8-tickets-skill.md`)

Ersetzt den Punkt „Meist hat dich der Supervisor …“:

> - Meist hängst du schon am Ticket, weil der Supervisor es beim Start mitgegeben hat (`chats new --ticket`). Direkt
>   nach dem Start kann `tickets mine` noch leer sein. Nennt dein Auftrag ein Ticket, an dem du arbeiten sollst,
>   und es fehlt, häng dich mit `tickets link ABC-12` selbst an. Doppelt schadet nicht. Mehrere auf einmal:
>   `tickets link ABC-12 ABC-40`.
> - Hat der Nutzer dich selbst gestartet und sagt, dass du an einem Ticket arbeiten sollst, häng dich an. Wird ein
>   Ticket nur erwähnt oder verglichen, nicht. Bist du unsicher, frag.
> - Wechselt deine Arbeit zu einem anderen Ticket: erst das neue verknüpfen, dann das alte mit `tickets done`
>   abgeben. `unlink` nur, wenn die Verknüpfung nie richtig war.

Ersetzt den Punkt „Einrichtung …“:

> - **Einrichten, nur wenn der Nutzer es verlangt:** Mit `tickets setup --check --json` siehst du den Stand und den
>   nächsten Schritt. Dann `--enable`, bei fehlendem Key `--ask-key`, dann `--team ABC --project .`, zum Schluss
>   `tickets doctor`. Welches Team zum Ordner gehört, entscheidet der Nutzer, wenn mehrere in Frage kommen.
> - **Der Key läuft nie durch dich.** Bitte den Nutzer nie, ihn in den Chat zu schreiben. Lies ihn nicht aus
>   Zwischenablage, Schlüsselbund, Dateien oder Bildschirmfotos. `--ask-key` öffnet ein Fenster von WhisperM8, nur
>   dort gibt der Nutzer ihn ein. Solange es offen ist, machst du keine Bildschirmfotos. Meldet der Befehl „noch
>   offen“, sag dem Nutzer, dass das Fenster wartet, und frag nicht in einer Schleife nach. Steht ein Key doch im
>   Chat, wiederhole ihn nicht und rate, ihn in Linear zu widerrufen und neu anzulegen.

### Jarvis-Skill (`whisperm8-jarvis-skill.md`, Abschnitte 3 und 11)

Ersetzt in Abschnitt 3 „Start“ und in Abschnitt 11 „Du hängst ihn selbst an …“:

> - **Tickets gehören zum Start:** `whisperm8 chats new … --ticket ABC-12`, bei mehreren `--ticket` je Ticket. Der
>   Befehl prüft alle Tickets, bevor er den Chat anlegt. Meldet er „Chat läuft, Verknüpfung fehlt“, führ den
>   genannten `tickets link`-Befehl aus und wiederhole `chats new` **nicht**. Bekommt ein laufender Chat neue Arbeit,
>   verknüpfst du ihn **vor** dem Auftrag: `tickets link ABC-12 --chat <ID>`, dann Titel, dann Auftrag.
> - Ein Prüfer, der ein Ticket nur gegenliest, hängt an ihm nur, wenn das Projekt es so will. Sonst trägt er auch
>   seine Nummer nicht vorn im Titel.

Ergänzt „Jede Runde `whisperm8 tickets board`“:

> - Steht etwas unter **„Titel und Verknüpfung“**, klärst du es in derselben Runde. Maßgeblich ist der Auftrag,
>   nicht der Titel: fehlt die Verknüpfung, `link`; stimmt der Titel nicht, `chats rename`; ist das Ticket
>   erledigt, kommt die Nummer aus dem Titel. `unlink` nur bei einer falschen Verknüpfung, nach getaner Arbeit
>   `done`. Kennst du den Auftrag nicht, frag den Nutzer, statt zu raten. Chats, die der Nutzer selbst führt,
>   änderst du nicht. Die Abweichung nennst du ihm.
> - Ein leerer Abschnitt heißt nur, dass das Board nichts gefunden hat. Ob jeder arbeitende Chat ein Ticket hat,
>   steht weiter unter „Laufende Chats ohne offenes Ticket“.

## Teil 9: Grenzen und Tests

**Grenzen**

- Die Verknüpfung sagt, woran ein Chat arbeiten **soll**, nicht woran er gerade arbeitet. Eine falsche, aber in sich
  stimmige Nummer in Titel und Verknüpfung findet kein Abgleich.
- Der Anhang mit dem Chat-Titel ist für alle im Workspace sichtbar. „Ticket hinzufügen“ weist in einer Zeile darauf
  hin.
- Nach einer Umbenennung steht der alte Chat-Titel am Ticket, bis jemand wieder verknüpft. Wie heute, nicht Teil
  dieses Tickets.
- Verknüpfungen, die jemand direkt in Linear ändert, sieht die App erst nach bis zu fünf Minuten oder mit
  „Aktualisieren“.
- Der Abgleich erkennt nur eine Nummer am Titelanfang.
- Im Reiter lassen sich Tickets nicht bearbeiten (eigenes Ticket, wie in WM8-145 festgehalten). Controller und
  Tastatur-Insel bekommen dafür keine neuen Wege.

**Automatische Tests** (ohne Netz, Schlüsselbund und App): `TicketTitleCheck` (jede Zeile der Tabelle,
Groß- und Kleinschreibung, unbekanntes Team, „UTF-8“), `TicketLinkIndex` (Takt, Bündeln, überholte Antworten, Pause,
Schalter aus, mehrere Workspaces, mehrere Seiten, fremde Anhänge), `TicketLinkService` (Schreibschutz, Status,
Teilerfolg), Parser und Ablauf von `chats new --ticket`, Auswahl des Reiters, Key-Fenster und Aufräumen, Routing der
neuen Socket-Methoden. Dazu die vorhandenen Wächter für Lokalisierung, Dateigröße, Schriftgröße und Einstellungen.

**Von Hand, nach dem Bau:**

- [ ] Zehnmal schnell zwischen Chats mit und ohne Ticket wechseln: Die Terminals springen nicht, der Reiter passt.
- [ ] Netz aus und wieder an, während der Reiter offen ist.
- [ ] Zwei Fenster mit verschiedenen Chats, dazu ein Raster mit Wechsel der Kachel.
- [ ] Schalter aus, während der Reiter offen ist.
- [ ] Key-Fenster mit einem echten Key, den der Nutzer selbst eingibt; danach den Verlauf prüfen.
- [ ] Vergleich mit `make dev-release` an der echten App: Chatwechsel mit und ohne offenen Reiter. Wird er
      merklich langsamer, geht das Paket nicht in `main`.

## Teil 10: Offene Entscheidungen

**E1. Darf die App beim Hinzufügen und Lösen nach Linear schreiben?** Heute ändert nur die Kommandozeile etwas in
Linear, die App liest nur. „Ticket hinzufügen“ in der App bedeutet aber, dass sie am Ticket eine Verknüpfung
anlegt.

- **A (Empfehlung):** Ja, aber nur die Verknüpfung und auf Wunsch den Wechsel auf „in Arbeit“, nur nach einem Klick.
- B: Nein. Die App zeigt den passenden Befehl zum Kopieren, ein Chat führt ihn aus. Das Kriterium „in der App
  hinzufügen und lösen“ aus WM8-145 ist dann nicht erfüllt.

**E2. Soll sich die rechte Spalte von selbst öffnen, wenn du zu einem Chat mit Ticket wechselst?** Beim Auf- und
Zuklappen ändert sich jedes Mal die Breite der Terminals, der Text springt.

- **A (Empfehlung):** Nein. Ist die Spalte offen, zeigt sie von selbst „Tickets“. Ist sie zu, steht die
  Ticket-Nummer im Chat-Kopf, ein Klick öffnet die Spalte.
- B: Sie öffnet sich bei jedem Chat mit Ticket und bleibt danach offen. Wer sie schließt, bei dem bleibt sie für
  diesen Chat zu.
- C: Sie öffnet und schließt sich bei jedem Wechsel passend zum Chat. Die Terminals springen dann oft.

**E3. Soll ein Ticket auf „in Arbeit“ wechseln, wenn du es in der App zu einem Chat hinzufügst?** Der Befehl
`tickets link` macht das heute automatisch. Vielleicht willst du ein Ticket aber auch nur zum Lesen danebenlegen.

- **A (Empfehlung):** Ein Kästchen „Auf ‚in Arbeit‘ setzen“, vorausgewählt, nur bei noch nicht begonnenen Tickets.
- B: Immer, wie beim Befehl.
- C: Nie aus der App.

**E4. Was soll „Ticket lösen“ in der App tun?** Ist die Arbeit fertig, soll am Ticket stehen bleiben, welcher Chat
daran saß. War die Verknüpfung ein Versehen, soll sie weg.

- **A (Empfehlung):** Die App fragt jedes Mal: „Fertig mit diesem Ticket“ (Spur bleibt) oder „Falsch verknüpft“
  (wird gelöscht). Den Status ändert sie nie.
- B: Immer nur beenden, nie löschen. Fehler bleiben dann als Spur am Ticket stehen.
- C: Immer löschen. Dann sieht ein fertiges Ticket aus, als hätte nie ein Chat daran gearbeitet.

**E5. Was zeigt die rechte Spalte, wenn die Ticket-Ansicht ausgeschaltet ist?** Sie ist ab Werk aus. Die meisten
Nutzer haben vielleicht kein Linear.

- **A (Empfehlung):** Keinen Reiter „Tickets“, die Spalte bleibt wie heute. Eingerichtet wird über einen Chat
  („Richte die Linear-Tickets ein“) oder in den Einstellungen.
- B: Immer einen Reiter „Tickets“ mit kurzer Erklärung und dem Knopf „Einrichten“. Leichter zu finden, aber Werbung
  für alle, die kein Linear nutzen. Der Entwurf zeigt beide Fassungen.

**E6. Wo soll man den Linear-Key eingeben können, wenn ein Chat die Einrichtung übernimmt?** Durch den Chat darf er
nie laufen.

- **A (Empfehlung):** Nur in einem eigenen Fenster von WhisperM8, das der Chat per Befehl öffnet. Der vorhandene Weg
  über stdin bleibt für Skripte, wird aber nicht mehr empfohlen.
- B: Zusätzlich verdeckt im Terminal, für Rechner ohne Oberfläche. Das ist ein zweiter Weg, der eigene Prüfungen
  braucht: Er darf nicht in einem Chat laufen.

**E7. Soll der Zwischenablage-Verlauf erkannte Linear-Keys gar nicht erst aufnehmen?** Wer seinen Key in Linear
kopiert, hat ihn heute im Klartext im Verlauf, wenn Linear ihn beim Kopieren nicht als vertraulich markiert. Nach
erfolgreichem Speichern räumt die App ihn in jedem Fall weg (Paket 4). Offen ist, was gilt, wenn man abbricht oder
den Key woanders braucht.

- **A (Empfehlung):** Ja, wenn der kopierte Text als Ganzes genau ein Linear-Key ist. Längere Texte, in denen ein
  Key vorkommt, bleiben wie heute im Verlauf. Das wird ein eigenes kleines Ticket, weil es die Zwischenablage für
  alle ändert.
- B: Nein, das Aufräumen nach dem Speichern reicht.

**E8. Soll das Plugin einen Chat daran erinnern, sich zu verknüpfen, wenn du ein Ticket nennst?** Das beträfe
selbst gestartete Claude-Chats ohne Ticket. Codex und Antigravity haben das Plugin nicht. Ob es technisch geht, ist
noch offen.

- **A (Empfehlung):** Ja, wenn die Prüfung in Paket 5 es erlaubt: höchstens ein kurzer Hinweis je Chat und Ticket,
  nie eine automatische Verknüpfung.
- B: Nein, der Reiter und der Ticket-Skill reichen.
- C: Bei jedem Start ein Hinweis. Das kostet in jedem Chat Kontext, auch wenn es um kein Ticket geht.

## Zweitmeinung

Die Zweitmeinung liegt noch nicht vor und ist nicht eingearbeitet. Dieser Stand ist ohne sie entstanden.
