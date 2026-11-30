---
status: Vorschlag, E1–E11 offen; Bau nicht freigegeben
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
   werden geprüft, bevor der Chat entsteht. Fällt Linear aus, startet der Chat ohne Verknüpfung und der Befehl
   meldet das.
3. **Ein gemeinsames Verzeichnis statt einer Abfrage je Chat:** Eine Anfrage je Workspace liefert alle laufenden
   Verknüpfungen. Daraus entstehen Reiter, Marke und Abgleich mit dem Titel. Wer zwischen Chats wechselt, löst
   dafür keine Anfrage aus.
4. **Hinzufügen und Lösen in der App schreibt nach Linear.** Das widerspricht der heutigen Regel „Die App liest
   nur“ und braucht eine ausdrückliche Entscheidung (E1). Empfehlung: eine eng begrenzte Ausnahme, nur für
   Verknüpfung und Wechsel auf „in Arbeit“.
5. **Der Key geht nur in ein Eingabefeld der App.** Der Chat öffnet es per Befehl und erfährt nur das Ergebnis.
   Der heutige Weg `pbpaste | …` lässt den Key im Zwischenablage-Verlauf zurück (Befund 6).

6. **Zwei Arten, klar getrennt (Wunsch vom 30.11.2026):** „Arbeitet daran“ ist die heutige Verknüpfung in Linear.
   „Zur Ansicht“ legt ein Chat mit `tickets present` in den Reiter, wenn er Tickets bespricht oder zeigt. Das steht
   nur in der App. Es ändert keinen Status und macht niemanden zum Bearbeiter. Gebaut wird es als eigenes Paket (7),
   Reiter und Datenmodell kennen beide Arten von Anfang an.

## Teil 1: Ist-Stand

### Rechte Spalte

| Was | Wo |
|---|---|
| Die Spalte kennt nur das gewählte **Projekt**, keinen Chat | `Views/ProjectDetailPanel.swift:16-18`, eingebaut in `Views/AgentChatsView.swift:546-550` |
| Sie ist ab Werk zu. Ob sie offen ist, merkt sich jedes Fenster, vermutlich aber nur bis zum Neustart der App (Befund 10) | `AgentChatsView.swift:247` (`@SceneStorage`), `AgentChatsWindowAccessor.swift:53`, Knopf `AgentChatsView+TabStrip.swift:446` |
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

8. **Für „bespricht nur“ gibt es heute nichts.** `link` schreibt immer „arbeitet seit …“ und setzt ein noch nicht
   begonnenes Ticket auf „in Arbeit“. Mit `--no-status` bleibt der Status, der Chat steht trotzdem als Bearbeiter da.
9. **Ein Chat, der nur bespricht, gilt als Lücke.** `tickets board` führt ihn unter „Laufende Chats ohne offenes
   Ticket“. Der Ticket-Skill sagt dazu „verknüpfen, oder stoppen“ (`whisperm8-tickets-skill.md:96`), der
   Jarvis-Skill „Lücken schließt du sofort“ (`whisperm8-jarvis-skill.md:667-670`). Ein Supervisor, der sich daran
   hält, verknüpft einen Produkt-Chat falsch oder stoppt ihn mitten im Gespräch.

10. **Eine geöffnete Spalte ist nach dem Neustart der App vermutlich wieder zu.** Ihre Sichtbarkeit liegt in
    `@SceneStorage`. Laut Kommentar im Code (`AgentChatsView.swift:258-261`) hängt das an der Wiederherstellung durch
    macOS, und die ist mit `isRestorable = false` abgeschaltet (`AgentChatsWindowAccessor.swift:53`). Die Breite der
    Spalte liegt deshalb in `@AppStorage`, ihre Sichtbarkeit nicht. Aus dem Code gelesen, nicht mit einem Neustart
    geprüft. Wer die Spalte „standardmäßig offen“ will, müsste sie nach jedem Neustart neu öffnen.
11. **In engen Fenstern ginge eine automatisch geöffnete Spalte auf Kosten des Terminals.** Die 480 pt für den Inhalt
    sind keine feste Grenze: `InspectorWidthResolver.maxWidth` gibt der Spalte immer mindestens 260 pt.

## Teil 3: Geprüfte Vermutungen

| Vermutung | Ergebnis |
|---|---|
| Verknüpfen als Teil des Starts ist am robustesten | **Ja, mit einer Ergänzung.** Erst alle Tickets prüfen (gibt es sie, richtiger Workspace), dann den Chat anlegen, dann verknüpfen. Fällt Linear aus, startet der Chat trotzdem, ohne Verknüpfung. Eine kurze Lücke bleibt, weil es die Chat-ID erst nach dem Anlegen gibt. Scheitert der letzte Schritt, läuft der Chat weiter, und der Befehl nennt genau das, was nachzuholen ist. |
| Die App soll Abweichungen selbst anzeigen | **Ja.** Im Reiter für den Nutzer, in `tickets board` für den Supervisor. Beide nutzen dieselbe pure Regel. Nicht in der Seitenleiste: Das brächte einen weiteren Auslöser für das Neuzeichnen. |
| Das Plugin gibt beim Start einen Hinweis | **Nur gezielt.** Ein Hinweis bei jedem Start kostet in jedem Chat Kontext, auch ohne Tickets. Besser ein Hinweis, wenn der Nutzer ein bekanntes Ticket nennt und der Chat an keinem hängt. Die Plugin-Datei nutzt heute kein Ereignis, das die Eingabe des Nutzers liefert (`register.tsx`: `session.start`, `skill.prompt`, `tool.call` und andere). Ob es eines gibt, muss Paket 5 zuerst klären. Es gilt ohnehin nur für Claude. |
| Ein Knopf „Ticket hinzufügen“ im Reiter | **Ja.** Das ist der einzige Weg, der für Claude, Codex und Antigravity gleich geht. |
| Regeln gehören in Skills und App, nicht in eine globale CLAUDE.md | **Ja.** Was verlässlich sein muss, erledigt die App oder die Kommandozeile. Der Skill erklärt, wie man es nutzt. |
| Der Key geht in ein Eingabefeld der App, der Chat löst nur aus | **Ja.** Zusätzlich räumt die App nach dem Speichern den kopierten Key auf (Befund 6). |
| Es braucht zwei Arten: „arbeitet daran“ und „zur Ansicht“ | **Ja.** Geprüft an Befund 8 und 9 und an den drei verworfenen Wegen für „zur Ansicht“ unten. |

**Verworfen:**

- **Ein Ticket aus dem Titel automatisch verknüpfen.** Ein Titel ist keine Zusage. Ein Prüfer nennt ein Ticket
  auch, ohne daran zu bauen, und „in Arbeit“ wäre dann falsch. Die App schlägt die Verknüpfung nur vor.
- **Eine eigene Zuordnung in der App, wer woran arbeitet.** Dann gäbe es zwei Wahrheiten. Das Verzeichnis unten ist nur ein
  Zwischenspeicher, der jederzeit neu geladen werden kann.
- **Die App ruft zum Schreiben ihre eigene Kommandozeile auf.** Das hielte die Regel dem Wortlaut nach ein,
  bringt aber einen Kindprozess und deutsche Fehlertexte, die die Oberfläche auseinandernehmen müsste.
- **Verknüpfen in der App, bevor der Chat startet** (im Handler von `session.new`). Der Start hinge dann am Netz,
  und der Handler hat nur 10 Sekunden.

