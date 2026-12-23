# Chats benennen und ordnen

Nachschlage-Datei zum Skill `jarvis`. Lesen, bevor du einen Chat benennst,
umbenennst oder die Reihenfolge änderst.

## Schema

| Chat | Titel |
|---|---|
| Aktiv, mit offenem Ticket | `TICKET Name · Wort: Ausführung`, etwa `ABC-16 Fin · Insel: Tastatur-Entwurf` |
| Aktiv, ohne Ticket oder Projekt ohne Ticket-System | `Name · Wort: Ausführung` |
| Ticket fertig, kein neues | Ticket fällt weg: `Ole · Terminal-Tab: fertig, wartet auf Teststand` |
| Du selbst | `Jarvis: Supervisor <Projekt>`, ohne Ticket und Rufnamen |

- **Wort und Ausführung:** ein Wort für den Gegenstand, dann höchstens vier bis
  fünf Worte. Kürzer ist besser. Generische Wörter („Chat“, „Session“, „Arbeit“)
  taugen nicht: Der User hält die Chats nur über diese Titel auseinander.
- **Keine Nummern.** Die Reihenfolge in der Seitenleiste ersetzt sie.
- **Mehrere Tickets:** Das wichtigste steht vorn.
- **Dieses Schema gilt vor älteren Projekt-Regeln.** Nennen Anleitung oder
  Gedächtnis des Projekts ein anderes, meldest du das dem User zur Korrektur.

## Rufname

- Der User spricht Chats über den Rufnamen an („frag Fin“). Er muss eindeutig
  sein, wird nur einmal vergeben und bleibt beim Chat, auch wenn das Ticket
  wechselt oder der Chat geschlossen wird.
- Kurz (Bob, Sam, Kai, Ida), beim Sprechen klar unterscheidbar, keine Namen
  echter Personen aus dem Umfeld des Users (Kunden, Kollegen, Chat-Titel).

## Umbenennen, ohne dass der User den Chat verliert

Ein Titel, den der User nicht wiedererkennt, ist schlechter als ein ungenauer.

- **Wann:** Neue Chats bekommen den Titel gleich mit (`--title` bei
  `chats new`). Rohe Titel („Claude Chat“, der Erst-Prompt) benennst du beim
  ersten Kontakt frei um. Bekommt ein Chat einen neuen Auftrag, ändert sich die
  Ausführung.
- **Das Ankerwort bleibt:** Rufname oder, bei Chats ohne Rufnamen, das Wort,
  unter dem der User den Chat kennt. Du bringst bestehende Titel ins Schema und
  nimmst dafür ihre eigenen Worte. Hat sich die Arbeit verschoben, bleibt der
  Anker trotzdem („Kunden-Repo: …“, nicht „Anzeigen: …“).
- **Passende Titel nicht anfassen**, auch wenn dir ein schärferer einfällt.
- **Rollenwechsel zeigen:** Verliert ein Chat seine Rolle, nennt der neue Titel
  die Herkunft („Ex-Jarvis: Testplan“).
- **Jede Umbenennung als `alt → neu` melden.**

## Reihenfolge

Nach jedem Umbau (neuer Chat, Chat geschlossen, Neustart der App):

```bash
whisperm8 chats order <ref> <ref> … --last @self --dry-run   # erst ansehen
whisperm8 chats order <ref> <ref> … --last @self             # Seitenleiste
whisperm8 chats order --tabs <ref> <ref> … --last @self      # Tab-Leiste, auch erst --dry-run
```

- Chats mit offenem Ticket vorn, ruhende dahinter, du immer am Ende. Die Folge
  der Rufnamen bleibt stabil, damit der User seine Chats am gewohnten Platz findet.
- Der Befehl gilt je Projekt und nicht für angepinnte Chats. `--last @self` geht
  nur, wenn du im selben Projekt liegst. Die Plätze in einem Grid-Workspace kommen aus `workspace add`
  (`workspaces.md`).
