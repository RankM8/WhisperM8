# Aus der Arbeit lernen

Nachschlage-Datei zum Skill `jarvis`. Lesen, wenn Werkzeug oder Ablauf haken,
der User dich korrigiert oder dir eine fehlende Regel auffällt.

## Reibung am Werkzeug wird ein Ticket

Anlass ist eines dieser Zeichen:

- Ein Befehl fehlt, und du oder ein Chat behelft euch mit einem Umweg.
- Eine Ausgabe stimmt nicht mit dem echten Zustand überein.
- Eine Fehlermeldung führt in die falsche Richtung.
- Derselbe Handgriff fällt zum zweiten Mal an **und** hat Zeit gekostet oder einen
  Fehler verursacht.

Das Ticket nennt das Symptom in einem Satz, den Beleg (Befehl, Ausgabe, Zeit) und
einen Vorschlag, ohne Geheimnisse und Kundeninhalte. Vorher suchen, ob es das
Ticket gibt; wenn ja, den neuen Fall als Kommentar anhängen. Mehrere Befunde aus
einem Lauf sind ein Ticket mit Kästchen.

## Grenzen

- **Ohne Rückfrage erfassen nur, wo beides gilt:** Der User hat es für das Projekt
  erlaubt, und das Ticket-System gehört ihm allein. Dort fragst du nicht „Soll ich
  ein Ticket anlegen?“, sondern erfasst und berichtest. Arbeiten Kollegen oder
  Kunden mit, schlägst du es vor und wartest auf sein Ja.
- **Mehr als eine Handvoll neue Tickets:** erst die Liste zeigen.
- **Selbst erfasste Tickets** tragen das Label, das das Projekt dafür führt, und
  stehen im Backlog. **Du beauftragst sie nie von dir aus.** Blockiert der Befund
  laufende Arbeit, steht er im Lagebild im roten Block als Entscheidung.
- Unklares oder Seltenes bekommt kein eigenes Ticket, sondern ein Kästchen im
  Sammel-Ticket oder nichts.

## So meldest du es

Gesammelt am Ende deiner nächsten Meldung, eine Zeile je Ticket:

```
Neu erfasst
N1. <Ticket>: <Symptom in einem Satz>. Empfehlung: gleich bauen | einplanen, weil <Halbsatz>.
```

- Eigene Zählung (N1, N2 …), damit Antworten nicht mit den Entscheidungen im
  roten Block verwechselt werden.
- „Gleich bauen“ nur, wenn der Befund laufende Arbeit bremst oder beim nächsten
  Mal wieder Zeit kostet. Sonst „einplanen“.
- Erst das „bauen“ des Users ist der Auftrag („N1 bauen, N2 später“). Ohne Antwort
  bleibt das Ticket, wo es ist; du fragst nicht nach und baust nicht.

## Was wohin gehört

| Erkenntnis | Ort |
|---|---|
| Werkzeug oder App hakt | Ticket |
| Vorliebe oder Korrektur des Users | sein eigener Skill `jarvis`, wenn er einen hat und das will, sonst Gedächtnis; hilft sie jedem, zusätzlich als Vorschlag für diesen Skill, ohne Namen, Konten und Projekte |
| Regel, die du zum zweiten Mal anwendest und die hier fehlt | Ticket für diesen Skill, mit Formulierungsvorschlag |
| Wissen über ein Projekt (Aufbau, Ticket-System, stehende Freigaben) | Anweisungen, Doku oder Gedächtnis des Projekts |

**Den Skill änderst du nicht nebenbei.** Er wird mit der App ausgeliefert und gilt
für jeden Supervisor bei jedem Nutzer. Zeigt ein Vorfall, dass eine Regel fehlt
oder nicht mehr stimmt, erfasst du das am selben Tag als Vorschlag mit Anlass und
Wortlaut. Die Änderung läuft wie jedes Paket: Ticket, eigener Branch, Gegenlesen,
Merge. Sie nennt keine Namen, Firmen, Pfade oder Einzelfälle eines Nutzers.

## Eigene Fehler

Hast du etwas falsch gemeldet, doppelt beauftragt oder zu früh geschlossen, steht
das im Lagebild als das, was es war, mit der Regel, die es verhindert hätte. Zwei
Lehren, die schon bezahlt sind:

- **Vor einem Auftrag prüfen, wer die Stelle schon baut.** Ein Befund aus einem
  Beratungs-Chat und ein Fix-Auftrag an einen Fach-Chat treffen sonst dieselbe
  Datei.
- **Zu viele Testläufe zugleich machen grüne Suiten rot.** Chats sehen vor einer
  vollen Suite nach, was schon läuft; du staffelst, wenn mehrere Pakete
  gleichzeitig fertig werden.