- **„Zur Ansicht“ als Anhang in Linear mit anderem Text (etwa „bespricht“).** Der Anhang wäre für alle im Workspace
  sichtbar. Außerdem gilt nur „arbeitet …“ als laufend und jeder andere Text als beendet
  (`TicketChatLinkFormat.isActive`). Board und ältere Versionen zeigten ein bloß besprochenes Ticket als „abgegeben“.
- **„Zur Ansicht“ als Feld am Chat im Workspace.** Jede Änderung am Workspace löst in jedem Fenster Folgearbeit über
  alle Chats aus (`AgentChatsView`, `onChange(of: workspace)`).
- **„Zur Ansicht“ nur im Speicher.** Nach jedem Neustart der App wäre die Liste leer, obwohl das Gespräch weitergeht.
  Für den Neustart ohne Chatverlust müsste sie zusätzlich ins Übergabe-Manifest.

## Teil 4: Zielbild

### Reiter

- Oben in der Spalte stehen zwei Reiter: **Changes** und **Tickets**, mit der Zahl der offenen Verknüpfungen.
- **Zwei Abschnitte**, sobald es beide Arten gibt: „Arbeitet daran“ und darunter „Zur Ansicht“, je mit Anzahl. Sie
  unterscheiden sich durch Überschrift und Symbol, nicht nur durch Farbe. Die Zahl am Reiter zählt beide. Ein Ticket
  steht nie doppelt da: „Arbeitet daran“ geht vor.
- **Automatische Wahl:** Hat der gewählte Chat mindestens ein Ticket, gleich welcher Art, zeigt die Spalte „Tickets“, sonst
  „Changes“. Wählt der Nutzer selbst einen Reiter, gilt das für diesen Chat bis zum Neustart der App. Trifft die
  Antwort von Linear erst später ein, wechselt der Reiter nur, solange der Nutzer in diesem Chat noch nichts
  gewählt hat.
- **„Changes“ bleibt, wie die Spalte heute ist:** Projekt, Branch und die vier Knöpfe stehen dort unter den Reitern.
- **Die App merkt sich, ob die Spalte offen ist** (Befund 10), bei jeder Wahl in E2. Der zuletzt gesetzte Zustand
  wird gespeichert und gilt als Startwert für jedes Fenster, schon vor dem ersten Layout. Danach führt jedes Fenster
  seinen eigenen Zustand: Wer die Spalte in einem Fenster öffnet, verschiebt in den anderen nichts. **Einmal geöffnet
  bleibt sie offen**, auch nach einem Neustart, und zeigt bei Chats mit Ticket von selbst „Tickets“. Ab Werk bleibt
  sie zu.
- **Die Spalte öffnet sich nicht selbst** (E2, Möglichkeit A). Beim Auf- und Zuklappen ändert sich die Breite jedes sichtbaren
  Terminals. Wer zwischen Chats mit und ohne Ticket wechselt, sähe bei jedem Wechsel einen Sprung, und jede CLI
  zeichnete neu. Stattdessen steht im Chat-Kopf eine Marke (`ABC-12`, bei mehreren `ABC-12 +2`). Sie
  nennt nur Tickets, an denen der Chat arbeitet. Für Tickets zur Ansicht steht daneben „3 zur Ansicht“. Ein Klick
  öffnet die Spalte mit den Tickets. Sie ist ohne Überfahren sichtbar.
- **„+ Ticket“ statt der Marke,** wenn der Chat noch gar kein Ticket hat. So findet man das Hinzufügen auch bei
  geschlossener Spalte. Das steht nur in Projekten mit zugeordnetem Team, mit frischem Stand und nicht in
  Supervisor-Chats oder Terminal-Tabs. Es kommt mit dem Hinzufügen-Feld (Paket 5 oder 7), vorher nicht.
- **Falls E2, Möglichkeit B:** Die Spalte öffnet sich nur in dem Moment, in dem der Nutzer zu einem Chat mit
  mindestens einem bekannten Ticket wechselt, gleich welcher Art. Kommt die Antwort von Linear erst danach, bleibt sie
  zu, sonst spränge der Text beim Tippen. Sie bleibt auch zu,
  - wenn der Nutzer sie in diesem Chat geschlossen oder dort „Changes“ gewählt hat (bis zum Neustart der App),
  - im Raster und im Ticket-Modus,
  - wenn dem Terminal weniger als 480 pt blieben (Befund 11),
  - beim Start der App und wenn nur die Auswahl nachrückt, etwa nach dem Schließen eines Tabs,
  - bei `tickets present`.

  Von selbst schließt sie sich nie. Automatisches Öffnen ändert den gespeicherten Startwert nicht, das tut nur der
  Nutzer.
- **Ein Ticket:** Nummer, Titel, Status und Text direkt. **Mehrere:** oben eine Liste mit Nummer **und Titel**, darunter das gewählte
  Ticket, dazu „‹ 1 von 3 ›“. Die Liste zeigt rund sechs Zeilen und scrollt dann für sich.
  Sonst schöben 20 Tickets den Text aus dem Bild. Den Text setzt `TicketTextDocument` wie in der Triage: ein `NSTextView`, nur
  sichere Links, keine Bilder.
- **Über dem Titel:** Status, Priorität, Person, Stand der Kästchen (`1/3`) und Labels. Die Zeile bricht um.
- **Knöpfe:** „In Linear öffnen“ (folgt der Einstellung `linearLinkTarget`), „Link kopieren“ (`TicketCopyText`), „Ticket hinzufügen“, „Lösen…“ und
  „Aktualisieren“. Status, Text und Kommentare lassen sich hier nicht ändern.
- **Frühere Tickets:** „Frühere Tickets anzeigen“ lädt beendete Verknüpfungen erst nach dem Klick.
- **Im Ticket-Modus** (Board) zeigt die Spalte nur „Changes“. Ihr Ticket-Reiter zeigte sonst die Tickets eines
  Chats, der hinter dem Board liegt.
- **Raster:** Es gilt die Kachel mit dem Fokus. **Terminal-Tabs** haben keinen Ticket-Reiter.
- **Supervisor-Chats** (Titel beginnt mit „Jarvis“) brauchen kein Ticket. Der Reiter sagt das, statt eine Lücke
  zu melden.

### Zwei Arten: „arbeitet daran“ und „zur Ansicht“

| | Arbeitet daran | Zur Ansicht |
|---|---|---|
| Bedeutet | Der Chat bearbeitet das Ticket. | Der Chat bespricht oder zeigt es. |
| Befehl | `tickets link`, `chats new --ticket` | `tickets present` |
| Steht in | Linear, als Anhang für alle sichtbar | nur auf diesem Mac, eigene Datei der App |
| Status | geht auf „in Arbeit“, wenn noch nicht begonnen | bleibt immer gleich |
| In Board, `mine`, Ansichten „Mit Agent“ | ja | nein, nie als Bearbeiter; das Board nennt nur die Anzahl am Chat |
| Abgleich mit dem Titel | zählt | zählt nicht |
| Endet | mit `done` oder `unlink`, in der App über „Lösen…“ | von selbst (E10) oder mit einem Klick, ohne Rückfrage |
| Anderer Workspace | nur mit `--other-workspace` | erlaubt, weil es nur liest; die Zeile nennt den Workspace |

