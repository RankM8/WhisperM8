---
name: image
description: Bilder erzeugen oder bearbeiten mit `whisperm8 image` über das ChatGPT-Abo. Nutzen bei „mach mir ein Bild“, „generier Bilder“, „Bildrunde“, „UI-Bilder“, „Stilbilder“, „Varianten als Bild“, „ändere dieses Bild“, „generate an image“. Nicht für Diagramme, Icons als SVG oder klickbare Entwürfe.
---

# Bilder erzeugen (`whisperm8:image`)

`whisperm8 image` geht direkt an das Bildmodell des ChatGPT-Abos. Keinen
Subagent, kein `whisperm8 agent` und kein `codex exec` dafür starten: Das dauert
doppelt so lang und verbraucht ein Vielfaches.

```bash
whisperm8 image "Kleiner Hof am Morgen, isometrisch, Pixel-Art, 16:9" --name hof
whisperm8 image "Gleiche Szene bei Nacht, sonst nichts ändern" --ref hof.png --name hof-nacht
whisperm8 image --plan plan.json            # mehrere Bilder gleichzeitig
whisperm8 image --plan plan.json --only 02-dicht,04-karte
```

Aufbau der Plandatei und alle Optionen: `whisperm8 image --help`.

## So vorgehen

1. **Mehrere Bilder immer als Plan.** Was für alle gilt (Szene, Rahmen, Farben,
   Texte, Verbote), steht in `common`, jedes Bild beschreibt nur seinen
   Unterschied. Lange Pläne mit einem kleinen Python-Skript schreiben, dann
   stimmt das JSON.
2. **Erst vier Richtungen, dann vertiefen.** Vier deutlich verschiedene Bilder
   zeigen, die beste Richtung wählen lassen, daraus drei bis vier Varianten.
   Mehr auf einmal nur auf Wunsch.
3. **Festes Layout als Vorlage.** Soll jedes Bild gleich aufgebaut sein, ein
   grobes Schema oder einen echten Screenshot als `refs` mitgeben und in
   `common` sagen, was daraus gilt (Anordnung) und was nicht (Farben).
   Höchstens fünf Vorlagen je Bild.
4. **Texte im Bild ausschreiben.** Sonst erfindet der Generator welche.
5. **Ansehen.** Bei mehreren Bildern reicht zuerst die Übersicht (`overview`
   im JSON). Verfehlt ein Bild den Auftrag, die Beschreibung schärfen und nur
   dieses mit `--only` neu erzeugen.
6. **Format in die Beschreibung schreiben** („Querformat 16:9“, „quadratisch“).
   Eigene Optionen für Größe und Qualität gibt es nicht.

Ein Bash-Timeout von 5 Minuten reicht für eine Runde, große Runden im
Hintergrund starten. In Chats der App liegen die Bilder danach unter „Dateien“,
sie also nicht zusätzlich mit `chats preview` ablegen. Für Dateien im Projekt
`--out <ordner>` angeben.

## Grenzen

- Läuft nur mit einem ChatGPT-Abo. Meldet der Befehl Exit 4 oder ein erreichtes Limit, dem Nutzer sagen und **nicht** auf einen
  bezahlten Anbieter ausweichen.
- Exit 2 heißt: Mindestens ein Bild fehlt, die anderen sind fertig. Den
  Grund lesen, eine abgelehnte Beschreibung ändern, dann nur die fehlenden mit
  `--only` nachholen.
- Die Beschreibung und die Vorlagen gehen an OpenAI. Keine Zugangsdaten und
  keine Kundendaten in Screenshots mitgeben, ohne dass der Nutzer es will.
- Bilder zeigen Anmutung, keine Bedienung. Zahlen, Namen und Texte darin sind
  Beispiele.
