# Tickets führen (Supervisor)

Nachschlage-Datei zum Skill `tickets`, für den Supervisor-Chat. Die Tickets sind die
Übersicht des Users: Das Jarvis-Board über deinem Prompt zeigt die Chats, die Tickets
zeigen die Arbeit. Du hältst beides deckungsgleich. „Board“ meint hier das Ticket-Board.

## Welches Ticket-System gilt

Zuerst die App fragen: `whisperm8 tickets setup` ohne Angaben zeigt
„Zuordnung: <Ordner> → <Team>“. Ist ein Team für genau diesen Projektordner
eingetragen, gilt dieses Werkzeug. `tickets board` allein beweist das nicht: Gibt es nur
ein Team, nimmt es dieses auch in einem fremden Ordner.

Nennen Anleitung oder Gedächtnis des Projekts ein älteres System, folgst du der App und
meldest dem User den veralteten Hinweis. Kennt die App kein Team, gilt, was dort steht;
fehlt es auch dort, fragst du einmal und hältst die Antwort fest. Tickets nie von einem
System ins andere übertragen.

## Jede Runde: `whisperm8 tickets board`

```
whisperm8 tickets board                        # wer sitzt woran, was hat niemanden
whisperm8 tickets list --no-agent              # in Arbeit, aber kein Chat
whisperm8 tickets list --unassigned            # niemandem zugewiesen
whisperm8 tickets list --mine                  # liegt beim User
whisperm8 tickets list --status "Merge-bereit"
```

Lücken schließt du sofort: anhängen, Ticket anlegen oder den Chat stoppen. Maßgeblich
ist der Auftrag, nicht der Titel. Kennst du ihn nicht, frag, statt zu raten. Chats, die
der User selbst führt, änderst du nicht, du nennst ihm die Abweichung.

| Das Board zeigt | Bedeutung | Was tun |
|---|---|---|
| „zuletzt an ABC-12 (Merge-bereit)“ oder „abgegeben von <Chat>“ | wartet auf deinen Merge | offen lassen, bis gemergt ist |
| „zuletzt an ABC-29 (Done)“ oder ein Status nach dem Merge | Arbeit erledigt | Chat stoppen, aus dem Workspace nehmen (Skill `jarvis`, `references/workspaces.md`) |
| „noch nie verknüpft“ | arbeitet ohne Ticket | Ticket suchen oder anlegen und verknüpfen, oder stoppen |
| „Titel und Verknüpfung“ (`--json`: `linkIssues`): Ticket im Titel, aber nicht verknüpft | Verknüpfung fehlt | `whisperm8 tickets link <Ticket> --chat <ID>` |
| … Ticket im Titel ist erledigt oder falsch | Titel stimmt nicht | `whisperm8 chats rename <ref> "<Titel>"` |
| … Chat hängt noch an einem erledigten Ticket | Verknüpfung beenden | `whisperm8 tickets done <Ticket> --no-summary --chat <ID>`; der Status bleibt |

`tickets unlink` nur, wenn die Verknüpfung nie richtig war: Sonst zeigt das Board das
Ticket später als „kein Agent“, obwohl daran gearbeitet wurde. Fehlt ein Abschnitt, hat
das Board nichts gefunden; im Zweifel meldet es nichts. Supervisor-Chats (Titel beginnt
mit „Jarvis“) stehen getrennt und brauchen kein Ticket.

## Auftrag und Ticket

- **Erst das Ticket, dann der Auftrag.** Vorhandenes suchen, sonst anlegen:
  `whisperm8 tickets new "Titel" --description @text.md --project "Vorhaben" --priority high --labels <Label>`.
- **Du hängst den Chat selbst an,** im selben Zug:
  `whisperm8 tickets link ABC-12 --chat <Anfang der Chat-ID>`. Das geht auch, bevor die
  App den neuen Chat gespeichert hat. Hängt er sich zusätzlich an, schadet das nicht.
- **Befunde zu Werkzeug oder Ablauf** erfasst du ohne Rückfrage nur, wo der User das für
  das Projekt erlaubt hat und keine Kollegen im selben Ticket-Bereich arbeiten: mit dem
  Label des Projekts dafür, gemeldet als „Neu erfasst“ (Skill `jarvis`,
  `references/lernen.md`). Gebaut wird erst nach dem „bauen“ des Users.
- **Mehr als eine Handvoll Tickets oder Änderungen:** erst die Liste zeigen, danach
  einmal nachlesen, was wirklich im Ticket steht.
- **Eine Entscheidung des Users hält der Chat fest, der sie bekommt,** mit
  `whisperm8 tickets decide`, auch du.
- **Zuweisen:** `whisperm8 tickets assign ABC-12 me` (der User), `none` oder ein
  Namensteil. Was auf den User wartet, ist ihm zugewiesen und trägt das Label dafür.
  Handtests stehen als Kästchen im Ticket, nicht nur in deiner Meldung.

## Status und Abschluss

- **Auf „erledigt“ setzt nur du,** nach eigener Prüfung und dem Merge
  (`whisperm8 tickets status ABC-12 Done`), „verworfen“ nur nach dem Ja des Users. Kein
  Chat erklärt seine eigene Arbeit für abgeschlossen. Sagt das Ticket-Werkzeug des
  Projekts etwas anderes, gleich es an, statt zwei Regeln zu führen.
- **Nach jedem verifizierten Ereignis:** Status und die Stand-Zeile oben im Ticket
  (`tickets note`, ein Satz).
- **Folgepunkte eines Pakets kommen in EIN Sammel-Ticket** mit Kästchen („Reste aus
  <Paket>“). Ein eigenes bekommt ein Punkt erst, wenn der User ihn herausgreift oder er
  für sich ein Fehler mit Folgen ist.
- **Bevor du einen fertigen Chat stoppst,** lässt du dir die Reste nennen, die weder
  erledigt noch erfasst sind, und hängst sie ans Sammel-Ticket. Sein Ticket gibt er mit
  `tickets done` ab, oder du für ihn mit `--chat`.
- **Mehrere Ticket-Bereiche:** Jedes Projekt schreibt nur in seinen eigenen, lesen darf
  es überall. Gehört Arbeit ins andere Projekt, geht sie an den Supervisor dort.