**Befehl:** Der Name `present` ist frei. `show` gibt ein Ticket als Text aus, `open` holt die App nach vorn und
schaltet aufs Board.

| Befehl | Was er tut |
|---|---|
| `tickets present ABC-12 ABC-40` | Legt die Tickets in dieser Reihenfolge dazu. Schon vorhandene bleiben an ihrem Platz. |
| `tickets present --replace ABC-12 …` | Ersetzt die Liste in einem Schritt, etwa beim Wechsel des Themas. |
| `tickets present --remove ABC-12 …` / `--clear` | Nimmt einzelne oder alle weg. |
| `tickets present --list [--json]` | Zeigt die eigene Liste, Nummern mit Ablauf, ohne Linear zu fragen. |

- **Nur für den eigenen Chat.** Wie beim Jarvis-Board zählt nur der Aufrufer mit gültigem Sitzungs-Token
  (`AgentControlRequestHandler+Board.swift`, `verifiedOwner`). Jeder Chat, den die App in einem Terminal startet,
  bekommt ein Token, gleich bei welchem Anbieter (`AgentTerminalView.swift`). Ein `--chat` gibt es nicht: Kein Chat
  legt einem anderen etwas in die Spalte. Auch der Supervisor zeigt Tickets in seinem eigenen Chat. Ohne gültiges
  Token lehnt die App ab.
- **Alles oder nichts.** Die App prüft erst Schalter, Anzahl, Teams und ob Linear alle Tickets kennt. Fehlt eines,
  bleibt die Liste unverändert, und die Meldung nennt es. `--remove`, `--clear` und `--list` brauchen kein Netz.
- **Wiederholen ist harmlos.** Derselbe Befehl führt zum selben Ergebnis, auch nach „keine Antwort von der App“.
  Eine abgelaufene Anfrage verwirft die App vor dem Schreiben (`isExpired`). Der Handler bekommt wie `tickets.open`
  30 Sekunden.
- **Stört nicht.** Der Befehl holt die App nicht nach vorn, wechselt weder Chat noch Fokus oder Diktat-Ziel und
  öffnet die Spalte nicht (E2). Hat der Nutzer schon ein Ticket gewählt, bleibt es offen. Sonst zeigt der Reiter
  das erste neue. Hat er in diesem Chat „Changes“ gewählt, steigt nur die Zahl.
- **Schreibt nichts nach Linear.** Der Dienst dahinter (`TicketPresentService`, neu) bekommt eine schmale
  Schnittstelle, die nur Tickets lesen kann. Ein versehentlicher Schreibaufruf ist dort nicht möglich.
- **Obergrenze:** 20 Tickets je Chat (E11). Was darüber liegt, wird ganz abgelehnt, nicht still gekürzt. Die Meldung
  rät, die Liste zu ersetzen oder eine Linear-Ansicht zu nehmen.
- **Lebensdauer (E10):** Ein Eintrag verschwindet, wenn Chat oder Nutzer ihn entfernt, wenn der Chat archiviert oder
  gelöscht wird, oder sieben Tage, nachdem der Chat ihn zuletzt gezeigt hat. Lesen verlängert nicht. Stoppen,
  Fortsetzen und ein Neustart der App ändern nichts. Das „Ende des Gesprächs“ taugt nicht als Grenze: Ein Chat wird
  oft gestoppt und später fortgesetzt, und bei `/clear` beginnt das Gespräch im selben Chat neu.
- **Vom Zeigen zum Arbeiten:** Am Ticket steht „Daran arbeiten…“. Dahinter liegt der normale Weg mit Schreibschutz,
  Statuswechsel und Hinweis (braucht E1 und Paket 5). Per Befehl bleibt es `tickets link`. Zeigt ein frischer Stand
  aus Linear die laufende Verknüpfung, entfernt die App den Eintrag „zur Ansicht“. So taucht das Ticket nach `done`
  nicht plötzlich wieder dort auf. Eine Verknüpfung entsteht nie von selbst.

**Speicherort:** `chat-shown-tickets.json` in den eigenen Daten der App, nach dem Vorbild von
`agent-task-lists.json`. Sie enthält je Chat-ID die Ticket-Nummern mit dem Zeitpunkt des letzten Zeigens. Titel,
Status und Text stehen nie darin, sie kommen aus Linear und bleiben im Speicher.

- Die App ist der einzige Schreiber, abseits des Main Threads und atomar. Die Kommandozeile geht über den Socket
  (`tickets.present`). Weil die Liste in einer Datei steht, braucht sie kein Feld im Übergabe-Manifest. Einträge
  gehen erst nach gelungenem Speichern in die Anzeige. Scheitert es, meldet der Befehl einen Fehler.
- Aufgeräumt wird beim Laden und bei jedem Schreiben, nicht bei jeder Änderung am Workspace. Abgelaufene oder
  archivierte Einträge zeigt die App auch vorher nicht. Ist der Workspace noch nicht geladen, löscht sie keine
  Chats. Eine unlesbare Datei überschreibt sie nicht still, der Befehl lehnt dann ab.
- **Passt das zur Regel „keine eigene Zuordnung“?** Ja, wenn man sie genauer fasst: **„Wer an einem Ticket arbeitet,
  steht nur in Linear. Die App merkt sich zusätzlich nur, welche Tickets ein Chat gerade zeigt.“** Die Liste sagt
  nichts über Arbeit aus. Geht sie verloren, muss der Chat die Tickets nur neu zeigen. Paket 7 ändert dafür
  `docs/features/tickets.md` und trägt die Datei in `CLAUDE.md` unter „Eigene Daten“ ein.

**Board:** Ein laufender Chat mit Tickets zur Ansicht bleibt unter „ohne offenes Ticket“, trägt dort aber den Zusatz
„zeigt 3 Tickets“ (`--json`: `shownCount`). Die Zahl kommt aus der laufenden App. Sie beweist nicht, dass der Chat
nur bespricht. Der Supervisor sieht deshalb in den Auftrag, bevor er etwas ändert.

**Skills außerhalb dieses Repos:** Dieses Repo liefert nur den allgemeinen Teil, also Befehl, Hilfe und den Abschnitt
im Ticket-Skill. Wer einen eigenen Skill pflegt, ergänzt dort den Baustein aus Teil 8. Der verweist auf den
Ticket-Skill, statt die Regeln zu kopieren. Das passiert dort, wo der Skill liegt, nicht in diesem Repo. Namen,
Teams und Beispiele des anderen Projekts bleiben dort. WhisperM8 erkennt keinen Chat am Namen seines Skills: Jeder
Chat darf `present` nutzen. Kennt eine ältere Version den Befehl nicht, endet er mit Exit 1 („Unbekannter Befehl“).
Der Skill nennt dann Nummer und Titel im Text und weicht nie auf `link` oder `open` aus.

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

**Zusätzlich fürs Board: noch verknüpft, obwohl erledigt.** Steht ein **laufender** Chat noch als Bearbeiter an einem
erledigten oder verworfenen Ticket, meldet `tickets board` auch das. Der Supervisor beendet die Verknüpfung mit
`tickets done ABC-12 --no-summary --chat <ID>`. Der Status bleibt dabei gleich. Mehrere Chats am selben Ticket sind
keine Abweichung: Bauender Chat und Prüfer arbeiten oft zusammen, und `link` weist ohnehin darauf hin.

