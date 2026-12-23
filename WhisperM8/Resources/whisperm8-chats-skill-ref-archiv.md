# Archiv durchsuchen und zurückholen

Nachschlage-Datei zum Skill `whisperm8-chats`. Lesen bei „such mir den alten
X-Chat“, „reaktiviere …“, „räum meine Chats auf“.

## Suchen und zurückholen

1. `whisperm8 chats archived <query> --json`, bei Bedarf mit `--project`,
   `--group`, `--provider`, `--since 30d`, `--until` oder `--content "text"` für
   den Volltext. Bei sehr großen Verläufen wird nur das Ende durchsucht (64 MB),
   die Ausgabe markiert das.
2. Kandidaten mit Kontext zeigen: `projekt/titel`, Gruppe, „archiviert vor X“ und
   ob der Verlauf noch da ist. „Kein Transcript“ heißt: `resume` startet eine
   frische Sitzung ohne Verlauf. Das sagst du dem User vorher.
3. Mehrere Treffer: Der User wählt, du rätst nie.
4. `unarchive <ref> --resume` (weiterarbeiten), `unarchive <ref> --open` (ansehen,
   ohne zu starten) oder `unarchive <ref>` (nur zurück in die Seitenleiste).
   `resume` allein startet nie einen archivierten Chat (Exit 4).

## Aufräumen: eine Liste, eine Bestätigung

**„Schließ alle Tabs, die ich nicht brauche“:** `list --open --json`. Vorschlag:
Offen bleiben gepinnte (`isPinned`), arbeitende, auf eine Antwort wartende und die
eigene Sitzung (`isSelf`); die übrigen sind Kandidaten. Liste mit Status zeigen,
einmal bestätigen lassen (Mehrfachauswahl), dann genau die bestätigten in einem
Aufruf schließen. Danach melden: „N Tabs geschlossen, die Chats laufen weiter.“
„Alles außer X“: `close --others <X>`, nach Bestätigung. Fehlgriff: `reopen`.

**„Räum auf“:** `list --all`, dann eine Vorschlagsliste (umbenennen, gruppieren,
archivieren; Vorher und Nachher, Archivieren markiert), eine Bestätigung, dann
ausführen und das Ergebnis melden. Archivieren schlägst du nur vor, wenn der User
ausdrücklich davon spricht. `whisperm8 chats duplicates` nennt Chats, die auf
dieselbe Sitzung zeigen, und welcher bleiben sollte.
