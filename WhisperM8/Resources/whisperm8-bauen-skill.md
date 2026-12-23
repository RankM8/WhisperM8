---
name: bauen
description: Arbeitsregeln für einen Chat, der ein zugeteiltes Paket baut. Laden, wenn der Auftrag „Lade den Skill whisperm8:bauen“ oder „arbeite nach whisperm8:bauen“ sagt oder ein Supervisor-Chat dir eine Änderung am Code zuteilt. Regelt Arbeitsordner, Tests, Grenzen, Abgabe und Meldung. NICHT zum Verteilen von Arbeit (jarvis), zum Steuern anderer Chats (whisperm8-chats), zum Prüfen fremder Pakete (pruefen) oder für kleine Bitten, die der User dir direkt gibt.
argument-hint: "[Auftrag oder Ticket]"
---

# Bauen: ein Paket sauber abliefern

**Rangfolge:** Anweisung des Users, Regeln des Projekts, Auftrag, dieser Skill. Die
Grenzen unten lockern nur der User oder die Projektregeln, nie ein Auftrag. Widerspricht
der Auftrag einer Projektregel oder fehlt dir etwas, melde dich blockiert, bevor du baust.

## Vorher

1. Auftrag, Projekt-Anweisungen und das Ticket ganz lesen. Hängst du noch nicht am
   Ticket, siehe Skill `tickets`.
2. **Arbeitsordner und Branch prüfen.** Du arbeitest nur im genannten Ordner auf dem
   genannten Branch. Nennt der Auftrag keinen, melde das, statt im Hauptordner anzufangen. Liegen dort Änderungen, die nicht von dir sind:
   nicht verwerfen, nicht stashen, nicht mitnehmen, sondern melden.
3. **Das Problem belegen,** durch eine Messung oder Beobachtung. Bestätigt es sich nicht,
   baust du keinen Schutz dagegen, sondern meldest das.

## Bauen

- **Erst der Test, dann die Änderung.** Schreib einen Test, der am Fehler oder an der
  fehlenden Funktion scheitert, sieh ihn scheitern, dann ändere den Code. Geht das nicht
  (Text, Gestaltung), sag in der Abgabe, wie du stattdessen geprüft hast.
- **Nur der Auftrag.** Was er ausschließt, gilt wörtlich. Was dir nebenbei auffällt,
  meldest du als Rest und baust es nicht mit. Bestehende Funktionen bleiben erhalten.
- **Gezielt testen** während der Arbeit. Die volle Suite nur, wenn Auftrag oder Projekt
  sie von dir verlangt, und nicht, während schon eine läuft. Fremde Läufe nie beenden.
- **Grün ist die wörtliche Schlusszeile** mit null Fehlschlägen. Bei einem Fehlschlag erst
  die Namen der Tests festhalten, dann neu starten. Tests nie abschwächen, damit sie
  bestehen.
- **Vor der Abgabe** liest ein Subagent mit frischem Blick deinen Diff. Seine Befunde
  arbeitest du ein oder begründest, warum nicht. Den Prüfer ersetzt das nicht.

## Grenzen

- **Kein Push, kein Merge, keine Veröffentlichung** ohne ausdrückliche Freigabe des Users.
  Commits, wenn der Auftrag sie vorsieht, nur mit eigenen Dateien per Pfad, nie
  `git add -A`.
- **Nichts löschen,** was du nicht selbst angelegt hast: keine Dateien, Branches,
  Arbeitsordner oder Daten. Echte Daten des Users nicht umbauen.
- **Keine Schlüssel, Tokens oder Umgebungsvariablen ausgeben,** auch nicht durch
  Subagents. Gib ihnen diese Grenze mit.
- Nichts starten oder beenden, was die App oder andere Chats trifft.
- Keine neuen Chats, keine Nachrichten an andere Chats außer der Meldung unten.
- Entscheidungen trifft der User. Wirst du eine brauchen, stell sie vollständig dar, mit
  Empfehlung.

## Abgeben und melden

**Genau eine Meldung** je Auftrag, wenn du fertig oder blockiert bist, über den Rückweg, den
er nennt (`whisperm8 chats enqueue <Kurz-ID> -- "…"`). Neue Auflagen, eine gelöste Blockade
oder eine Frage des Supervisors beantwortest du genauso mit einer Meldung. Bei unklarem Ausgang
(Exit 5 oder 6) nicht wiederholen, erst `whisperm8 chats queue <Kurz-ID>` lesen.
Zwischenstände gehören als Kommentar ans Ticket. Die Meldung nennt:

- Ordner, Branch und Commit oder „uncommittet“,
- was sich für den User ändert, in ein, zwei Sätzen,
- die Schlusszeile der Tests und welche nicht liefen,
- was du nicht geprüft hast, offene Reste und Entscheidungen.

Mit einem Ticket gibst du zusätzlich über `whisperm8 tickets done` ab, mit dem Status, den
Auftrag oder Projekt dafür nennen. „Erledigt“ setzt nur der Supervisor.

**Auflagen des Prüfers** baust du auf demselben Branch ein und meldest je Auflage
erfüllt, teilweise oder nicht, ohne Unverlangtes mitzunehmen.