### Verzeichnis der Verknüpfungen

`TicketLinkIndex` (neu) hält je Workspace, welcher Chat an welchen offenen Tickets hängt, mit Nummer, Titel,
Status, Adresse und Änderungszeit, aber ohne Beschreibung. Es gibt **eines je App**, nicht je Fenster. Es liegt
nur im Speicher.

- **Abfrage:** offene Tickets mit mindestens einem Anhang, dessen Adresse mit `whisperm8://chat/` und dessen Untertitel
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
  2. Erst den Workspace prüfen (geht ohne Netz), dann alle Tickets lesen. **Was sicher falsch ist, verhindert den
     Start; was sich gerade nicht prüfen lässt, nicht:**
     - Ticket gibt es nicht, Nummer oder Team ist unbekannt oder der Workspace falsch: **kein** Chat (Exit 3 oder 4).
     - Kein Netz, „Rate limited“, Key fehlt oder abgelehnt, unlesbare Antwort: Der Chat startet **ohne**
       Verknüpfung, und die Kommandozeile versucht sie danach nicht mehr. Weiter bei Schritt 5. Ein Ausfall von
       Linear hält so keine Arbeit auf.
     - Beides zugleich: kein Chat. Die Prüfung hat insgesamt höchstens 25 Sekunden. Nach dem ersten Ausfall fragt sie
       Linear nicht weiter und meldet die übrigen Tickets als ungeprüft.

     Ein erledigtes Ticket gibt nur einen Hinweis, wie bei `link`.
  3. `session.new` anlegen. ID, Titel und Projekt kommen aus der Antwort, deshalb muss die Kommandozeile nicht
     warten, bis die App gespeichert hat.
  4. Nach einer gelungenen Prüfung verknüpfen und bei Bedarf den Status setzen, je Ticket einzeln. Was gelungen ist, bleibt.
  5. Ergebnis je Ticket ausgeben, mit `--json` als `tickets: [{key, checked, linked, error}]`. Fehlt eine Verknüpfung,
     endet der Befehl mit einem **eigenen Exit-Code**. Die Meldung sagt, dass der Chat läuft, nennt den fertigen
     `tickets link`-Befehl und warnt davor, `chats new` zu wiederholen.
  6. Bleibt die Antwort auf `session.new` aus (Exit 5), wird nichts verknüpft. Dann gilt die vorhandene Regel: erst
     nachsehen, nicht wiederholen.
- **`tickets link ABC-12 ABC-40 [--chat …]`** nimmt mehrere Tickets, nach derselben Regel: erst alle prüfen, dann
  einzeln schreiben, Ergebnis je Ticket.
- **Hinzufügen in der App:** Nach der Wahl des Tickets stehen zwei Knöpfe da, keiner ist vorausgewählt: **„Nur
  ansehen“** (Paket 7, schreibt nichts nach Linear) und **„Chat arbeitet daran“** (Paket 5, braucht E1). Bis Paket 7
  gibt es nur den zweiten. Das Feld nimmt eine Nummer, eine Linear-Adresse oder Suchwörter.
  - Suchwörter durchsuchen die offenen Tickets des Teams **im Speicher**, aus dem Stand des Boards, wenn er
    höchstens zwei Minuten alt ist. Sonst lädt die App ihn einmal beim Öffnen. Tippen löst nie eine Anfrage aus.
  - Eine Nummer oder Adresse kostet nach Enter eine Anfrage.
  - Nennt der Titel ein Ticket, steht es als Vorschlag oben.
  - „Auf ‚in Arbeit‘ setzen“ gilt nur für „Chat arbeitet daran“, erscheint nur bei einem noch nicht begonnenen
    Ticket und ist vorausgewählt (E3).
  - „Chat arbeitet daran“ lehnt Tickets aus einem anderen Workspace ab. `--other-workspace` gibt es nur in der Kommandozeile.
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
4. Die Antwort enthält nur: gespeichert (mit Workspace und den sichtbaren Teams, damit der Chat gleich nach dem Team
   fragen kann), abgebrochen oder noch offen. Nie den Key, auch nicht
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

1. Neuer Chat wie gewohnt. Die Spalte zeigt „Changes“, im Reiter „Tickets“ steht „Dieser Chat hängt an keinem Ticket“.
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

### F. Ein Chat bespricht Tickets mit dem Nutzer

1. Der Nutzer geht mit seinem Produkt-Chat fünf Tickets durch.
2. Der Chat ruft `tickets present --replace` mit den fünf Nummern auf und nennt sie mit Titel im Text. Kein Status
   ändert sich, in Linear kommt kein Anhang dazu.
3. Im Reiter stehen sie unter „Zur Ansicht · 5“. Ist die Spalte zu, steht im Chat-Kopf „5 zur Ansicht“.
4. Beim nächsten Thema ersetzt der Chat die Liste, am Ende leert er sie. Vergisst er es, laufen die Einträge ab. Der
   Nutzer kann einzelne oder alle mit einem Klick wegnehmen.
5. Soll gebaut werden, geht der normale Weg über den Supervisor. Der bauende Chat bekommt das Ticket mit `--ticket`,
   der Produkt-Chat bleibt beim Zeigen. Soll genau dieser Chat daran arbeiten, wird das Ticket ausdrücklich
   verknüpft.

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
| `tickets present` mit bis zu 20 Tickets | Ziel: 1 je beteiligtem Workspace für Prüfung und Anzeige zusammen; ohne Sammelabfrage 1 je Ticket | Sammelabfrage messen; einzeln 150 je Ticket |
| Titel und Status der Tickets zur Ansicht auffrischen | nur bei sichtbarem Reiter und Stand älter als 5 Minuten, alle Fenster gebündelt: höchstens 12 je Stunde und Key (0,5 %), wenn die Sammelabfrage geht | messen |
| „Ticket hinzufügen“ öffnen | 0 oder 1 Board-Abruf (2 Anfragen, bei über 100 offenen Tickets mehr) | 142 |
| Je Tastendruck in der Suche | 0 | 0 |
| Chat mit einem Ticket starten (`--ticket`) | 1 zum Prüfen, 1 zum Verknüpfen, 1 für den Status | 150 plus Schreiben |

Zum Vergleich: Mit einer Abfrage je Chatwechsel kosten 100 Wechsel in einer Stunde 100 Anfragen je Workspace (4 %).
Mit dem Verzeichnis bleiben es 12. Grenzwert für die Abnahme: Das Verzeichnis kostet je Key höchstens 1 % der
Anfragen. Mehr Seiten oder Tickets heißen: Takt verlängern.

Für Tickets zur Ansicht prüft Paket 7 vor dem Bau, ob eine Abfrage nach mehreren Nummern geht (Filter auf Team und
Nummer), auch über mehrere Teams eines Workspaces, und was sie kostet. Geht es nicht, gibt es keinen Takt: Titel
und Status kommen dann beim Zeigen und mit „Aktualisieren“, höchstens 20 Anfragen je Durchgang. Alle Abfragen
beachten die gemeinsame Pause (`LinearRateGate`). Verzeichnis und Ansicht zusammen bleiben bei je einer Seite unter
1 % der Anfragen je Key.

### Ohne Netz, ohne Key, Schalter aus

