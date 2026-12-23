# Geplante Aufgaben (`whisperm8 schedule`)

Nachschlage-Datei zum Skill `whisperm8-chats`. Lesen bei „lass das jeden Morgen
laufen“, „geplante Aufgabe“, „warum lief der Abendlauf nicht“.

Eine geplante Aufgabe startet zu festen Zeiten einen eigenen Claude-Lauf: ein
Auftrag, ein Projektordner, ein Konto. Jeder Lauf erscheint danach als normaler
Chat. Die Funktion ist ab Werk aus (Einstellungen › Labs › Scheduled tasks), das
schaltet der User ein. Läufe starten nur, solange WhisperM8 läuft; Verpasstes wird
bis zwölf Stunden später nachgeholt. Nicht verwechseln mit Cloud-Routinen von
Claude Code (Skill `schedule`) und mit `/loop` in einem offenen Chat.

```bash
whisperm8 schedule list                      # alle Aufgaben, nächster Termin, letzter Lauf
whisperm8 schedule show <aufgabe> --json     # mit den letzten Läufen und ihrer Sitzung
whisperm8 schedule add --name "Wochenblick" --dir <ordner> --account <konto> \
    --schedule "werktags 07:00" --prompt-file auftrag.md --access read-only
whisperm8 schedule edit <aufgabe> --schedule "täglich 08:00"
whisperm8 schedule pause <aufgabe>           # wieder an: resume <aufgabe>
whisperm8 schedule run <aufgabe>             # jetzt starten
```

`list` und `show` gehen ohne Rückfrage und auch bei geschlossener App. Alle
Optionen: `whisperm8 schedule help`.

- **Anlegen, ändern, starten und löschen nur im Auftrag des Users.** Vor `add` und
  `edit` zeigst du ihm Auftragstext, Ordner, Konto, Zeitplan und Rechte und
  wartest auf sein Ja: Der Lauf arbeitet später ohne Aufsicht und kostet jedes Mal
  Kontingent. `remove` löscht die Aufgabe, die Chats ihrer Läufe bleiben.
- **Rechte so eng wie möglich.** `--access read-only` für Berichte, `project`
  (ab Werk) schreibt im Projektordner. Lesen gilt immer für die ganze Platte, nicht nur
  für den Ordner; sag das dem User dazu. Bash, Netz und MCP-Werkzeuge sind gesperrt
  und gehen nur einzeln mit `--allow` auf, etwa
  `--allow "Bash(whisperm8 tickets *)"`. Jede Freigabe nennst du dem User einzeln.
- **`edit --allow` ersetzt die ganze Liste**, es ergänzt sie nicht. Erst mit `show`
  die bestehenden Freigaben lesen und alle wieder angeben.
- **Der Lauf kann nicht nachfragen.** Der Auftrag muss für sich allein verständlich
  sein und sagen, was am Ende stehen soll und wohin es geht.
- **Lief nicht?** `show` nennt den Grund: verpasst, übersprungen (der vorige Lauf
  arbeitete noch), Login abgelaufen, fehlgeschlagen, oder „geklappt mit Hinweis“
  (etwas war nicht freigegeben). Einen abgelaufenen Login erneuert der User.
- Exit-Codes wie bei `whisperm8 chats`. Nach Exit 5 oder 6 erst `show` lesen,
  nicht blind wiederholen.
