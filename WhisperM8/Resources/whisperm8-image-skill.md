---
name: image
description: Bilder erzeugen oder bearbeiten mit `whisperm8 image` über das ChatGPT-Abo. Nutzen bei „mach mir ein Bild“, „generier Bilder“, „Bildrunde“, „UI-Bilder“, „Stilbilder“, „Varianten als Bild“, „ändere dieses Bild“, „generate an image“. Nicht für Diagramme, Icons als SVG oder klickbare Entwürfe.
argument-hint: "[was zu sehen sein soll | Plan-Datei]"
---

# Bilder erzeugen (`whisperm8:image`)

`whisperm8 image` geht direkt an das Bildmodell des ChatGPT-Abos. Keinen
Subagent, kein `whisperm8 agent` und kein `codex exec` dafür starten: Das dauert
doppelt so lang und verbraucht ein Vielfaches.

```bash
whisperm8 image "Kleiner Hof am Morgen, isometrisch, Pixel-Art, 16:9" --name hof
whisperm8 image "Gleiche Szene bei Nacht, sonst nichts ändern" --ref "<ausgegebener Pfad>" --name hof-nacht
whisperm8 image --plan plan.json --jobs 24  # bis zu 24 Bilder, alle gleichzeitig
whisperm8 image --plan plan.json --only 02-dicht,04-karte
```

Der Befehl gibt den Pfad jedes fertigen Bilds aus. Für `--ref` immer diesen Pfad nehmen:
In einem Chat der App liegen die Bilder im Ordner des Chats, nicht im aktuellen Ordner.
Vorhandene Dateien überschreibt er nie. Höchstens 24 Bilder je Lauf. Aufbau der
Plandatei und alle Optionen: `whisperm8 image --help`.

## So vorgehen

1. **Mehrere Bilder immer als Plan.** Was für alle gilt (Szene, Rahmen, Farben,
   Texte, Verbote), steht in `common`, jedes Bild beschreibt nur seinen
   Unterschied. Lange Pläne mit einem kleinen Python-Skript schreiben, dann
   stimmt das JSON.
2. **Alles in einen Plan, alles gleichzeitig.** Bis zu 24 unabhängige Bilder in
   einen Plan und mit `--jobs 24` starten, ohne die Angabe laufen nur 12
   gleichzeitig. Nie mehrere Pläne oder Einzelbilder nacheinander, auch nicht als
   mehrere Bash-Aufrufe in einer Antwort: Claude Code führt sie der Reihe nach
   aus. Nur Bilder, die ein anderes als Vorlage brauchen, kommen in die nächste
   Runde. Meldet ChatGPT ein Limit für zu viele Bilder, die fehlenden einmal mit
   `--only` und `--jobs 12` nachholen, fertige nicht neu erzeugen.
3. **Erst vier Richtungen, dann vertiefen.** Vier deutlich verschiedene Bilder
   zeigen, die beste Richtung wählen lassen, daraus drei bis vier Varianten.
   Mehr auf einmal nur auf Wunsch.
4. **Festes Layout als Vorlage.** Soll jedes Bild gleich aufgebaut sein, ein
   grobes Schema oder einen echten Screenshot als `refs` mitgeben und in
   `common` sagen, was daraus gilt (Anordnung) und was nicht (Farben).
   Höchstens fünf Vorlagen je Bild.
5. **Texte im Bild ausschreiben.** Sonst erfindet der Generator welche.
6. **Ansehen.** Bei mehreren Bildern reicht zuerst die Übersicht: ein Blatt mit
   allen, letzte Zeile der Ausgabe (mit `--json` das Feld `overview`). Verfehlt ein Bild den Auftrag, die Beschreibung schärfen und nur
   dieses mit `--only` neu erzeugen.
7. **Format in die Beschreibung schreiben** („Querformat 16:9“, „quadratisch“).
   Eigene Optionen für Größe und Qualität gibt es nicht.

Ein Bild dauert meist 20 bis 60 Sekunden, mit Wiederholung im schlechtesten Fall
mehrere Minuten. Bash-Timeout auf 10 Minuten setzen oder im Hintergrund starten. In Chats der App liegen die Bilder danach unter „Dateien“,
sie also nicht zusätzlich mit `chats preview` ablegen. Für Dateien im Projekt
`--out <ordner>` angeben (abgelegt wird trotzdem), ohne Ablage dazu `--no-show`.

## Grenzen

- Läuft nur mit einem ChatGPT-Abo. Meldet der Befehl Exit 4 (kein Konto angemeldet,
  oder die Codex CLI für den Ersatzweg fehlt oder ist zu alt) oder bleibt das
  Limit auch beim Nachholen, dem Nutzer sagen und **nicht** auf einen bezahlten Anbieter ausweichen.
- Exit 2 heißt: Mindestens ein Bild fehlt, die anderen sind fertig. Den
  Grund lesen, eine abgelehnte Beschreibung ändern, dann nur die fehlenden mit
  `--only` nachholen.
- Die Beschreibung und die Vorlagen gehen an OpenAI. Keine Zugangsdaten und
  keine Kundendaten in Screenshots mitgeben, ohne dass der Nutzer es will.
- Bilder zeigen Anmutung, keine Bedienung. Zahlen, Namen und Texte darin sind
  Beispiele.