| Lage | Verhalten |
|---|---|
| Schalter aus | Kein Reiter, keine Marke, kein Netz, kein Griff in den Schlüsselbund; die Spalte sieht aus wie heute (E5). Läuft gerade ein Abruf, wird er abgebrochen und sein Ergebnis verworfen. War „Tickets“ offen, zeigt die Spalte „Changes“. |
| Projekt ohne Team | „Dieses Projekt ist mit keinem Team verknüpft“, Knopf zu den Einstellungen und der Befehl für einen Chat. |
| Kein Key | „Für diesen Workspace fehlt der Key“, Knopf „Key eingeben…“ (dasselbe Fenster). |
| Erster Abruf scheitert | „Tickets konnten nicht geladen werden“ mit Grund und „Erneut versuchen“. Nicht „kein Ticket“: Das weiß die App nicht. |
| Netz fällt später aus | Der letzte Stand bleibt mit Uhrzeit stehen. Hinweise auf Abweichungen gibt es nur bei einem Stand, der höchstens 10 Minuten alt ist. Hinzufügen und Lösen sind aus, mit Grund. |
| „Rate limited“ | Gemeinsame Pause von 15 Minuten, der letzte Stand bleibt. „Aktualisieren“ fragt wie im Board einmal je Druck. |
| Eines von mehreren Workspaces geht nicht | Es zählt der Workspace des Chat-Projekts. Fehlt ein anderer, steht eine Zeile dabei, und die Ansicht behauptet nicht, vollständig zu sein. |
| Tickets zur Ansicht, Schalter aus | `present` lehnt ab (Exit 4) und nennt, wie man einschaltet. Die App liest die Datei nicht. Beim Einschalten erscheinen nur Einträge, die noch nicht abgelaufen sind. |
| Tickets zur Ansicht, ohne Netz oder Key | Nichts Neues kommt dazu (Exit 5). Vorhandene stehen mit Nummer da, Titel und Text nur, wenn sie schon geladen sind. Wegnehmen geht weiter. |
| Ein gezeigtes Ticket ist gelöscht oder nicht mehr sichtbar | Nummer mit „nicht gefunden“ und „Wegnehmen“. Bei einem Netzfehler steht das nicht da. |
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
- [ ] `tickets board` nennt jede Abweichung aus der Tabelle oben, und erledigte Tickets, an denen ein laufender Chat noch
      hängt; mit `--json` als Feld `linkIssues` (`kind`, Chat, Tickets). Dafür
      gibt es keine weitere Anfrage. Wo das Board die Daten nicht hat (etwa ältere erledigte Tickets), meldet es
      nichts.
- [ ] Schalter aus: Ein Test belegt, dass weder Netz noch Schlüsselbund angefasst werden.

### Paket 2: Reiter zum Lesen und Marke im Kopf

Neue Datei `ChatSidePanel.swift` mit den Reitern. `ProjectDetailPanel` wird der Inhalt von „Changes“. Welche Ordner
eingeklappt sind, merkt sich jetzt der Rahmen. Dazu Ticket-Reiter und Marke im Chat-Kopf. Neue Teile kommen in
eigene Dateien (`SourceSizeGuardTests`).

**Fertig, wenn**

- [ ] Ein, drei und kein Ticket, Supervisor, Terminal-Tab und jeder Zustand aus Teil 6 haben Bilder in hell und
      dunkel (`make snapshots`), bei 260 und 292 pt. Informationstragender Text hat mindestens 11 pt.
- [ ] Modell und Reiter kennen beide Arten (`ChatTicketRelation`: `working`, `shown`). Ein Bild mit beiden
      Abschnitten belegt das. Bis Paket 7 liefert die App nur `working`, leere Abschnitte sind nicht zu sehen.
- [ ] Ob die Spalte offen ist, übersteht einen Neustart (vorher Befund 10 mit einem Neustart bestätigen). Andere
      offene Fenster ändern sich dabei nicht, beim Start springt nichts, und `PreferenceBedienweg` kennt den Schlüssel.
- [ ] E2 ist so gebaut, wie Giuliano es entscheidet. Bei B hat jede Ausnahme aus Teil 4 einen Test.
- [ ] Bei 20 Tickets scrollt die Liste für sich, der Ticket-Text bleibt sichtbar.
- [ ] Automatische Wahl und Wahl des Nutzers sind als pure Regel getestet, auch mit später Antwort und nach einem
      Chatwechsel. Eine überholte Antwort landet nie beim falschen Chat.
- [ ] Im Reiter „Tickets“ laufen weder Git-Wächter noch Git-Aufruf. Zurück in „Changes“ ist der Baum wie vorher.
- [ ] Ein Statuswechsel eines Chats zeichnet weder Reiter noch Marke neu, eine Änderung im Verzeichnis weder
      Seitenleiste noch Tab-Leiste (`PerformanceCounters`).
- [ ] Das Fenster lässt sich weiter am Kopf der Spalte verschieben.
- [ ] Englische Texte mit deutscher Übersetzung.

### Paket 3: Verknüpfen beim Start

`TicketLinkService` herauslösen (gleiche Ausgaben und Exit-Codes wie heute), danach `chats new --ticket` und
`tickets link` mit mehreren Tickets.

**Fertig, wenn**

- [ ] Die vorhandenen `TicketsCLITests` laufen unverändert.
- [ ] Ist ein Ticket ungültig oder im falschen Workspace, entsteht kein Chat (Test: `session.new` wird nie gerufen),
      auch wenn bei einem anderen Ticket Linear ausfällt.
- [ ] Fällt Linear aus oder fehlt der Key, startet der Chat genau einmal, spätestens nach 25 Sekunden. Danach gibt es
      keinen Schreibversuch, und die Meldung nennt den Befehl zum Nachholen.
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

- [ ] Texte zu `present` kommen erst mit Paket 7 dazu.
- [ ] Jeder Befehl in den Skills existiert in `--help`, und `pbpaste` ist kein empfohlener Weg mehr.
- [ ] `docs/features/tickets.md` und die CLI-Doku sind nachgezogen.
- [ ] Probe: Ein Supervisor startet einen Chat mit zwei Tickets, erkennt eine absichtlich falsche Nummer im Titel
      und behebt sie.

### Paket 7: Tickets zur Ansicht

`tickets present`, `TicketPresentService`, die Datei, der zweite Abschnitt mit Marke, „Nur ansehen“ beim Hinzufügen,
der Zusatz im Board und die Skill-Texte dazu. Braucht Paket 1 und 2. „Nur ansehen“ kommt auch ohne E1, dann mit dem
Hinzufügen-Feld aus Paket 5, aber ohne dessen Schreibteil. „Daran arbeiten…“ kommt erst mit Paket 5. Zuerst die
Sammelabfrage prüfen und messen.

**Fertig, wenn**

- [ ] Ein Test mit einer Quelle, die jeden Schreibaufruf als Fehler zählt, belegt: `present` ändert in Linear nichts,
      weder Anhang noch Status.
- [ ] Ohne gültiges Token, mit fremdem Token und im Terminal außerhalb eines Chats ändert der Befehl nichts. Probe
      mit je einem Claude-, Codex- und Antigravity-Chat.
- [ ] Hinzufügen, Ersetzen, Wegnehmen, Leeren und Wiederholen sind getestet. Ist eines von fünf Tickets unbekannt
      oder wären es 21, bleibt die Liste unverändert. Zwei Befehle zugleich verlieren keinen Eintrag.
- [ ] Ablauf nach sieben Tagen, Archivieren, Löschen, Stoppen und Fortsetzen, beide Arten von Neustart, eine kaputte
      Datei und ein Fehler beim Speichern sind getestet.
- [ ] Die Datei enthält nur Chat-ID, Nummer und Zeitpunkt (Test auf das gespeicherte JSON).
- [ ] Der Befehl ändert weder Fokus noch gewählten Chat, Diktat-Ziel, Breite der Spalte oder eine eigene Wahl des
      Nutzers.
- [ ] `mine` (auch `--json`), „Mit Agent“, „abgegeben“ und der Abgleich mit dem Titel bleiben unverändert. Das Board
      zeigt nur den Zusatz am Chat.
- [ ] Wird ein gezeigtes Ticket verknüpft, steht es nur unter „Arbeitet daran“ und nach `done` nicht wieder unter
      „Zur Ansicht“.
- [ ] Eine neue Liste zeichnet weder Seitenleiste noch Tab-Leiste neu. Dateizugriffe laufen nie auf dem Main Thread.
- [ ] Die Kosten sind gemessen und stehen in der Feature-Doku; Regel und Datei sind in Feature-Doku und `CLAUDE.md`
      nachgezogen, die Skill-Texte übernommen.
- [ ] Probe mit einem neutralen Test-Skill außerhalb des Repos: Er nutzt den Baustein und kommt auch mit einer
      Version ohne `present` zurecht.

**Reihenfolge:** 1 → 2 → 3 → 4 → 5 → 6 → 7. Paket 7 ist nicht dringend, kann aber jederzeit nach Paket 2 kommen. Paket 3 und 4 hängen nicht voneinander ab. Beide ändern die
Ticket-Kommandozeile, deshalb nacheinander.

## Teil 8: Vorschläge für die Skill-Texte

Noch nicht in den Ressourcen geändert. Wortlaut gilt nach den Paketen 1, 3 und 4, alles zu `present` nach Paket 7.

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

Neuer Abschnitt „Tickets zeigen, ohne daran zu arbeiten“ (Paket 7). In der Beschreibung des Skills steht dann auch
„Tickets besprechen, durchgehen, zeigen“:

> - Besprichst du Tickets mit dem Nutzer oder willst du ihm welche zeigen, leg sie ihm neben den Chat:
>   `whisperm8 tickets present --replace ABC-12 ABC-40`, die wichtigsten zuerst. Im Text nennst du sie trotzdem mit
>   Nummer und Inhalt, denn die Spalte kann zu sein. Das ändert nichts in Linear und macht dich nicht zum Bearbeiter.
> - `link` nur, wenn du das Ticket wirklich bearbeitest. Besprechen, vergleichen, ordnen und anlegen ist kein Grund.
>   `tickets open` bleibt dem ausdrücklichen Wunsch vorbehalten, ein Ticket groß im Board zu sehen.
> - Zeig nur, worum es gerade geht, nicht das ganze Backlog (höchstens 20). Neues Thema: `--replace`. Thema
>   abgeschlossen: `--clear`. Nimmt der Nutzer ein Ticket weg, leg es nicht ungefragt wieder hin.
> - Sagt der Nutzer, dass du daran arbeiten sollst: `link`. Soll ein anderer Chat bauen, geht das über den Supervisor.
> - Klappt `present` nicht, nenn die Tickets im Text und weich nicht auf `link` oder `open` aus.

Zeile 96 („noch nie verknüpft“) bekommt den Zusatz:

> Steht „zeigt N Tickets“ dabei, sieh zuerst in den Auftrag. Bespricht oder plant er nur, braucht er keine
> Verknüpfung und wird deswegen nicht gestoppt. Baut er, braucht er eine.

### Jarvis-Skill (`whisperm8-jarvis-skill.md`, Abschnitte 3 und 11)

Ersetzt in Abschnitt 3 „Start“ und in Abschnitt 11 „Du hängst ihn selbst an …“:

> - **Tickets gehören zum Start:** `whisperm8 chats new … --ticket ABC-12`, bei mehreren `--ticket` je Ticket. Der
>   Befehl prüft alle Tickets, bevor er den Chat anlegt. Ist eines falsch, entsteht kein Chat. Fällt Linear
>   aus, startet der Chat ohne Verknüpfung. Meldet er „Chat läuft, Verknüpfung fehlt“, führ den
>   genannten `tickets link`-Befehl aus (nach einem Ausfall, sobald Linear wieder geht) und wiederhole `chats new` **nicht**. Bekommt ein laufender Chat neue Arbeit,
>   verknüpfst du ihn **vor** dem Auftrag: `tickets link ABC-12 --chat <ID>`, dann Titel, dann Auftrag.
> - Ein Prüfer, der ein Ticket nur gegenliest, hängt an ihm nur, wenn das Projekt es so will. Sonst trägt er auch
>   seine Nummer nicht vorn im Titel.

Ergänzt „Jede Runde `whisperm8 tickets board`“:

> - Steht etwas unter **„Titel und Verknüpfung“**, klärst du es in derselben Runde. Maßgeblich ist der Auftrag,
>   nicht der Titel: fehlt die Verknüpfung, `link`; stimmt der Titel nicht, `chats rename`; hängt ein Chat noch an
>   einem erledigten Ticket, `tickets done <Ticket> --no-summary --chat <ID>`; ist das Ticket
>   erledigt, kommt die Nummer aus dem Titel. `unlink` nur bei einer falschen Verknüpfung, nach getaner Arbeit
>   `done`. Kennst du den Auftrag nicht, frag den Nutzer, statt zu raten. Chats, die der Nutzer selbst führt,
>   änderst du nicht. Die Abweichung nennst du ihm.
> - Ein leerer Abschnitt heißt nur, dass das Board nichts gefunden hat. Ob jeder arbeitende Chat ein Ticket hat,
>   steht weiter unter „Laufende Chats ohne offenes Ticket“.

Ergänzt in Abschnitt 11, nach „Lücken schließt du sofort“ (Paket 7):

> - **Keine Lücke ist ein Chat, der Tickets nur bespricht oder plant** (etwa ein Produkt-Chat, im Board oft mit „zeigt
>   N Tickets“). Verknüpf oder stopp ihn nicht deswegen. Maßgeblich ist der Auftrag: Wer baut, braucht eine
>   Verknüpfung, auch wenn er nebenbei Tickets zeigt.
> - **Auch du zeigst Tickets mit `tickets present`**, wenn du mit dem User Tickets durchgehst oder ihm eine
>   Entscheidung dazu vorlegst. Die Frage nennt trotzdem Nummer, Inhalt und Empfehlung. Du hängst dich dafür nie mit
>   `link` an. Aus dem Gespräch wird erst Arbeit, wenn der User sie freigibt. Dann bekommt der bauende Chat das
>   Ticket mit `--ticket`.

### Baustein für Skills außerhalb dieses Repos

Allgemein gehalten. Wer den Skill pflegt, setzt ihn dort ein (nach Paket 7):

> Wenn du mit dem Nutzer Tickets besprichst oder ihm welche zeigst und `WHISPERM8_SESSION_ID` gesetzt ist, lade den
> Skill `whisperm8:tickets` und folge dem Abschnitt „Tickets zeigen, ohne daran zu arbeiten“. Kannst du ihn nicht
> laden, nutze `whisperm8 tickets present --replace <Nummern>` und räum am Ende mit
> `whisperm8 tickets present --clear` auf. Klappt der Befehl nicht, nenn die Tickets mit Nummer und Titel im Text.
> Nutze dafür nie `tickets link` oder `tickets open`.

## Teil 9: Grenzen und Tests

**Grenzen**

- Die Verknüpfung sagt, woran ein Chat arbeiten **soll**, nicht woran er gerade arbeitet. Eine falsche, aber in sich
  stimmige Nummer in Titel und Verknüpfung findet kein Abgleich.
- Der Anhang mit dem Chat-Titel ist für alle im Workspace sichtbar. „Ticket hinzufügen“ zeigt deshalb, wie der
  Anhang heißen wird („Chat: …“).
- Nach einer Umbenennung steht der alte Chat-Titel am Ticket, bis jemand wieder verknüpft. Wie heute, nicht Teil
  dieses Tickets.
- Verknüpfungen, die jemand direkt in Linear ändert, sieht die App erst nach bis zu fünf Minuten oder mit
  „Aktualisieren“.
- Der Abgleich erkennt nur eine Nummer am Titelanfang.
- „Zur Ansicht“ gilt nur auf diesem Mac. Kollegen und andere Geräte sehen die Liste nicht.
- „Zur Ansicht“ zeigt, was der Chat hingelegt hat, nicht jedes Ticket, das im Gespräch vorkommt. Vergisst ein Chat
  `present`, bleibt der Abschnitt leer. Der Nutzer kann Tickets selbst dazulegen.
- Das Token schützt vor Verwechslungen zwischen Chats. Vor einem Programm, das mit den Rechten des Nutzers läuft und
  die Umgebung des Chats liest, schützt es nicht.
- Im Reiter lassen sich Tickets nicht bearbeiten (eigenes Ticket, wie in WM8-145 festgehalten). Controller und
  Tastatur-Insel bekommen dafür keine neuen Wege.

**Automatische Tests** (ohne Netz, Schlüsselbund und App): `TicketTitleCheck` (jede Zeile der Tabelle,
Groß- und Kleinschreibung, unbekanntes Team, „UTF-8“), `TicketLinkIndex` (Takt, Bündeln, überholte Antworten, Pause,
Schalter aus, mehrere Workspaces, mehrere Seiten, fremde Anhänge), `TicketLinkService` (Schreibschutz, Status,
Teilerfolg), `TicketPresentService` samt Speicher (Teil 7, Paket 7), Parser und Ablauf von `chats new --ticket`, Auswahl des Reiters, Key-Fenster und Aufräumen, Routing der
neuen Socket-Methoden. Dazu die vorhandenen Wächter für Lokalisierung, Dateigröße, Schriftgröße und Einstellungen.

**Von Hand, nach dem Bau:**

- [ ] Zehnmal schnell zwischen Chats mit und ohne Ticket wechseln: Die Terminals springen nicht, der Reiter passt.
- [ ] Netz aus und wieder an, während der Reiter offen ist.
- [ ] Zwei Fenster mit verschiedenen Chats, dazu ein Raster mit Wechsel der Kachel.
- [ ] Ein Chat legt Tickets hin, während der Nutzer in einem anderen Chat tippt oder diktiert: Text und Diktat
      landen weiter dort.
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
  hinzufügen und lösen“ aus WM8-145 ist dann nur für „Nur ansehen“ erfüllt. Das schreibt nichts nach Linear
  und geht in beiden Fällen.

**E2. Wie soll „standardmäßig geöffnet“ bei den Tickets in der rechten Spalte funktionieren?** Öffnet sich die Spalte
beim Chat-Wechsel, werden die Terminals schmaler, und ihr Text bricht neu um. Heute ist die Spalte nach einem Neustart
der App vermutlich immer zu, auch wenn du sie offen gelassen hast. Das soll in jedem Fall behoben werden. Beide Wege
lassen sich im Entwurf ausprobieren (Schalter „Spalte beim Chat-Wechsel“).

- **A (Empfehlung):** Die Spalte bleibt so, wie du sie lässt, künftig auch nach einem Neustart. Du öffnest sie einmal,
  danach bleibt sie offen und zeigt bei jedem Chat mit Ticket von selbst „Tickets“. Beim Chat-Wechsel springt nichts.
  Hast du sie geschlossen, steht die Ticket-Nummer im Chat-Kopf, ein Klick öffnet die Spalte.
- B: Die Spalte öffnet sich, wenn du zu einem Chat mit Ticket wechselst, und bleibt danach offen. Schließt du sie,
  bleibt sie für diesen Chat zu, beim nächsten anderen Chat mit Ticket geht sie wieder auf. Bei jedem Öffnen springt
  der Text. In geteilten Ansichten (Raster) und engen Fenstern bleibt sie zu.
- C: Sie öffnet und schließt sich bei jedem Wechsel passend zum Chat. Der Text springt dann oft. Nicht im Entwurf,
  weil beide Seiten davon abraten.

**E3. Soll ein Ticket auf „in Arbeit“ wechseln, wenn du es in der App zu einem Chat hinzufügst?** Der Befehl
`tickets link` macht das heute automatisch. Die Frage gilt nur für „Chat arbeitet daran“. Willst du ein Ticket nur
lesen, nimmst du „Nur ansehen“ (E9), und der Status bleibt immer gleich. Offen ist der Fall dazwischen: Der Chat
soll an dem Ticket arbeiten, es aber zum Beispiel erst untersuchen.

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

**E9. Soll es neben „Chat arbeitet daran“ eine zweite Art geben, mit der ein Chat dir Tickets nur zeigt?** Wenn ein
Chat mit dir über Tickets spricht, sollen sie rechts erscheinen. Die heutige Verknüpfung passt dafür nicht: Sie
trägt den Chat in Linear für alle sichtbar als Bearbeiter ein und setzt Tickets auf „in Arbeit“.

- **A (Empfehlung):** Ja, zwei Arten in getrennten Abschnitten: „Arbeitet daran“ wie heute in Linear und „Zur
  Ansicht“ nur in der App. „Zur Ansicht“ ändert nichts in Linear. Jeder Chat kann Tickets nur in seine eigene Spalte
  legen. Die App merkt sich dafür nur Ticket-Nummern und Zeitpunkt, keine Inhalte. Wer woran arbeitet, steht weiter
  allein in Linear.
- B: Nur eine Art. Auch besprochene Tickets werden verknüpft, aber ohne Statuswechsel. Das braucht nichts Neues, aber
  ein Chat, der zehn Tickets bespricht, steht dann bei allen zehn als Bearbeiter.
- C: Nichts Neues. Chats nennen Tickets nur im Text, rechts stehen nur Tickets, an denen der Chat arbeitet. Dein
  Wunsch ist dann nicht erfüllt.

**E10. Wie lange sollen Tickets rechts stehen bleiben, die ein Chat dir nur zeigt?** Wann ein Gespräch zu Ende ist,
kann die App nicht erkennen: Chats werden gestoppt und später fortgesetzt. Wegnehmen kannst du sie immer mit einem
Klick, der Chat kann sie ersetzen oder leeren. Die Frage gilt, falls es diese zweite Art gibt (E9, Möglichkeit A).

- **A (Empfehlung):** Sieben Tage, nachdem der Chat das Ticket zuletzt gezeigt hat, oder bis du den Chat archivierst.
  Stoppen, Fortsetzen und ein Neustart der App ändern nichts. Vergessene Listen verschwinden von selbst.
- B: Nur bis zum nächsten Neustart der App. Dann muss nichts gespeichert werden, aber nach jedem Update ist die
  Liste leer.
- C: Bis jemand sie wegnimmt oder der Chat archiviert wird. Nichts geht verloren, aber alte Listen sammeln sich an.

**E11. Wie viele Tickets darf ein Chat dir höchstens gleichzeitig nur zeigen?** Rechts ist wenig Platz, und jedes
Ticket muss bei Linear abgefragt werden. Tickets, an denen der Chat arbeitet, zählen nicht mit. Die Frage gilt, falls
es diese zweite Art gibt (E9, Möglichkeit A).

- **A (Empfehlung):** 20. Das reicht für eine längere Runde. Will ein Chat mehr zeigen, lehnt die App ab und lässt
  die bisherige Liste stehen.
- B: 10. Übersichtlicher, aber bei einer größeren Planung muss der Chat die Liste öfter austauschen.
- C: 50. Dann ist es fast ein zweites Board, und das Laden kann deutlich mehr Anfragen kosten.

## Zweitmeinung

Eine unabhängige Zweitmeinung lag erst vor, als dieser Plan schon stand. Unabhängig voneinander kamen beide auf
dasselbe: `--ticket` beim Start, nie automatisch aus dem Titel verknüpfen, ein gemeinsamer Zwischenspeicher, eine
Meldung über den Socket nach Änderungen (`tickets.linksChanged`), kein Aufklappen beim Chat-Wechsel, eine Marke im
Chat-Kopf, die Wahl des Nutzers je Chat und ein eigenes Fenster für den Key.

**Aussagen zum Code, nachgeprüft**

| Aussage | Ergebnis |
|---|---|
| Spalte ab Werk zu, kennt nur das Projekt, 292 pt breit, mindestens 260 pt | Stimmt. Es fehlte, dass ihr Zustand einen Neustart vermutlich nicht übersteht (Befund 10). |
| Höchstens 50 % der Fensterbreite | Unvollständig: Auch die 480 pt für den Inhalt begrenzen sie. Die 260 pt Mindestbreite gehen aber beiden Grenzen vor (Befund 11). |
| `tickets(linkedTo:)` gibt es schon | Stimmt (`LinearTicketSource.swift:178`). Einziger Aufrufer ist `tickets mine` (`TicketsCLIRunner.swift:172`). |
| 2.500 Anfragen je Stunde und Key | Passt zur Messung: Nach der ersten Anfrage nannte Linear 2.499 als Rest. |
| Text abseits des Main Threads (`TicketTextDocument`), Öffnen über `LinearLinkOpener`, Sicherheitsfeld vorhanden | Stimmt. Das Sicherheitsfeld steckt in `FocusableTextField`. |
| `--enable` kann bei geschlossener App direkt in die Einstellungen schreiben | Technisch möglich (`AppInstance.defaultsDomain`), trotzdem verworfen, siehe unten. |

Was andere Werkzeuge können, stammt aus der Zweitmeinung und ist hier nicht nachgeprüft. Keine Entscheidung in diesem
Plan hängt davon ab. Linears eigene Agent-Sitzungen hat dieses Repo schon untersucht und vorerst verworfen
([`linear-agent-sessions.md`](linear-agent-sessions.md)).

**Übernommen**

- **Ein Ausfall von Linear verhindert keinen Start.** Vorher hätte er das getan. Falsche Tickets verhindern ihn
  weiterhin, denn das lässt sich vor dem Start beheben.
- **Erledigte Tickets, an denen noch ein Chat hängt,** meldet das Board, aber nur bei laufenden Chats. Sonst stünden
  dort auch alle alten.
- **„+ Ticket“ im Chat-Kopf,** damit auch bei geschlossener Spalte zu sehen ist, wie man ein Ticket hinzufügt.
- **„Changes“** (deutsch „Änderungen“) als Name des ersten Reiters: Er zeigt Änderungen, keinen Dateibaum.
- **Kleineres:** „Link kopieren“, der Stand der Kästchen, der genaue Name des Anhangs beim Hinzufügen und die
  sichtbaren Teams in der Antwort des Key-Fensters.

**Verworfen**

| Vorschlag | Warum nicht |
|---|---|
| Bei mehreren Tickets eine waagrechte Leiste mit Nummern | Nummern allein sagen nicht, worum es geht, und bei 260 pt passen nur wenige nebeneinander. Die Liste zeigt auch die Titel und scrollt bei vielen Einträgen. |
| „Lösen“ ruft `unlink` auf | Nach getaner Arbeit fehlte die Spur „abgegeben“ (Befund 3). Deshalb fragt die App, was gemeint ist (E4). |
| Jede Nummer im Titel ohne laufende Verknüpfung ist eine Abweichung | Ein abgegebenes Ticket, das auf den Merge wartet, wäre dann ein Fehlalarm. Der Abgleich berücksichtigt auch beendete Verknüpfungen. |
| Mehrere Chats am selben Ticket als Abweichung melden | Bauender Chat und Prüfer arbeiten oft gemeinsam an einem Ticket. |
| Dieselben Abweichungen auch in `doctor` | `doctor` prüft Einrichtung und Ordnung der Tickets, das Board liest der Supervisor jede Runde. Zwei Listen liefen auseinander. |
| Den Git-Branch als weiteres Zeichen für eine Abweichung | Viele Chats teilen sich Ordner und Branch, der Branch sagt dann nichts über den einzelnen Chat. |
| Ein neues Ticket hebt die eigene Wahl des Reiters auf | Das Verknüpfen kommt oft aus einem Befehl. Es soll den Nutzer nicht aus „Changes“ holen. Die Zahl am Reiter steigt. |
| Den Board-Stand als Zwischenspeicher für die Verknüpfungen | Er gilt je Team und braucht mindestens zwei Anfragen. Das Verzeichnis gilt je Workspace und braucht eine je Seite. Die Suche beim Hinzufügen nutzt den Board-Stand trotzdem. |
| `chats new --ticket` braucht die Wiederholung aus WM8-119 | ID, Titel und Projekt kommen aus der Antwort der App. Ein atomarer Schritt ist es trotzdem nicht: Anlegen und Verknüpfen bleiben getrennt. |
| Schalter bei geschlossener App direkt in die Einstellungen schreiben | Dann schriebe neben der App auch die Kommandozeile. Wer einen Chat um die Einrichtung bittet, hat die App ohnehin offen. |
| `--key-prompt` als Name, 120 s Wartezeit | Der Name klingt nach einer Eingabe im Terminal. 120 s reichen genau bis zur üblichen Grenze eines Bash-Aufrufs, deshalb 100 s. |
| Gar keine lokale Datei zu Chat und Ticket | Für „arbeitet daran“ gilt das weiter. Der Wunsch nach „Zur Ansicht“ kam erst danach. Die Datei dafür sagt nicht, wer woran arbeitet (E9). |

**Entscheidung daraus:** E2. Beide Seiten raten von B ab. Weil Giuliano sich „standardmäßig geöffnet“ wünscht, stehen
beide Wege im Entwurf. Mit dem gemerkten Zustand (Befund 10) kommt A seinem Wunsch näher, als beide zuerst dachten:
einmal öffnen genügt.
